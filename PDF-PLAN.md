# Versace — PDF Tools Suite Implementation Plan (`PDF-PLAN.md`)

> **Companion to:** `PLAN.md` (local design archive)  
> **Target Codebase:** `./` (Swift 5.9+ / macOS 14+ / Apple Silicon / SwiftUI + AppKit / zero third-party SPM dependencies)  
> **Status:** Planning document — ready for phased implementation. No existing source code has been modified yet.

---

## 1. Goal & Architectural Philosophy

Add a MacBook-tuned **PDF Tools Suite** directly into **Versace**, integrating seamlessly with the existing **Shelf**, **menu bar popover**, and **pop-out window** architecture (`GradesWindowController` pattern) while honoring Versace’s core principles:

1. **Zero Swift Package Dependencies:** Keep `Package.swift` free of third-party SPM packages; build everything core using built-in macOS frameworks (`PDFKit`, `CoreGraphics`, `Quartz`, `Vision`, `WebKit`, `CoreImage`, `ImageIO`, `ImageCaptureCore`).
2. **Idle Means Idle:** Zero background timers, zero persistent helper daemons, zero RAM/CPU overhead while the PDF tab/Studio window is closed.
3. **Offline-First (with Explicit Opt-In Exceptions):**
   - All Tier 1 tools run 100% locally on-device with zero network access.
   - **Live URL → PDF** (`WKWebView`) uses the network **only** when the user explicitly clicks convert on a URL.
   - **Office ↔ PDF & PDF → Markdown** run via an **on-demand local sidecar** (LibreOffice + isolated Python venv), spawned via `Process` only during conversion and terminated immediately after.
4. **Non-Destructive Output & Shelf Integration:**
   - Never overwrite the input file. Save outputs **alongside the original file** using safe descriptive suffixes (e.g., `document-merged.pdf`, `document-compressed.pdf`, `document-ocr.pdf`, auto-incrementing `-2`, `-3` if that name already exists).
   - Every exported file is **automatically added to the Shelf** via `ShelfModel.addToShelf(_:)`, triggering the menu bar icon confirmation flash (`flashIcon()`).

---

## 2. Exact Feature Scope

### A. Included — Pure Swift / Built-In macOS Frameworks (19 Tools)

| # | Tool | Engine / Framework | Key Capabilities |
|---|---|---|---|
| 1 | **Merge PDF** | `PDFKit` (`PDFDocument`) | Combine multiple PDFs in custom drag order; merge directly from Shelf selection. |
| 2 | **Split PDF** | `PDFKit` | Split by custom ranges (`1-3, 5, 8-10`), fixed chunk size (every N pages), or extract every page as separate PDFs. |
| 3 | **Compress PDF** | `Quartz` (`QuartzFilter`) + `CoreGraphics` / `ImageIO` | Quality presets (*Light / Balanced / Maximum*) downsampling embedded images & re-encoding JPEG streams while keeping vector text sharp where possible. |
| 4 | **Organize PDF** | `PDFKit` + SwiftUI Grid | Visual thumbnail grid: drag-to-reorder pages, delete pages, duplicate pages, insert pages from another PDF. |
| 5 | **Rotate PDF** | `PDFKit` (`PDFPage.rotation`) | Rotate 90°/180°/270° per-page or whole document; batch-rotate multiple PDFs at once. |
| 6 | **Crop PDF** | `PDFKit` (`PDFPage.setBounds(_:for: .cropBox)`) | Interactive drag crop-box on preview + numeric margin inputs; apply to current page, odd/even, or all pages. |
| 7 | **Watermark** | `CoreGraphics` + `PDFKit` | Text or image stamp; configure font, size, color, opacity, angle, 9-point anchor or tiled pattern, page range. |
| 8 | **Page Numbers** | `CoreGraphics` + `PDFKit` | 6-position grid, format (`1`, `1 / N`, `Page 1 of N`), starting index, skip first page, typography, margins. |
| 9 | **PDF → JPG** | `CoreGraphics` / `PDFPage.thumbnail` + `ImageIO` | Render pages (all or range) to `.jpg` at selectable DPI (`72`, `150`, `300`) and JPEG quality. |
| 10 | **JPG → PDF** | `CoreGraphics` (`CGPDFContext`) + `ImageIO` | Convert JPG/PNG/HEIC/TIFF to PDF; reorder images, set orientation (Auto/Portrait/Landscape), page size (Fit/A4/Letter), margins. |
| 11 | **Edit PDF** | `PDFKit` (`PDFAnnotation`) + `CoreGraphics` | Add text boxes (font/size/color), image overlays, shapes (rect, ellipse, line, arrow), and freehand ink; option to flatten into page content. |
| 12 | **Sign PDF (Self-Sign)** | `PDFKit` + Continuity Sketch / `AppKit` | Draw signature via trackpad, import image, or capture via iPhone/iPad Continuity Sketch; save reusable signatures locally (`~/Library/Application Support/Versace/signatures/`). |
| 13 | **Unlock PDF (Basic)** | `PDFKit` (`unlock(withPassword:)`) | Remove password protection from PDFs when the user supplies the valid password. |
| 14 | **Protect PDF (Basic)** | `PDFKit` (`PDFDocumentWriteOption`) | Encrypt/save PDF with a user password (open) and optional owner password. |
| 15 | **OCR PDF** | `Vision` (`VNRecognizeTextRequest`) + `CoreGraphics` | Apple Silicon Neural Engine OCR; writes an invisible, selectable/searchable text layer beneath scanned pages; language selector & accuracy mode. |
| 16 | **Scan to PDF** | Continuity Camera (`NSServices`) + `ImageCaptureCore` | Capture multi-page scans from iPhone/iPad camera or connected hardware scanner; reorder/crop and optionally auto-OCR before saving. |
| 17 | **Compare PDF** | `PDFKit` + `CoreImage` (`CIDifferenceBlendMode`) | Synchronized dual-pane viewer; visual pixel-diff highlight overlay + page-by-page text diff summary. |
| 18 | **PDF Forms** | `PDFKit` (`PDFAnnotation` widget subtypes) | Fill existing interactive AcroForms; place new text fields, checkboxes, radio/choice buttons, and list/dropdown widgets; optional heuristic detector for static lines/boxes on flat PDFs. |
| 19 | **HTML → PDF** | `WebKit` (`WKWebView.createPDF`) | Convert local `.html`/`.htm` files offline **or** live web URLs (network used strictly on explicit user trigger); page size & margin options. |

