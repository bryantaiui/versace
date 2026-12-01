# Versace

Lightweight macOS menu bar utility (macOS 14+, Apple Silicon). No Dock icon, no accounts, local-only.

## Setup

```bash
xcode-select --install   # if Command Line Tools aren't installed yet
./setup-signing.sh       # once, keeps macOS permissions across rebuilds
./build.sh
open build/Versace.app
```

Run tests anytime with `build/Versace.app/Contents/MacOS/Versace --selftest`.

## Features

- **Shelf** — Drop files onto the menu bar icon (auto-opens), drag them out, `Space` for Quick Look. Screenshots & downloads land here automatically.
- **PDF** — Drag files to the PDF dock or open **PDF Studio** for Merge, Split, Compress, Organize, Rotate, Crop, Edit, Sign, Forms, Watermark, Page Numbers, Compare, OCR, Scan, PDF ↔ JPG, and HTML → PDF.
- **Grades** — Offline GPA/grade tracker with target solver & what-if mode. Starts empty; supports JSON import/export.
- **Sound** — Per-app volume (up to 200%), per-app output routing, mic mute (`⌃⌥M`), output switcher (`⌃⌥O`), Music.app blocker.
- **Display** — Keep Awake (incl. lid-closed mode), per-display brightness, extra XDR brightness, and **F1 / F2** brightness keys following whichever monitor you clicked.
- **Monitor & Ports** — Live CPU/GPU/temps/battery & listening TCP ports (runs only while open).

## Optional PDF Converters

Everything works out of the box except Office ↔ PDF and full-table Markdown, which use local tools on demand:

- **Word / PPT / Excel → PDF:** `brew install --cask libreoffice`
- **PDF → Word / PPT / Excel / Markdown:** `./Tools/setup-pdf-sidecar.sh` (Python 3.10+)

## Notes

- All your data stays in `~/Library/Application Support/Versace/`.
- Permissions are asked only when you use a feature (Accessibility is only needed if you use `F1 / F2` on an external monitor).
