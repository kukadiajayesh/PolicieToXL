# Insurance Policy Extractor — Native macOS (SwiftUI)

A native macOS desktop application written in **SwiftUI** and Swift. It runs in a single process using Apple's built-in system frameworks (`PDFKit`, `Security`, `AppKit`, `UniformTypeIdentifiers`, `UserNotifications`) with **zero third-party package dependencies**.

```
macos/
├── Package.swift               # Swift Package Manager manifest (macOS 13+)
├── Info.plist                  # macOS application bundle metadata
├── build.sh                    # Compiles release binary, builds .app, and generates .dmg
├── Sources/InsurancePolicyExtractor/
│   ├── App/                    # App entry point, central AppState, notifications, paths
│   ├── Models/                 # Document fields, extracted rows, queue items, models, watcher state
│   ├── Services/               # Gemini client, Keychain storage, PDFKit reader, Excel export, watcher
│   ├── Views/                  # SwiftUI views: Intake, Grid, Verify sheet, Watcher, Settings, Usage
│   └── Resources/              # Gemini prompt templates (extract.txt, vision.txt)
└── Tests/                      # Unit test suite (XCTest)
```

## Key Features

- **Native macOS SwiftUI UI:**
  - Modern `NavigationSplitView` sidebar (Extract, Watcher, History, Usage, Settings).
  - Drag-and-drop intake queue for PDF files and folders.
  - Multi-column editable `Table` for extracted insurance policies and vehicle fitness certificates.
  - One-click "Copy as CSV" to system clipboard and export to `.xlsx` or `.csv`.
- **Side-by-Side PDF Inspection & Highlighting:**
  - Integrated native `PDFKit` `PDFView`.
  - Clicking any field immediately jumps to its page and highlights the bounding box on the original document.
  - In-place editing of fields directly in the inspector.
- **Folder Watcher:**
  - Background monitoring of a watched directory for new PDF policies.
  - File stability check to ensure files are fully written before processing.
  - Appends rows to Excel (`.xlsx`) or `.csv`.
  - Desktop notifications on completion and rate limit backoff.
- **Menu Bar Extra (Tray):**
  - Lives in the macOS menu bar (`NSStatusItem`).
  - Closing the main window while the watcher is running keeps the app active in the menu bar.
  - Quick access to pause/resume watching, open the watch folder in Finder, or bring windows to front.
- **macOS Keychain Security:**
  - Gemini API key is encrypted and stored in the user's macOS Keychain (`kSecClassGenericPassword`).
  - Supports `GEMINI_API_KEY` and `GOOGLE_API_KEY` environment variables.
  - Automatic migration from legacy `~/.pdfxl_config.json`.
- **Model Fallback & Usage Tracking:**
  - Probes available Gemini models (`gemini-2.5-flash`, `gemini-2.0-flash`, `gemini-1.5-flash`).
  - Automatic fallback on quota or rate-limit errors.
  - Daily token usage tracking matching Google quota boundaries (midnight Pacific Time).

## Building & Testing

### Requirements
- macOS 13.0 (Ventura) or newer
- Xcode 15+ or Xcode Command Line Tools (`swift`, `codesign`, `hdiutil`)

### Run Tests
```bash
cd macos
swift test
```

### Build .app Bundle & DMG Installer
```bash
chmod +x macos/build.sh
./macos/build.sh --version 1.0.0
```
This produces:
- `macos/dist/InsurancePolicyExtractor.app` (ad-hoc signed application bundle)
- `macos/dist/InsurancePolicyExtractor-macos.dmg` (drag-to-Applications disk image)

### Run in Development
```bash
cd macos
swift run InsurancePolicyExtractor
```
Or open the `macos/` folder directly in Xcode:
```bash
xed macos/
```