### B. Included — On-Demand Local Sidecar (7 Conversion Tools)

These run only when triggered via an external local sidecar (not bundled into `Versace.app` binary compilation), keeping `build.sh` fast and self-contained:

| # | Tool | Local Engine | Notes |
|---|---|---|---|
| 20 | **Word → PDF** (`.doc`, `.docx`) | LibreOffice (`soffice --headless --convert-to pdf`) | Clean offline conversion; checks `/Applications/LibreOffice.app` or Homebrew path. |
| 21 | **PowerPoint → PDF** (`.ppt`, `.pptx`) | LibreOffice headless | Same `soffice` pipeline. |
| 22 | **Excel → PDF** (`.xls`, `.xlsx`) | LibreOffice headless | Same `soffice` pipeline. |
| 23 | **PDF → Word** (`.docx`) | Python sidecar (`pdf2docx`) | Best-effort layout reconstruction (complex multi-column/heavy graphic PDFs may vary slightly). |
| 24 | **PDF → PowerPoint** (`.pptx`) | Python sidecar (`pymupdf` + `python-pptx`) | Reconstructs slides from page text blocks/images or high-res slide backgrounds + editable text. |
| 25 | **PDF → Excel** (`.xlsx`) | Python sidecar (`pdfplumber` + `openpyxl`) | Extracts tabular grids into structured worksheets (one sheet per table or combined). |
| 26 | **PDF → Markdown** (`.md`) | Python sidecar (`pymupdf4llm`) + Swift fallback | Full headings/tables/lists/links via `pymupdf4llm`; falls back to basic pure-Swift text/heading extraction if sidecar isn’t installed. |

### C. Explicitly Excluded (Do NOT Build)

- **AI Summarizer**
- **Translate PDF**
- **True Redact PDF** (content-stream removal)
- **PDF to PDF/A**
- **Repair PDF** (broken `xref` rebuilding)
- **Strong Unlock / Protect** (bypassing unknown owner locks via `qpdf` / AES-256 cracking)
- **Raw Embedded Image Extraction** (inside PDF → JPG; only page rendering is needed)
- **Remote Multi-Party Signature Requests** (email/cloud audit-trail signing)

---

## 3. UI / UX Integration into Versace

Follow Versace’s existing visual language (`Metrics`, `Ink`, `rounded()`, `cardSurface()`, `Chip` in `Sources/VersaceCore/Theme.swift`):

