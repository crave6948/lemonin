# 🍋 lemonin

> **Delightful, instant file conversion right under your cursor on macOS.**  
> Drag a file, hold `Shift`, and drop it onto a juicy lemon-slice radial menu!

[![Platform: macOS 13.0+](https://img.shields.io/badge/Platform-macOS%2013.0%2B-black?logo=apple&style=flat-square)](https://apple.com)
[![Language: Swift 6](https://img.shields.io/badge/Language-Swift%206.0%2B-F05138?logo=swift&style=flat-square)](https://swift.org)
[![Build: SPM](https://img.shields.io/badge/Build-SwiftPM%20%2F%20Bundle-orange?style=flat-square)](Package.swift)
[![Test Suite: Passing](https://img.shields.io/badge/Tests-100%25%20Passing-brightgreen?style=flat-square)](Tests/LemoninTests/)

---

## 💡 What is lemonin?

**lemonin** is an ultra-fast, lightweight macOS utility designed to eliminate tedious file conversion workflows. Instead of opening converter apps, launching command-line tools, or uploading confidential files to web-based converters, **lemonin** brings the conversion UI directly to your mouse pointer.

Simply start dragging any file in Finder, hold down the <kbd>Shift</kbd> key, and a frosted-glass **lemon-slice radial pie menu** appears instantly under your cursor. Hover over your desired target format and release!

```
[ Finder File ] ──( Drag + Hold Shift )──> 🍋 [ Radial Menu ] ──( Drop on Slice )──> [ Converted File ]
```

---

## ✨ Key Features

### 1. 🎯 Effortless "Shift + Drag" Radial Menu
* **Non-intrusive Floating UI**: Appears on demand only when dragging a file and pressing <kbd>Shift</kbd>. Disappears cleanly when released or canceled.
* **Frosted Glass Vibrancy**: Designed with native macOS `.ultraThinMaterial`, dynamic spring hover animations, and sound feedback (`Pop` sound on hover, `Glass` sound on success).
* **Center Hub Preview**: Displays original file icon, filename, and extension right at the heart of the radial wheel.
* **Multi-Layer Slices & Dwell Navigation**: Dwell-hover (~1s) on slices to access deep-layer format variations. Offers two user-selectable submenu styles in Settings:
  * **Concentric Ring**: Expands an outer orbital ring of sub-options.
  * **Drill-down Sub-pie**: Transforms smoothly into a dedicated child wheel with an intuitive "Back Slice".

### 2. ⚡ Comprehensive Native Conversion Engine
Powered entirely by Apple's native frameworks (**ImageIO**, **CoreGraphics**, **PDFKit**, **AVFoundation**) and a bundled high-performance **WebP** engine:
* **Images & Vectors**: Convert seamlessly between `PNG`, `JPEG`, `WEBP`, `TIFF`, `HEIC`, and rasterize `SVG` assets.
  * Automatic Alpha Flattening & Quality Tuning (`0.85`) for JPEG.
  * Native EXIF Orientation Preservation.
* **WebP**: Bundled static-linked universal `cwebp` encoder for ultra-fast, zero-dependency WebP compression.
* **PDF**:
  * Multi-format Image & SVG to PDF (`PNG`, `JPEG`, `WebP`, `HEIC`, `SVG` -> `PDF`).
  * High-resolution First-Page & All-Pages extraction (144 DPI).
  * **Smart PDF Merge**: Choose between `1/pdf` (individual PDFs) or `All/pdf` (merge all dropped files/pages into `{Filename}_combined.pdf`).
* **Media & Audio**:
  * Video to Audio extraction (`MP4` / `MOV` -> `M4A`).
  * Video to Animated `GIF` and Animated `GIF` to `MP4`.
  * Video transcode to `MP4`.
* **Multi-File Batch Conversion**: Drop multiple files at once to convert them all in parallel.
* **Zero Overwrite Safety**: Smart auto-renaming (`file (1).ext`, `file (2).ext`) prevents accidental data loss.

### 3. 🔗 Custom Conversion Pipelines & Action Chaining
Chain conversions, shell commands, and post-processing actions in a single drop!
* **Visual Pipeline Builder**: Build powerful workflows with two tailored editor modes in Settings:
  * **Simple Mode**: Intuitive card-based quick configuration.
  * **Advanced Mode**: Interactive step chain builder with live preview and syntax assistance.
* **Action Steps**:
  * `Convert`: Sequential conversions (e.g. `WebP` -> `PNG` -> `JPEG`).
  * `Run Terminal Command`: Execute custom shell scripts with `{input}`, `{output}`, and `{dir}` tokens.
  * `Copy to Clipboard`: Put converted images or files straight into your system pasteboard.
  * `Reveal in Finder`: Instantly highlight the resulting file in Finder.
  * `Open with Default App`: Launch the result in Preview, QuickTime, or your default viewer.
* **Built-in Presets**:
  * 📋 *WebP to Clipboard*: Convert and copy image directly for instant pasting into Slack, Discord, or Figma.
  * 📄 *Image to PDF & Reveal*: Create PDF and show it in Finder.
  * 📦 *Dual PNG + PDF*: Export both raster image and PDF simultaneously.
  * 🔄 *WebP -> PNG -> JPEG -> Clipboard*: Sequential conversion chain.

### 4. 🎛️ Menu Bar Companion & Settings
* Lives quietly in the macOS menu bar (`NSStatusItem`).
* **Clipboard Conversion**: Convert images directly from your system clipboard via the menu bar.
* **Recent Conversions History**: Quick access to your last 10 conversions with Open, Reveal in Finder, and Clear actions.
* **Configurable Allowed Source Apps**: Restrict drag overlay activation to Finder by default, with optional user-configured source applications in Settings.
* **Destination Folder Control**: Save alongside the original file or to a custom folder.
* **Radial Submenu & Layout**: Choose between Concentric Ring or Drill-down Sub-pie, customize slice ordering, and toggle sound feedback.
* **File-Based Pipeline Storage**: Clean JSON preset storage with automatic backups.

---

## 🗺️ Roadmap & Future Plans

### ✅ Recently Completed
* **Multi-File Batch & Multi-Layer Radial UI**: Batch conversion, dwell-hover navigation, Concentric / Sub-pie modes, and Smart PDF Merge.
* **Custom Pipelines & Builder UI**: Action chaining, terminal command step (`{input}`, `{output}`, `{dir}` tokens), Simple/Advanced builder modes, and file-based JSON presets with backups.
* **Expanded Format Support**: `SVG` rasterization, `GIF` to `MP4`, and `HEIC` support.
* **Menu Bar & Overlay Polish**: Clipboard conversion menu, 10-item recent conversions history, and configurable allowed source applications for drag detection.

### 🔮 Future Horizons
* **OCR Text Extraction**: Extract selectable text from images or scanned PDFs on drop using Apple's **Vision** framework.
* **Quick Look Preview**: Dwell-preview of conversion results before dropping.
* **Global Hotkey & Share Sheet**: Trigger conversion via customizable keyboard shortcuts or system Share Menu.

---

## 🛠️ Tech Stack & Philosophy

* **Language**: Swift 6.0+ (Full Concurrency & `@Sendable` compliance)
* **Architecture**: Strict modular architecture:
  * `LemoninCore`: Conversion engines, pipelines, preferences, geometry, and overlay state machine.
  * `LemoninApp`: App entry point, menu bar lifecycle, and system event monitors.
  * `LemoninTestRunner`: Standalone automated verification runner.
* **Zero External Dependencies**: Built 100% on native macOS system APIs. No Electron, no web views, zero bloatware.

---

## 🏗️ Building & Running

### Prerequisites
* macOS 13.0 (Ventura) or newer
* Xcode 15.0+ or Swift 6.0+ toolchain

### Build Standalone App Bundle
To compile lemonin and package it into a launchable `dist/Lemonin.app` bundle:
```bash
./scripts/build_app.sh
```
The resulting application will be placed in `dist/Lemonin.app`.

### Run Automated Tests
Lemonin includes comprehensive unit and end-to-end integration test suites:
```bash
swift run LemoninTestRunner
```

---

## 👥 Autonomous Development Blueprint

Lemonin is developed under a structured multi-agent workflow coordinated via `agent-blackboard`:
* **Agent Lady** 👑: Lead Orchestrator & Project Manager (Requirement Alignment & Gatekeeper)
* **Subagent Pop** 📐: System Architect & Technical Planner
* **Subagent Min** 💻: Core Developer
* **Subagent Max** 🛡️: Quality & Security Auditor

---

## 📄 License

Distributed under the MIT License. See `LICENSE` for more information.
