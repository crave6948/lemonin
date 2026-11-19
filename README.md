# lemonin

A native macOS menu bar utility for instant file conversion. Drag files from Finder, hold `Shift`, and drop them onto a radial menu under your cursor.

## Features

- **Shift + Drag Radial Menu**: Appears under your cursor only while dragging files with `Shift` held. Supports dwell-hover submenus (Concentric Ring or Drill-down Sub-pie), batch drops, and optional sound feedback.
- **Native Conversion Engine**: Built on ImageIO, CoreGraphics, PDFKit, AVFoundation, and a bundled universal `cwebp` binary.
  - **Images & Vector**: `PNG`, `JPEG`, `WebP`, `TIFF`, `HEIC`, and `SVG` rasterization.
  - **PDF**: Image/SVG to PDF, first-page or all-page extraction, and multi-file PDF merge.
  - **Media**: `MP4`/`MOV` to `M4A` audio, video to animated `GIF`, `GIF` to `MP4`, and `MP4` transcode.
  - **Safe Output**: Auto-renames collisions (`file (1).ext`) instead of overwriting.
- **Custom Pipelines**: Chain conversions, terminal commands (`{input}`, `{output}`, `{dir}`), clipboard copy, Reveal in Finder, and Open with Default App. Stored as editable JSON presets with backups.
- **Menu Bar & Settings**: Clipboard image conversion, 10-item recent conversion history, custom output destination, configurable allowed source apps, and slice layout preferences.

## Requirements

- macOS 13.0 (Ventura) or later
- Swift toolchain (Xcode 15+ / Swift 5.9+)
- Accessibility permission (required to detect global Shift + Drag events)

## Build & Run

Build a standalone `dist/Lemonin.app` bundle:

```bash
./scripts/build_app.sh
```

Run the test suite:

```bash
swift run LemoninTestRunner
```

## Project Layout

- `Sources/LemoninCore` — Conversion engines, pipelines, preferences, history, and radial menu UI/state.
- `Sources/LemoninApp` — App entry point, menu bar controller, global drag monitor, overlay panel, and settings UI.
- `Tests/LemoninTests` — Unit and integration test suite.

## License

MIT — see [LICENSE](LICENSE).