### 1. Menu Bar Tab (`RootView.swift` & `AppState.swift`)
- Add `case pdf` to `AppTab` (bringing `AppTab.allCases` from 6 to **7 tabs**).
  - Title: `"PDF"`
  - Symbol: `"doc.text.magnifyingglass"` or `"doc.on.doc"` (verify SF Symbol availability in `testTabModel()`)
  - `Metrics.popoverW` (`540 pt`) comfortably fits 7 tab capsules (`~70 pt` each); verify layout with `--snapshot` so labels don’t truncate.
- **`PDFTabView.swift` (Compact Popover View):**
  - Header: `"PDF Tools"` + `"Open Studio"` pill button (opens `PDFWindowController`, matching Grades’ pop-out button).
  - **Quick Drop Zone:** Drag one or more PDFs/images/Office/HTML files straight onto the tab to auto-suggest matching actions (e.g., 2+ PDFs → *Merge*, 1 PDF → *Compress / Split / OCR / Protect / Organize*, images → *JPG → PDF*).
  - **Tool Grid:** Compact 3-column grid of `cardSurface()` quick-launch cards grouped cleanly (*Core*, *Annotate & Forms*, *Convert*). Quick 1-click tools run directly with inline progress and status toast; interactive tools open directly inside the **PDF Studio** window preloaded with the dropped files.

### 2. Shelf Integration (`ShelfView.swift` & `ShelfModel.swift`)
- When **1 or more PDFs** (or images) are selected in the Shelf:
  - Show a subtle contextual action bar at the bottom of `ShelfView` (or right-click context menu on Shelf cards):
    - **1 PDF selected:** *Compress*, *OCR*, *Split…*, *Rotate 90°*, *Open in PDF Studio*
    - **2+ PDFs selected:** *Merge PDFs*, *Compare (if 2)*, *Open in PDF Studio*
    - **1+ Images selected:** *Convert to PDF*
- All generated outputs are written next to the source file and pushed back onto the Shelf via `ShelfModel.addToShelf(_:)`.

### 3. Pop-Out PDF Studio Window (`PDFWindow.swift`)
- Mirrors `GradesWindowController` (`NSWindow` with `[.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]`, `NSVisualEffectView` under-window vibrancy, `titlebarAppearsTransparent = true`, autosave frame `"VersacePDFWindow"`, default size e.g. `1040 × 720`, min size `760 × 520`).
- **3-Column Studio Layout:**
  - **Left Sidebar:** Tool selector grouped by category + loaded file queue (for batch/merge).
  - **Center Canvas:** Interactive `PDFView` / thumbnail reorder grid (`Organize`) / dual-pane `Compare` canvas / `Crop` overlay / `Edit & Sign & Form` interactive overlay.
  - **Right Inspector:** Context-sensitive parameters for the active tool (compression quality, OCR language, watermark styling, page range, form field properties, export button).

---

## 4. Code & File Structure

Create a dedicated subdirectory `Sources/VersaceCore/PDF/` (SwiftPM automatically compiles all `.swift` files under `Sources/VersaceCore/`):

```text
Sources/VersaceCore/PDF/
├── PDFModels.swift          # Tool enum, job options, output naming/suffix helper, sidecar status
├── PDFStore.swift           # ObservableObject holding active tool, loaded docs, job progress, signatures
├── PDFEngineCore.swift      # Merge, Split, Organize, Rotate, Crop, Protect/Unlock (PDFKit)
├── PDFEngineRender.swift    # Watermark, Page Numbers, PDF->JPG, JPG->PDF, Compress (Quartz/CoreGraphics)
├── PDFEngineAnnotate.swift  # Edit overlays, flatten, Sign persistence, Forms read/write/create + heuristic detect
├── PDFEngineMac.swift       # Vision OCR (with invisible text layer), Continuity Camera / Scanner, Compare diff, WKWebView HTML->PDF
├── PDFSidecar.swift         # On-demand Process runner for LibreOffice & Python venv (Office <-> PDF, Markdown)
├── PDFTabView.swift         # Compact popover tab UI + quick drop actions
├── PDFWindow.swift          # PDFWindowController (NSWindow + vibrancy, matching GradesWindow.swift)
├── PDFStudioView.swift      # 3-column resizable Studio UI
├── PDFCanvasViews.swift     # Interactive views: Organize grid, Crop overlay, Annotate/Sign/Form canvas, Compare dual view
└── SelfTestPDF.swift        # Deterministic unit tests hooked into SelfTest.swift (--selftest)

Tools/
├── pdf_sidecar.py           # Lightweight CLI dispatcher for pdf2docx, pptx, pdfplumber/openpyxl, pymupdf4llm
└── setup-pdf-sidecar.sh     # One-time setup script creating ~/.local / Application Support Python venv
```

