$ErrorActionPreference = 'Stop'
# Builds two installers with Inno Setup:
#   release\HandyTranslate-Setup-<version>.exe           self-contained (no .NET install needed)
#   release\HandyTranslate-Setup-<version>-dotnet<N>.exe  small, runs on the shared .NET <N> desktop runtime
# Only program files are staged; user settings, API keys and history stay in %LOCALAPPDATA%\HandyTranslate.
$env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'
$env:DOTNET_SKIP_FIRST_TIME_EXPERIENCE = '1'
$root = Split-Path $PSScriptRoot -Parent
# Uses a repository-local SDK in .tools\dotnet when present, otherwise the installed one.
$dotnet = Join-Path $root '.tools\dotnet\dotnet.exe'
if (!(Test-Path $dotnet)) { $dotnet = 'dotnet' }
$iscc = @("$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe", "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe", "$env:ProgramFiles\Inno Setup 6\ISCC.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
if (!$iscc) { throw 'Inno Setup 6 not found. Install it with: winget install JRSoftware.InnoSetup' }

$project = Join-Path $root 'src\HandyTranslate\HandyTranslate.csproj'
$version = ([xml](Get-Content $project -Raw)).Project.PropertyGroup.Version | Where-Object { $_ } | Select-Object -First 1
if (!$version) { throw 'Version missing in HandyTranslate.csproj' }
$framework = ([xml](Get-Content $project -Raw)).Project.PropertyGroup.TargetFramework | Where-Object { $_ } | Select-Object -First 1
if ($framework -notmatch '^net(\d+)\.') { throw "Unexpected TargetFramework: $framework" }
$major = $Matches[1]
$id = [Guid]::NewGuid().ToString('N')
$stage = Join-Path $root "build\installer\app-$id"
$small = Join-Path $root "build\installer\small-$id"

& $dotnet publish $project -c Release -r win-x64 --self-contained true -o $stage -p:DebugType=None -p:DebugSymbols=false
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
& $dotnet publish $project -c Release -r win-x64 --self-contained false -o $small -p:DebugType=None -p:DebugSymbols=false
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

# Refuse to package anything that looks like user data or configuration.
$unexpected = Get-ChildItem $stage, $small -Recurse -File | Where-Object { $_.Name -match '^(settings|history).*\.json$' -or $_.Extension -in '.lnk', '.env', '.key' }
if ($unexpected) { throw "Unexpected files in package: $($unexpected.FullName -join ', ')" }

# What only the full package has (the .NET runtime), for the small installer to remove after a full install.
function Get-Relative($dir) { Get-ChildItem $dir -Recurse -File | ForEach-Object { $_.FullName.Substring($dir.Length + 1) } }
$own = [Collections.Generic.HashSet[string]]::new([string[]](Get-Relative $small), [StringComparer]::OrdinalIgnoreCase)
$entries = foreach ($item in Get-ChildItem $stage) {
    if ($item.PSIsContainer) {
        $inside = @(Get-Relative $item.FullName | ForEach-Object { "$($item.Name)\$_" })
        if (-not ($inside | Where-Object { $own.Contains($_) })) { "Type: filesandordirs; Name: `"{app}\$($item.Name)`"" }
        else { $inside | Where-Object { -not $own.Contains($_) } | ForEach-Object { "Type: files; Name: `"{app}\$_`"" } }
    } elseif (-not $own.Contains($item.Name)) { "Type: files; Name: `"{app}\$($item.Name)`"" }
}
if (-not ($entries -match '\\hostfxr\.dll"') -or ($entries -match '\\HandyTranslate\.(exe|dll)"')) { throw 'Runtime file list is wrong' }
$runtimeFiles = Join-Path $root "build\installer\runtime-files-$id.iss"
Set-Content -Path $runtimeFiles -Value $entries -Encoding utf8

$script = Join-Path $root 'installer\HandyTranslate.iss'
& $iscc "/DAppVersion=$version" "/DSourceDir=$stage" $script
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
& $iscc "/DAppVersion=$version" "/DSourceDir=$small" "/DFrameworkDependent=$major" "/DRuntimeFiles=$runtimeFiles" $script
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
Get-Item (Join-Path $root "release\HandyTranslate-Setup-$version.exe"), (Join-Path $root "release\HandyTranslate-Setup-$version-dotnet$major.exe")
