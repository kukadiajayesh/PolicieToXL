# Insurance Policy Extractor — native Windows app

A C#/WPF rewrite of the Python/React app in the repository root. Everything runs
in one process: no Python, no browser and no local web server. Windows 10/11, x64 or x86.

```
src/PdfXl.Core/         all logic (PDF text/boxes, Gemini, previews, folder watcher, Excel, history)
src/PdfXl.App/          WPF UI, notification-area icon (InsurancePolicyExtractor.exe)
src/PdfXl.Cli/          command line: pdfxl <folder> [out.xlsx] [--model NAME]
tests/PdfXl.Core.Tests/ unit + parity tests (compare against fixtures from the Python/JS code)
tools/                  fixture generators (run against the old code; delete with it)
installer/              Inno Setup script
```

## Build and test

Needs the .NET 10 SDK (or newer). Core, tests and CLI also run on macOS/Linux; the
WPF project compiles anywhere but only runs on Windows.

```
dotnet test --project tests/PdfXl.Core.Tests
dotnet build PdfXl.slnx
dotnet run --project src/PdfXl.App                       # Windows only
GEMINI_API_KEY=... dotnet run --project src/PdfXl.Cli -- ../PDFs/Insurance
```

Installer (Windows, needs Inno Setup 6): `powershell -ExecutionPolicy Bypass -File build.ps1 -Version 1.2.3`.
CI (`.github/workflows/windows-app.yml`) runs the tests, publishes both architectures,
opens every window once (`InsurancePolicyExtractor.exe --smoke-test`) and builds the installer.

## Where things are stored

`%APPDATA%\InsurancePolicyExtractor\` (override with `PDFXL_DATA_DIR`): `config.json`
(the API key encrypted with Windows DPAPI), `gemini_usage.json`, `task_history.json`,
`crash.log`. On first run the old build's `~/.pdfxl_config.json` and `~/.pdfxl_usage.json`
are imported. Task history from the browser version can't be carried over.

## Differences from the browser version

- Remote access (password / ngrok) is gone.
- Closing the window while the folder watcher is on hides it to the notification area;
  Quit (button or tray menu) exits and saves any rows waiting for a locked workbook.
- Starting the app again brings the running window to the front.
- `--minimized` starts in the notification area when watching is on.