---

## 5. Key Technical Implementation Details

### 1. Safe Output Naming (`PDFOutputPath`)
- Given input `/path/to/lecture.pdf` and suffix `-compressed`:
  - Check `/path/to/lecture-compressed.pdf`.
  - If it exists, try `lecture-compressed-2.pdf`, `lecture-compressed-3.pdf`, etc. (never overwrite).
- For multi-file outputs (e.g., **Split** or **PDF → JPG**):
  - Create a non-overwriting subfolder alongside the source, e.g., `/path/to/lecture-pages/` (`lecture-pages-2/` if needed), and add the resulting files (or folder) to the Shelf.
- For **Merge**, use the first file’s directory (`<first-name>-merged.pdf`).

### 2. Compress PDF (Pure Swift)
- Build two complementary strategies selectable via preset:
  1. **Quartz Filter (`Quartz` framework):** Apply custom filter dictionary configuring JPEG image compression, quality (`0.4` / `0.65` / `0.85`), and max image resolution (`120` / `180` / `240` DPI) when writing via `PDFDocument.write(to:withOptions:)`.
  2. **Page Re-rasterization Fallback (for stubborn/bloated scanned PDFs):** Render each page at target DPI into an RGB `CGContext` and write JPEG-backed pages into a new `CGPDFContext`, choosing whichever output is actually smaller while warning if a tiny vector PDF cannot shrink further.

### 3. OCR PDF (Apple `Vision` + Invisible Text Layer)
- Render each page at ~200–300 DPI (`CGImage`) off the main thread (`DispatchQueue.global(qos: .userInitiated)`).
- Run `VNRecognizeTextRequest` with `.accurate` recognition level and language correction enabled.
- Draw a new PDF page via `CGPDFContext`:
  1. Draw the original `PDFPage` (`CGContextDrawPDFPage`).
  2. Set `CGContextSetTextDrawingMode(ctx, .invisible)` (PDF render mode `3`).
  3. For each recognized `VNRecognizedTextObservation`, map normalized Vision coordinates (bottom-left origin) to page bounds and draw the recognized string scaled to fit the bounding box width.
- Result: Visually identical PDF where every word is selectable, searchable in Spotlight/Preview, and copyable.

### 4. Edit, Sign & Forms Canvas
- **Annotations & Edits:** Store overlays cleanly as `PDFAnnotation` subtypes (`.freeText`, `.stamp`, `.ink`, `.line`, `.square`, `.circle`, `.widget`) so they stay editable during the session, with a **"Flatten on Export"** toggle that renders annotations permanently into the CoreGraphics page stream.
- **Signatures:**
  - Support drawing directly on an `NSView` trackpad canvas (`NSBezierPath` smoothing), importing an image (auto-removing white background via `CoreImage` alpha threshold), or invoking Continuity Sketch.
  - Persist saved signatures as PNGs in `~/Library/Application Support/Versace/signatures/`.
- **Forms:**
  - Parse existing `page.annotations` where `type == "Widget"` to build an interactive fill/tab-order list.
  - Allow inserting `.widget` annotations with `widgetFieldType`: `.text`, `.button` (`widgetControlType`: `.checkBoxControl` / `.radioButtonControl`), and `.choice` (dropdown/list).
  - **Heuristic Auto-Detect (Best-Effort):** Optionally run `Vision` (`VNRecognizeTextRequest` + rectangle/contour detection `VNDetectRectanglesRequest`) to detect underscores (`____`), empty boxes, and `[]` patterns and propose clickable widget placements for user review.

### 5. HTML → PDF (`WKWebView`)
- Use an offscreen `WKWebView` sized to the selected paper width (`A4` / `Letter`).
- For local `.html` files: load via `loadFileURL(_:allowingReadAccessTo:)` (100% offline).
- For live URLs: validate `http://` / `https://`, load on explicit user trigger, wait for `didFinish`, optionally wait brief settle delay for dynamic layout, then call `webView.createPDF(configuration:)`.

### 6. Sidecar Contract (`PDFSidecar.swift` + `Tools/pdf_sidecar.py`)
- **Detection (Lazy, only when user opens a sidecar tool or clicks Check Status):**
  - LibreOffice: check `/Applications/LibreOffice.app/Contents/MacOS/soffice` and `/opt/homebrew/bin/soffice`.
  - Python venv: check `~/Library/Application Support/Versace/pdf-sidecar/.venv/bin/python3`.
