#!/usr/bin/env python3
"""Versace PDF sidecar: turns a PDF into Word, PowerPoint, Excel or Markdown, entirely on this Mac.

The app runs it on demand (python3 -I pdf_sidecar.py <command> <input> <output>) and it exits when done.
It makes no network requests.

Exit codes: 0 done, 2 bad usage, 3 a Python package is missing, 4 conversion failed, 5 nothing to convert.
"""

import importlib
import io
import json
import os
import re
import sys

EXIT_OK, EXIT_USAGE, EXIT_MISSING, EXIT_FAILED, EXIT_EMPTY = 0, 2, 3, 4, 5

MODULES = {
    "docx": ["pdf2docx"],
    "pptx": ["pymupdf", "pptx"],
    "xlsx": ["pdfplumber", "openpyxl"],
    "markdown": ["pymupdf4llm"],
}

# Characters that XML (and so Office files) cannot hold.
ILLEGAL = re.compile("[\x00-\x08\x0b\x0c\x0e-\x1f\ud800-\udfff￾￿]")
NUMBER = re.compile(r"^[+-]?(\d{1,3}(,\d{3})+|\d+)(\.\d+)?$")


class MissingModule(Exception):
    pass


class NothingToConvert(Exception):
    pass


def need(name):
    try:
        return importlib.import_module(name)
    except ImportError as error:
        raise MissingModule(f"The Python package for “{name}” isn't installed ({error}).") from error


def progress(done, total):
    print(f"PROGRESS {done} {total}", flush=True)


def check():
    """Which conversions have their packages installed."""
    ready = {}
    for command, modules in MODULES.items():
        try:
            for module in modules:
                need(module)
            ready[command] = True
        except MissingModule:
            ready[command] = False
    print(json.dumps(ready, sort_keys=True))


def to_docx(source, target, combined=False):
    converter = need("pdf2docx").Converter(source)
    try:
        converter.convert(target)
    finally:
        converter.close()


def to_pptx(source, target, combined=False):
    """One slide per page: the page without its text as the background, with the text as editable boxes on top."""
    pymupdf = need("pymupdf")
    pptx = need("pptx")
    from pptx.dml.color import RGBColor
    from pptx.util import Pt

    document = pymupdf.open(source)
    if document.page_count == 0:
        raise NothingToConvert("This PDF has no pages.")
    presentation = pptx.Presentation()
    # PowerPoint slides must be between 1 and 56 inches on each side.
    first = document[0].rect
    shrink = min(1.0, 56 * 72 / max(first.width, first.height))
    width, height = max(72.0, first.width * shrink), max(72.0, first.height * shrink)
    presentation.slide_width, presentation.slide_height = Pt(width), Pt(height)
    blank = presentation.slide_layouts[6]

    for number in range(document.page_count):
        single = pymupdf.open()
        single.insert_pdf(document, from_page=number, to_page=number)
        page = single[0]
        page.remove_rotation()
        blocks = [b for b in page.get_text("dict")["blocks"] if b.get("type") == 0]
        scale = min(width / page.rect.width, height / page.rect.height)
        left = (width - page.rect.width * scale) / 2
        top = (height - page.rect.height * scale) / 2

        for block in blocks:
            for line in block["lines"]:
                for span in line["spans"]:
                    if span["text"].strip():
                        page.add_redact_annot(span["bbox"], fill=False)
        page.apply_redactions(images=pymupdf.PDF_REDACT_IMAGE_NONE, graphics=pymupdf.PDF_REDACT_LINE_ART_NONE)
        background = page.get_pixmap(dpi=144, alpha=False).tobytes("png")

        slide = presentation.slides.add_slide(blank)
        slide.shapes.add_picture(io.BytesIO(background), Pt(left), Pt(top),
                                 Pt(page.rect.width * scale), Pt(page.rect.height * scale))
        for block in blocks:
            if not any(span["text"].strip() for line in block["lines"] for span in line["spans"]):
                continue
            x0, y0, x1, y1 = block["bbox"]
            # A little extra width: PowerPoint's fonts rarely match exactly.
            box = slide.shapes.add_textbox(Pt(left + x0 * scale), Pt(top + y0 * scale),
                                           Pt((x1 - x0) * scale * 1.08 + 4), Pt((y1 - y0) * scale))
            frame = box.text_frame
            frame.word_wrap = False
            frame.margin_left = frame.margin_right = frame.margin_top = frame.margin_bottom = 0
            for index, line in enumerate(block["lines"]):
                paragraph = frame.paragraphs[0] if index == 0 else frame.add_paragraph()
                for span in line["spans"]:
                    run = paragraph.add_run()
                    run.text = ILLEGAL.sub("", span["text"])
                    font = run.font
                    font.size = Pt(max(1.0, span["size"] * scale))
                    font.italic = bool(span["flags"] & 2)
                    font.bold = bool(span["flags"] & 16)
                    colour = span.get("color", 0)
                    font.color.rgb = RGBColor((colour >> 16) & 255, (colour >> 8) & 255, colour & 255)
        progress(number + 1, document.page_count)
    presentation.save(target)


