# Versace

menu bar yg ngebantu hidup khususnya neil. local semua jadi data lau aman aja, 
cek aja sndiri kalo ga percaya ini kan open source

## Setup

```bash
xcode-select --install   # if Command Line Tools aren't installed yet
./setup-signing.sh       # once, keeps macOS permissions across rebuilds
./build.sh
open build/Versace.app
```

Run tests anytime with `build/Versace.app/Contents/MacOS/Versace --selftest`.

## Features

- **Shelf** — lau ss, download sesuatu, nnti muncul di shelf, biar enak aja soalnya gua suka pindah desktop
- **PDF** — apa aja dengan pdf, ngikutin ilovepdf aja si kwoakwa
- **Grades** — nilai khusus ai ui semester 1 tanpa agama, prediksi nilai masing-masing, gaada ipk soalnya males
- **Sound** — ya biasa lah volume tiap aplikasi
- **Display** — caffeinate, brightness pake f1/f2, tambah lebih terang, yayaya
- **Monitor & Ports** — usage sama port biar enak development

## Optional PDF Converters

Everything works out of the box except Office ↔ PDF and full-table Markdown, which use local tools on demand:

- **Word / PPT / Excel → PDF:** `brew install --cask libreoffice`
- **PDF → Word / PPT / Excel / Markdown:** `./Tools/setup-pdf-sidecar.sh` (Python 3.10+)

## Notes

- All your data stays in `~/Library/Application Support/Versace/`.
- Permissions are asked only when you use a feature (Accessibility is only needed if you use `F1 / F2` on an external monitor).