- **Execution:** Run via `Process` on a background queue with cancellation support (`process.terminate()` if user cancels), streaming stdout/stderr progress back to `PDFStore`.
- **Missing Dependency UX:** If LibreOffice or the Python venv is missing, display an inline card in the tool inspector showing exact one-click/copyable install instructions (`brew install --cask libreoffice` and `Tools/setup-pdf-sidecar.sh`) while keeping all 19 pure-Swift tools 100% functional.

### 7. Permissions & `Info.plist` (`build.sh`)
- Check whether `NSCameraUsageDescription` (only if Continuity Camera / scanner UI triggers a camera prompt) or `NSLocalNetworkUsageDescription` is needed when testing on macOS 14/15; keep `Info.plist` minimal as in `build.sh` today, adding only the keys actually required by Continuity Camera / ImageCaptureCore if prompted during manual verification.

---

## 6. Phased Build Roadmap & Verification

Build sequentially in the implementation conversation. Each phase must compile cleanly via `./build.sh` with zero warnings and pass `build/Versace.app/Contents/MacOS/Versace --selftest` before moving on.

### Phase 1 — Shell Wiring, Pure-Swift Core & Shelf Actions
- Add `.pdf` to `AppTab` (`AppState.swift`), update `RootView.swift`, and update `testTabModel()` in `SelfTest.swift` (update expected tab count from `6` to `7`).
- Implement `PDFModels.swift`, `PDFEngineCore.swift` (Merge, Split, Organize, Rotate, Crop, Basic Protect/Unlock), and `PDFEngineRender.swift` (Watermark, Page Numbers, PDF↔JPG, Compress).
- Implement `PDFTabView.swift` + Shelf contextual quick-actions in `ShelfView.swift` + auto-add outputs to `ShelfModel`.
- Add `SelfTestPDF.swift` unit tests generating real PDFs via `CGPDFContext`:
  - Merge page counts & order
  - Split ranges & chunking
  - Rotate & Crop bounds verification
  - Watermark & Page Numbers rendering
  - Protect + Unlock round-trip
  - JPG → PDF → JPG round-trip
  - Compress file-size reduction on image-heavy synthetic PDF
  - Non-overwriting output naming (`-2`, `-3`)
- Verify: `./build.sh` + `--selftest` + `--snapshot` check on `RootView` tab bar width.

### Phase 2 — Pop-Out Studio Window, Edit, Sign, Forms & Compare
- Implement `PDFWindow.swift` (`PDFWindowController`, wired in `AppMain.swift` just like `gradesWindow`).
- Implement `PDFStudioView.swift` & `PDFCanvasViews.swift`:
  - Visual drag-reorder `Organize` grid
  - Interactive `Crop` overlay
  - `Edit` & `Sign` overlay + signature library persistence + flatten option
  - `Forms` filler/builder + optional Vision box/line heuristic detector
  - `Compare` synchronized side-by-side + `CoreImage` visual diff + text diff
- Add unit tests in `SelfTestPDF.swift` for annotation flattening, form widget round-trip, and text/visual diff detection.
- Verify: `./build.sh` + `--selftest` + interactive manual test in `Versace.app`.

### Phase 3 — Mac-Native OCR, Scan & HTML → PDF
- Implement `PDFEngineMac.swift`:
  - `Vision` OCR embedding an invisible searchable text layer (testable in `--selftest` by rendering text into an image-only PDF, running OCR, and verifying `PDFDocument.string` contains the recognized text!).
  - Continuity Camera & `ImageCaptureCore` scanner flow.
  - `WKWebView` HTML → PDF (test local HTML file conversion in `--selftest`; manually verify live URL conversion).
- Verify: `./build.sh` + `--selftest`.

### Phase 4 — On-Demand Document Sidecar (Office ↔ PDF & PDF → Markdown)
- Create `Tools/pdf_sidecar.py` and `Tools/setup-pdf-sidecar.sh`.
- Implement `PDFSidecar.swift` (LibreOffice + Python venv detection, `Process` execution, cancellation, pure-Swift Markdown fallback).
- Wire Word/PPT/Excel ↔ PDF and PDF → Markdown into `PDFTabView` & `PDFStudioView` with clean missing-dependency setup guidance.
- Verify: `./build.sh`, `--selftest` (pure-Swift Markdown fallback + sidecar command builder/error handling tests), and end-to-end conversion test if LibreOffice/venv are installed.
