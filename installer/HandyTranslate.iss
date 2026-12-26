; Inno Setup script for 随手译 (Handy Translate). Built by scripts/build_installer.ps1, which passes AppVersion and SourceDir.
; Two packages share it: the full one carries .NET; with FrameworkDependent=<major> it builds the small one, which runs on
; the shared .NET desktop runtime, checks for that runtime first, and removes the runtime files a full install left.
; Installs per user (no admin). Settings, API keys and history live in %LOCALAPPDATA%\HandyTranslate and are
; never part of the package; uninstalling leaves them in place.
; Up to 1.0.3 the app was 译取 (YiQu): installed as {autopf}\YiQu\YiQu.exe with data in %LOCALAPPDATA%\YiQu.
; The AppId is unchanged, so upgrading replaces it: the old folder, shortcuts and autostart entry are removed here,
; and the app moves the data folder itself on first start.

#define AppDisplayName "随手译"
#define PreviousDisplayName "译取"
#define LegacyName "YiQu"

#ifndef AppVersion
  #error AppVersion must be defined (run scripts/build_installer.ps1)
#endif
#ifndef SourceDir
  #error SourceDir must be defined (run scripts/build_installer.ps1)
#endif
#ifdef FrameworkDependent
  #ifndef RuntimeFiles
    #error RuntimeFiles must be defined with FrameworkDependent (run scripts/build_installer.ps1)
  #endif
#endif

