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
$compat = Join-Path $root "build\installer\compat-$id"

# A different publish directory alone does not invalidate a cached apphost. Keep the opt-out
# host's intermediate files separate. Only its executable goes in the full installer.
$publish = @('publish', $project, '-c', 'Release', '-r', 'win-x64', '-p:DebugType=None', '-p:DebugSymbols=false')
& $dotnet @publish --self-contained true -o $stage -p:CETCompat=true
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
& $dotnet @publish --self-contained false -o $small -p:CETCompat=true
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
& $dotnet @publish --self-contained true --artifacts-path "$compat\artifacts" -o "$compat\publish" -p:CETCompat=false
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
$compatHost = Join-Path $compat 'publish\HandyTranslate.exe'

function Assert-LauncherCet([string]$Path, [bool]$Expected) {
    $stream = [IO.File]::OpenRead($Path)
    try {
        $pe = [System.Reflection.PortableExecutable.PEReader]::new($stream)
        try {
            # IMAGE_DEBUG_TYPE_EX_DLLCHARACTERISTICS (20), IMAGE_DLLCHARACTERISTICS_EX_CET_COMPAT (bit 0).
            $entry = @($pe.ReadDebugDirectory() | Where-Object { [int]$_.Type -eq 20 })
            if ($pe.PEHeaders.CoffHeader.Machine -ne 'Amd64' -or $entry.Count -ne 1 -or $entry[0].DataSize -lt 1) {
                throw "Cannot verify x64 launcher CET metadata in $Path"
            }
            $stream.Position = $entry[0].DataPointer
            $flags = $stream.ReadByte()
            if ($flags -lt 0 -or [bool]($flags -band 1) -ne $Expected) { throw "Expected CET=$Expected in $Path" }
        } finally { $pe.Dispose() }
    } finally { $stream.Dispose() }
}
Assert-LauncherCet (Join-Path $stage 'HandyTranslate.exe') $true
Assert-LauncherCet (Join-Path $small 'HandyTranslate.exe') $true
Assert-LauncherCet $compatHost $false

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
& $iscc "/DAppVersion=$version" "/DSourceDir=$stage" "/DCompatHost=$compatHost" $script
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
& $iscc "/DAppVersion=$version" "/DSourceDir=$small" "/DFrameworkDependent=$major" "/DRuntimeFiles=$runtimeFiles" $script
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
Get-Item (Join-Path $root "release\HandyTranslate-Setup-$version.exe"), (Join-Path $root "release\HandyTranslate-Setup-$version-dotnet$major.exe")
