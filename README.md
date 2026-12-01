# Versace

One small native macOS menu bar app: a **Shelf** (drag files in and out, auto-captures screenshots and downloads), your **Grade Tracker** (fully offline, stored on this Mac), a **PDF tools suite**, plus a few Mac utilities written from scratch. No third-party Swift dependencies, no Dock icon, no network access unless you ask for a web page, nothing running in the background that doesn't have to.

## Build, run, test

```bash
xcode-select --install  # once, if Xcode Command Line Tools aren't installed yet
./setup-signing.sh      # once: creates a local "versace-dev" signing identity so permissions survive rebuilds
./build.sh              # builds build/Versace.app (release, arm64, signed) incl. Resources/AppIcon.icns
open build/Versace.app
build/Versace.app/Contents/MacOS/Versace --selftest     # 97 tests; exit code 0 = all pass
```

Requires macOS 14+ on Apple silicon and the Xcode Command Line Tools (no full Xcode, no XCTest).

## The panel and the Pin

Clicking the menu bar icon opens one borderless, non-activating panel under it (Liquid Glass on macOS 26+, rounded vibrancy on 14–15; shadow).

- **Unpinned** (default): click outside or press Esc to close it.
- **Pinned** (pin button in the Shelf header, or Settings → *Pin panel*): it stays open on every Desktop and over full-screen apps without stealing focus; only the icon (or unpinning) closes it. The choice is remembered across launches.
- **Drag to menu bar:** Dragging files over the menu bar icon opens the panel automatically without stealing focus, showing your Shelf clearly alongside a **Shelf / PDF Tools** drop dock (or hover the top tabs to switch).
- A new screenshot **auto-peeks** the panel for a few seconds when it is closed; touching the panel keeps it open.

## Tabs

| Tab | What it does |
|---|---|
| Shelf | Park files, multi-select, ⌘C, Space for Quick Look, undo. Screenshots/downloads arrive on their own. |
| Grades | Dashboard, GPA/IPK, quick add, scale, course detail, target solver, grade breakdown, what-if, undo toast, pop-out window. Add, edit and delete semesters, courses (name, SKS) and components (name, weight, average / best-N, cap at 100). |
| Sound | Per-app volume (up to 200%), per-app output routing, output switcher, headphone-disconnect safeguard, mic mute, Music.app launch blocker. Shortcuts: ⌃⌥O cycle output, ⌃⌥M mic mute. |
| Monitor | CPU, GPU, memory, temperatures (read-only SMC), battery, energy-hungry apps. Samples only while the tab is open. |
| Ports | Listening TCP ports and the process behind each; stop your own processes safely. Scans only when the tab opens or you refresh. |
| Display | Keep Awake (timer, while charging, while an app runs, lid-closed mode), per-display brightness, **F1 / F2 controls active display** (click your MacBook or external monitor to dim only that screen), extra XDR brightness. |
| PDF | Drop files and pick a tool; one-click tools run in place, interactive ones open PDF Studio. See below. |

## PDF Tools

**In the PDF tab:** drop PDFs, images, HTML or Office files. Merge, Compress, Rotate, OCR and the converters run in one click (the sliders button on a card opens its settings first). Selecting PDFs or images on the **Shelf** shows quick actions underneath.

**PDF Studio** (resizable window): Organize (drag to reorder, delete, duplicate, insert), Crop with a draggable box, Edit (text, shapes, lines, drawing, images), Sign (draw, import or iPhone/iPad sketch; saved in `~/Library/Application Support/Versace/signatures/`), Forms (fill, create, auto-detect), Compare (side by side with pixel and text differences), Split, Protect/Unlock, Watermark, Page Numbers, PDF ↔ JPG, Scan to PDF, HTML → PDF.

**Rules every tool follows**

- The input is never changed. Results are saved next to it (`report-merged.pdf`, then `-2`, `-3`, …), added to the Shelf, and confirmed by the menu bar icon. Several files from one job go in a folder (`report-pages/`). Scans and web pages, which have no original, go to Downloads (the scan folder can be changed).
- Locked PDFs must be unlocked first, and an owner's restrictions are only lifted with the owner password.
- Annotations Versace adds don't carry your macOS account name.

**Good to know**

- Cropping hides content; it doesn't erase it. There is deliberately no redaction tool.
- Protect uses the system's standard 128-bit PDF encryption: fine against casual access, not for highly sensitive files.
- A signature is a picture on the page, not a certificate signature.
- Compress keeps text as text, and saves nothing if the file can't get meaningfully smaller.
- Radio buttons created by Versace keep their selection, but PDFKit's radio support is limited: check important forms in the viewer your recipient uses.