[Setup]
AppId={{6F1C2B9E-3A57-4C1E-9B7D-2E8A41D3C0F5}
AppName={#AppDisplayName}
AppVerName={#AppDisplayName} {#AppVersion}
AppVersion={#AppVersion}
AppPublisher=Handy Translate
VersionInfoVersion={#AppVersion}
DefaultDirName={autopf}\HandyTranslate
; Upgrades from 译取 move to the new folder instead of keeping {autopf}\YiQu.
UsePreviousAppDir=no
DefaultGroupName={#AppDisplayName}
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763
OutputDir=..\release
#ifdef FrameworkDependent
OutputBaseFilename=HandyTranslate-Setup-{#AppVersion}-dotnet{#FrameworkDependent}
#else
OutputBaseFilename=HandyTranslate-Setup-{#AppVersion}
#endif
SetupIconFile=..\src\HandyTranslate\Assets\HandyTranslate.ico
UninstallDisplayIcon={app}\HandyTranslate.exe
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
; Program files of 译取 when it was installed into the folder now used.
Type: files; Name: "{app}\{#LegacyName}.*"
#ifdef FrameworkDependent
; The .NET files of a full install. Left in place, they would make the app start on that partial copy of .NET.
#include RuntimeFiles
#endif

[Files]
#ifdef FrameworkDependent
; Put the probe first in the solid archive. These are the same files that will be installed.
Source: "{#SourceDir}\HandyTranslate.*"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#SourceDir}\*"; Excludes: "HandyTranslate.*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
#else
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
#endif

[Icons]
Name: "{autoprograms}\{#AppDisplayName}"; Filename: "{app}\HandyTranslate.exe"
Name: "{autodesktop}\{#AppDisplayName}"; Filename: "{app}\HandyTranslate.exe"; Tasks: desktopicon

[Registry]
; 译取 registered its autostart entry under its own name.
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: none; ValueName: "{#LegacyName}"; Flags: deletevalue
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "HandyTranslate"; ValueData: """{app}\HandyTranslate.exe"""; Flags: uninsdeletevalue; Tasks: autostart

[Run]
Filename: "{app}\HandyTranslate.exe"; Description: "{cm:LaunchProgram,{#AppDisplayName}}"; Flags: nowait postinstall skipifsilent
; The app's updater runs setup silently with /RELAUNCH=1 (show the window) or /RELAUNCH=2 (stay in the tray).
Filename: "{app}\HandyTranslate.exe"; Parameters: "--updated"; Flags: nowait; Check: RelaunchAfterUpdate('1')
Filename: "{app}\HandyTranslate.exe"; Parameters: "--updated --background"; Flags: nowait; Check: RelaunchAfterUpdate('2')

[Code]
var
  LegacyDir: String;

function RelaunchAfterUpdate(Mode: String): Boolean;
begin
  Result := ExpandConstant('{param:RELAUNCH|0}') = Mode;
end;

// The tray app hides instead of closing, so copies are stopped by name, only when they run from Dir.
procedure StopRunningFrom(const ProcessName, Dir: String);
var
  ResultCode: Integer;
begin
  Exec(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
    '-NoProfile -NonInteractive -Command "$d = ''' + AddBackslash(Dir) + '''; ' +
    'Get-Process ' + ProcessName + ' -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith($d, [StringComparison]::OrdinalIgnoreCase) } | Stop-Process -Force; Start-Sleep -Milliseconds 500"',
    '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
end;

// Restart Manager only covers the new folder, so a running 译取 is stopped here before its files are removed.
function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := '';
  if not RegQueryStringValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{6F1C2B9E-3A57-4C1E-9B7D-2E8A41D3C0F5}_is1',
      'Inno Setup: App Path', LegacyDir) or not FileExists(AddBackslash(LegacyDir) + '{#LegacyName}.exe') then
    LegacyDir := ''
  else
    StopRunningFrom('{#LegacyName}', LegacyDir);
end;

// The old folder is removed only when it is 译取's own default folder; a custom folder could hold other files.
procedure CurStepChanged(CurStep: TSetupStep);
begin
  if (CurStep = ssPostInstall) and (LegacyDir <> '')
      and (CompareText(RemoveBackslash(LegacyDir), RemoveBackslash(ExpandConstant('{app}'))) <> 0)
      and (CompareText(ExtractFileName(RemoveBackslash(LegacyDir)), '{#LegacyName}') = 0) then
    DelTree(LegacyDir, True, True, True);
end;

#ifdef FrameworkDependent
const
  RuntimeMajor = '{#FrameworkDependent}';
  RuntimePage = 'https://dotnet.microsoft.com/download/dotnet/{#FrameworkDependent}.0';

function SetEnvironmentVariable(Name, Value: String): Boolean;
  external 'SetEnvironmentVariableW@kernel32.dll stdcall';

// Let the x64 apphost resolve both frameworks with the actual runtimeconfig. A directory alone
// may be empty, contain a preview or belong to a different .NET installation than the host uses.
function HasDesktopRuntime(): Boolean;
var
  Previous: String;
  ExitCode: Integer;
begin
  Result := False;
  try
    ExtractTemporaryFile('HandyTranslate.exe');
    ExtractTemporaryFile('HandyTranslate.dll');
    ExtractTemporaryFile('HandyTranslate.deps.json');
    ExtractTemporaryFile('HandyTranslate.runtimeconfig.json');
    // Suppress the host's own prompt only for this check, including during unattended updates.
    Previous := GetEnv('DOTNET_DISABLE_GUI_ERRORS');
    if not SetEnvironmentVariable('DOTNET_DISABLE_GUI_ERRORS', '1') then
      Exit;
    try
      Result := Exec(ExpandConstant('{tmp}\HandyTranslate.exe'), '--check-runtime',
        ExpandConstant('{tmp}'), SW_HIDE, ewWaitUntilTerminated, ExitCode) and (ExitCode = 0);
      Log('Desktop runtime check result: ' + IntToStr(ExitCode));
    finally
      SetEnvironmentVariable('DOTNET_DISABLE_GUI_ERRORS', Previous);
    end;
  except
    Log('Desktop runtime check failed: ' + GetExceptionMessage);
  end;
end;

function InitializeSetup(): Boolean;
var
  OldDir: String;
  ErrorCode: Integer;
begin
  Result := HasDesktopRuntime();
  if Result then
    Exit;
  Log('.NET ' + RuntimeMajor + ' desktop runtime check failed; setup stops.');
  if WizardSilent() then
  begin
    // An update started from the app, which has quit for it: start the installed version again rather than leave none.
    if (ExpandConstant('{param:RELAUNCH|0}') <> '0')
        and RegQueryStringValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{6F1C2B9E-3A57-4C1E-9B7D-2E8A41D3C0F5}_is1', 'Inno Setup: App Path', OldDir)
        and FileExists(AddBackslash(OldDir) + 'HandyTranslate.exe') then
      Exec(AddBackslash(OldDir) + 'HandyTranslate.exe', '--background', '', SW_SHOWNORMAL, ewNoWait, ErrorCode);
  end
  else if MsgBox('无法加载 .NET ' + RuntimeMajor + ' 桌面运行时（x64），安装已停止。' + #13#10#13#10 +
      '可以改用完整安装包 HandyTranslate-Setup-{#AppVersion}.exe，它自带运行时，不需要另外安装；' +
      '也可以先安装或修复 .NET ' + RuntimeMajor + ' 桌面运行时，再运行这个安装包。' + #13#10#13#10 +
      '现在打开微软的 .NET ' + RuntimeMajor + ' 下载页面吗？', mbConfirmation, MB_YESNO) = IDYES then
    ShellExec('open', RuntimePage, '', '', SW_SHOWNORMAL, ewNoWait, ErrorCode);
end;
#endif

// The uninstaller has no Restart Manager step.
function InitializeUninstall(): Boolean;
begin
  StopRunningFrom('HandyTranslate', ExpandConstant('{app}'));
  Result := True;
end;
