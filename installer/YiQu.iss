; Inno Setup script for 随手译 (named 译取 up to 1.0.3). Built by scripts/build_installer.ps1, which passes AppVersion and SourceDir.
; Installs per user (no admin). Settings, API keys and history live in %LOCALAPPDATA%\YiQu and are
; never part of the package; uninstalling leaves them in place. AppId, the install folder and the
; executable keep the YiQu names so upgrades from 译取 replace it in place.

#define AppDisplayName "随手译"
#define PreviousDisplayName "译取"

#ifndef AppVersion
  #error AppVersion must be defined (run scripts/build_installer.ps1)
#endif
#ifndef SourceDir
  #error SourceDir must be defined (run scripts/build_installer.ps1)
#endif

[Setup]
AppId={{6F1C2B9E-3A57-4C1E-9B7D-2E8A41D3C0F5}
AppName={#AppDisplayName}
AppVerName={#AppDisplayName} {#AppVersion}
AppVersion={#AppVersion}
AppPublisher=YiQu
VersionInfoVersion={#AppVersion}
DefaultDirName={autopf}\YiQu
DefaultGroupName={#AppDisplayName}
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763
OutputDir=..\release
OutputBaseFilename=YiQu-Setup-{#AppVersion}
SetupIconFile=..\src\YiQu\Assets\YiQu.ico
UninstallDisplayIcon={app}\YiQu.exe
UninstallDisplayName={#AppDisplayName}
WizardStyle=modern
ShowLanguageDialog=no
Compression=lzma2/ultra64
SolidCompression=yes
; The app keeps running in the tray when its window is closed; Restart Manager closes it before replacing files
; (the app exits on session-end requests). No AppMutex: it would stop setup before that step.

CloseApplications=force
RestartApplications=no

[Languages]
; Unofficial translation from jrsoftware/issrc (tag is-6_7_3), Files/Languages/Unofficial.
Name: "chinesesimp"; MessagesFile: "Languages\ChineseSimplified.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"
Name: "autostart"; Description: "开机时自动启动{#AppDisplayName}"; GroupDescription: "启动选项："; Flags: unchecked

[InstallDelete]
; Shortcuts under the previous name; the new ones below replace them.
Type: files; Name: "{autoprograms}\{#PreviousDisplayName}.lnk"
Type: files; Name: "{autodesktop}\{#PreviousDisplayName}.lnk"

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#AppDisplayName}"; Filename: "{app}\YiQu.exe"
Name: "{autodesktop}\{#AppDisplayName}"; Filename: "{app}\YiQu.exe"; Tasks: desktopicon

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "YiQu"; ValueData: """{app}\YiQu.exe"""; Flags: uninsdeletevalue; Tasks: autostart

[Run]
Filename: "{app}\YiQu.exe"; Description: "{cm:LaunchProgram,{#AppDisplayName}}"; Flags: nowait postinstall skipifsilent

[Code]
// The uninstaller has no Restart Manager step, and the tray app hides instead of closing.
// Stop only copies running from this install folder before files are removed.
function InitializeUninstall(): Boolean;
var
  ResultCode: Integer;
begin
  Exec(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
    '-NoProfile -NonInteractive -Command "$d = ''' + ExpandConstant('{app}') + '\''; ' +
    'Get-Process YiQu -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith($d, [StringComparison]::OrdinalIgnoreCase) } | Stop-Process -Force; Start-Sleep -Milliseconds 500"',
    '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  Result := True;
end;