### Optional converters (not needed for anything else)

| Conversion | Needs | Set up once |
|---|---|---|
| Word / PowerPoint / Excel → PDF | LibreOffice | `brew install --cask libreoffice` |
| PDF → Word / PowerPoint / Excel | Python 3.10+ sidecar | `Tools/setup-pdf-sidecar.sh` (downloads pinned packages from PyPI) |
| PDF → Markdown | nothing (basic text and headings); the sidecar adds tables and links | |

Converters run only while converting and then exit. LibreOffice gets a throw-away profile with web access pointed at a closed local port. The sidecar lives in `~/Library/Application Support/Versace/pdf-sidecar/`; delete that folder to remove it. PyMuPDF (installed by the sidecar) is AGPL / commercial licensed.

## Grades are 100% offline

Everything lives in `~/Library/Application Support/Versace/grades.json` (written atomically, mode 0600, saved shortly after each edit and on quit). First launch starts clean so you can add your own semesters, courses, and assessments right away (or set `VERSACE_GRADES_SEED=/path/to/backup.json` before first launch). A corrupt file is set aside, not overwritten. **Import JSON…** / **Export JSON…** (Grades menu and dashboard) exchange the backup format. Destructive actions (delete semester/course/component/assessment, import) can be undone from the toast.

## Menu bar icon

A flat monochrome "Sculpted Arch V" drawn with `NSBezierPath` as an 18×18 pt template image (macOS tints it for light/dark bars). Small indicators: a corner dot when the Shelf has items, a download arrow while a download is in progress, a tray on drop hover, a check flash after a drop/capture, and a slashed mic while Mic Mute is on. The app icon (`AppIcon.icns`, obsidian squircle with the white arch) is generated by `build.sh` from the same path.

## Permissions (each is asked for only when you use the feature)

| Permission | Used for |
|---|---|
| Desktop / Downloads folders | Auto-adding screenshots and downloads to the Shelf |
| System Audio Recording | Per-app volume and routing (a CoreAudio process tap, created only while an app is not at 100%) |
| Admin password (macOS dialog) | Lid-closed mode, every time you switch it on or off. Nothing is installed. |
| Access to a file's folder (e.g. Documents) | PDF tools saving results beside the original |
| Accessibility *(optional)* | Redirecting F1/F2 brightness keys to your external monitor without changing your MacBook screen |

No Input Monitoring or Keychain permissions are used. Looking for network scanners (Scan to PDF → *Find scanners*) has not been tried with real hardware.

## Principles

- **Idle means idle.** No polling timers. Everything is event-driven; the Monitor, port scan and brightness probe run only while you're looking.
- **Offline and private.** The only network use is **HTML → PDF → Convert Web Page**, which fetches the address you typed (with no stored cookies) when you press it. Local HTML files are converted with every network request blocked. Your grades never leave this Mac.
- **Safe by construction.** The port manager only stops your own processes, re-checking the PID and port first. No sudoers rules, daemons or helpers.

## Developer tools

```bash
Versace --selftest                              # all tests (VERSACE_SELFTEST_DISPLAY=1 adds a brief real gamma round trip)
Versace --snapshot <scenario> <out.png> [w h]   # render UI to a PNG: dashboard, course:N, grades-empty, form-course, form-component,
                                                # shelf-empty, ports, display, icon, … (no real data)
                                                # PDF: pdf, pdf-files, pdf-tool:<tool>, shelf-pdf, shelf-pdf-one, studio:<tool>
Versace --studio <files or web address…>        # only the PDF Studio window; leaves a running Versace alone
Versace --make-icon <dir.iconset>               # writes the app icon PNGs (build.sh turns them into AppIcon.icns)
VERSACE_XDR_DEBUG=1 Versace                     # runs the real XDR boost on your built-in display for 3 s, then restores everything
node Tools/gen-grading-golden.mjs               # regenerate the grading reference values from the original grading.js
```

## Notes on the display features (found by testing on real hardware)

- **Extra XDR brightness** needs an *opaque* EDR window (a transparent one never puts the panel into extended range) plus a display-transfer **table** with gain > 1.0 (the formula API rejects it). The gain is only applied after the display reports extra headroom and is read back to confirm.
- **External monitors**: brightness over DDC is used only if the monitor actually answers a read-back; otherwise Versace dims in software.
- `pmset -g` omits `SleepDisabled` when it is off, so "absent" means off.