def cell_value(text):
    """A table cell as a number when it clearly is one; otherwise the text, unchanged."""
    if text is None:
        return None
    value = ILLEGAL.sub("", str(text)).strip()
    if not NUMBER.match(value):
        return value
    plain = value.replace(",", "")
    digits = plain.lstrip("+-")
    if len(digits) > 1 and digits[0] == "0" and not digits.startswith("0."):
        return value  # codes with leading zeros stay as written
    if len(digits.replace(".", "")) > 15:
        return value  # long identifiers would lose digits as numbers
    return float(plain) if "." in plain else int(plain)


def to_xlsx(source, target, combined=False):
    """Tables only: one worksheet per table, or all of them on one sheet."""
    pdfplumber = need("pdfplumber")
    openpyxl = need("openpyxl")
    book = openpyxl.Workbook()
    book.remove(book.active)
    with pdfplumber.open(source) as pdf:
        for page_number, page in enumerate(pdf.pages, 1):
            for table_number, table in enumerate(page.extract_tables(), 1):
                rows = [[cell_value(v) for v in row] for row in table if any(v not in (None, "") for v in row)]
                if not rows:
                    continue
                if combined:
                    if "Tables" in book.sheetnames:
                        sheet = book["Tables"]
                        sheet.append([])
                    else:
                        sheet = book.create_sheet("Tables")
                else:
                    sheet = book.create_sheet(f"Page {page_number} Table {table_number}"[:31])
                for row in rows:
                    sheet.append(row)
                    for cell in sheet[sheet.max_row]:
                        # Text from a PDF must never become a live formula.
                        if isinstance(cell.value, str) and cell.value.startswith("="):
                            cell.data_type = "s"
            progress(page_number, len(pdf.pages))
    if not book.sheetnames:
        raise NothingToConvert("No tables were found in this PDF.")
    book.save(target)


def to_markdown(source, target, combined=False):
    text = need("pymupdf4llm").to_markdown(source, show_progress=False)
    if not text.strip():
        raise NothingToConvert("No text was found in this PDF.")
    with open(target, "x", encoding="utf-8") as handle:
        handle.write(text)


CONVERTERS = {"docx": to_docx, "pptx": to_pptx, "xlsx": to_xlsx, "markdown": to_markdown}


def main(argv):
    if argv == ["check"]:
        check()
        return EXIT_OK
    combined = "--combined" in argv
    argv = [a for a in argv if a != "--combined"]
    if len(argv) != 3 or argv[0] not in CONVERTERS:
        print(f"usage: pdf_sidecar.py check | {{{'|'.join(CONVERTERS)}}} <input.pdf> <output> [--combined]", file=sys.stderr)
        return EXIT_USAGE
    command, source, target = argv
    if not os.path.isfile(source):
        print(f"ERROR: No such file: {source}", file=sys.stderr)
        return EXIT_USAGE
    if os.path.exists(target):
        print(f"ERROR: Refusing to overwrite {target}", file=sys.stderr)
        return EXIT_USAGE
    try:
        CONVERTERS[command](source, target, combined)
    except MissingModule as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return EXIT_MISSING
    except NothingToConvert as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return EXIT_EMPTY
    except Exception as error:  # any library failure becomes one readable line
        print(f"ERROR: {type(error).__name__}: {error}", file=sys.stderr)
        return EXIT_FAILED
    if not os.path.isfile(target):
        print("ERROR: The converter produced no file.", file=sys.stderr)
        return EXIT_FAILED
    return EXIT_OK


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
