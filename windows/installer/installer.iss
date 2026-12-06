; Inno Setup script for the native Windows (WPF) Insurance Policy Extractor.
;
; One InsurancePolicyExtractorSetup.exe bundles BOTH self-contained builds
; (win-x64 and win-x86, from `dotnet publish`) and installs the one matching
; the machine. No .NET runtime, browser or VC++ redistributable is needed.
; Windows 10 and 11 only.
;
; The AppId is the same as the old Python/browser build's, so installing this
; upgrades an existing install in place; [InstallDelete] clears the old
; PyInstaller files first. Settings and the API key are imported by the app on
; its first run (from ~/.pdfxl_config.json).
;
; Build: windows\build.ps1 (publishes both architectures, then runs ISCC).
; Output: windows\installer\Output\InsurancePolicyExtractorSetup.exe

#define MyAppName "Insurance Policy Extractor"
#define MyAppVersion GetEnv("APP_VERSION")
#if MyAppVersion == ""
  #define MyAppVersion "1.0.0"
#endif
#define MyAppPublisher "Insurance Policy Extractor"
#define MyAppExeName "InsurancePolicyExtractor.exe"
#define SourceDirX64 "..\publish\win-x64"
#define SourceDirX86 "..\publish\win-x86"

[Setup]
AppId={{7B4B6C8C-6C1E-4E9D-9D2C-4A2E9E9B7A11}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher={#MyAppPublisher}
DefaultDirName={autopf}\{#MyAppName}
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
OutputDir=Output
OutputBaseFilename=InsurancePolicyExtractorSetup
Compression=lzma2
SolidCompression=yes
SetupIconFile=..\..\assets\icon.ico
UninstallDisplayIcon={app}\{#MyAppExeName}
; Windows 10 1607+ (.NET 10's floor).
MinVersion=10.0.14393
ArchitecturesInstallIn64BitMode=x64compatible
WizardStyle=modern
; The app holds this mutex while running (see SingleInstance.cs); setup asks
; the user to quit it rather than failing on locked files.
AppMutex=InsurancePolicyExtractor.Instance
CloseApplications=yes

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "Create a &desktop shortcut"; GroupDescription: "Additional icons:"; Flags: unchecked

[InstallDelete]
; Leftovers of the previous Python (PyInstaller) build in the same folder.
Type: filesandordirs; Name: "{app}\_internal"
Type: filesandordirs; Name: "{app}\frontend"
Type: files; Name: "{app}\base_library.zip"

[Files]
Source: "{#SourceDirX64}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs; Check: Is64BitInstallMode
Source: "{#SourceDirX86}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs; Check: not Is64BitInstallMode

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{group}\Uninstall {#MyAppName}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "Launch {#MyAppName}"; Flags: nowait postinstall skipifsilent
