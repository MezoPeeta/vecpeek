# Builds dist\VecPeek-<version>-x64.zip and, with Inno Setup 6.3+, ...-x64-setup.exe.
param(
    [Parameter(Mandatory)][ValidatePattern('^\d+\.\d+\.\d+$')][string]$Version,
    [string]$InnoSetup # Folder with ISCC.exe, if it isn't found by itself
)
$ErrorActionPreference = 'Stop'

$root = Split-Path $PSScriptRoot
$resvg = "$root\vendor\resvg-0.51.0"
$rust = '1.101.0'
if (-not (Select-String -Quiet -SimpleMatch 'resolve_string: Box::new(|_, _, _| None)' "$resvg\crates\c-api\lib.rs")) {
    throw 'patches\resvg-no-external-files.patch is not applied. Do not ship without it.'
}

function Invoke-Checked([string]$Exe, [string[]]$Arguments) {
    & $Exe @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Exe failed with exit code $LASTEXITCODE" }
}

# Build, keeping this machine's folder names out of the DLL.
Push-Location $resvg
$oldFlags = $env:RUSTFLAGS
try {
    $env:RUSTFLAGS = "-C target-feature=+crt-static --remap-path-prefix=$resvg=resvg"
    Invoke-Checked cargo @("+$rust", 'build', '--release', '--offline', '--quiet', '-p', 'resvg-capi')
    $crates = (cargo "+$rust" metadata --offline --format-version 1 | ConvertFrom-Json).packages
    $used = cargo "+$rust" tree --offline -p resvg-capi -e normal --target x86_64-pc-windows-msvc --prefix none -f '{p}' |
        ForEach-Object { ($_ -split ' ')[0..1] -join ' ' } | Where-Object { $_.Trim() } | Sort-Object -Unique
} finally {
    $env:RUSTFLAGS = $oldFlags
    Pop-Location
}
Push-Location $root
try {
    Invoke-Checked zig @('build', 'test')
    Invoke-Checked zig @('build', '-Dstrip', '--prefix', "$root\dist\build")
} finally { Pop-Location }

$stage = "$root\dist\VecPeek-$Version-x64"
if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
New-Item -ItemType Directory -Force $stage | Out-Null
Copy-Item "$root\dist\build\bin\vecpeek.dll", "$PSScriptRoot\install.cmd", "$PSScriptRoot\uninstall.cmd", "$root\README.md" $stage
if (Test-Path "$root\LICENSE") { Copy-Item "$root\LICENSE" $stage }
Copy-Item -Recurse "$root\docs" $stage # Pictures used by the README

# The licences of everything linked into the DLL require their notices to be included.
$text = [System.Text.StringBuilder]::new()
[void]$text.AppendLine("VecPeek includes the Rust and Zig standard libraries (MIT) and these libraries:`r`n")
foreach ($entry in $used) {
    $name, $crateVersion = $entry -split ' v'
    $crate = $crates | Where-Object { $_.name -eq $name -and $_.version -eq $crateVersion } | Select-Object -First 1
    if (-not $crate) { throw "No metadata for $entry" }
    [void]$text.AppendLine(('=' * 78) + "`r`n$entry  ($($crate.license))  $($crate.repository)`r`n")
    $files = Get-ChildItem (Split-Path $crate.manifest_path) -File | Where-Object { $_.Name -match '^(LICEN[SC]E|COPYING|NOTICE|UNLICENSE)' }
    if (-not $files) { Write-Warning "$entry ships no licence file; only its licence name is listed." }
    foreach ($file in $files) {
        [void]$text.AppendLine("--- $($file.Name)`r`n" + [IO.File]::ReadAllText($file.FullName) + "`r`n")
    }
}
[IO.File]::WriteAllText("$stage\LICENSES.txt", $text.ToString())

$zip = "$stage.zip"
Compress-Archive -Path $stage -DestinationPath $zip -Force
$outputs = @($zip)

if (-not $InnoSetup) {
    $InnoSetup = 'HKLM:\SOFTWARE\WOW6432Node', 'HKLM:\SOFTWARE', 'HKCU:\Software' |
        ForEach-Object { Get-ItemProperty "$_\Microsoft\Windows\CurrentVersion\Uninstall\Inno Setup *_is1" -ErrorAction SilentlyContinue } |
        Select-Object -First 1 -ExpandProperty InstallLocation
}
if ($InnoSetup -and (Test-Path (Join-Path $InnoSetup 'ISCC.exe'))) {
    Invoke-Checked (Join-Path $InnoSetup 'ISCC.exe') @('/Qp', "/DVersion=$Version", "/DSource=$stage", "/DOutput=$root\dist", "$PSScriptRoot\installer.iss")
    $outputs += "$stage-setup.exe"
} else {
    Write-Warning 'Inno Setup was not found, so only the zip was built. Pass its folder with -InnoSetup.'
}

foreach ($file in $outputs) {
    Write-Output "$file ($([math]::Round((Get-Item $file).Length / 1MB, 1)) MB)"
    Write-Output "  SHA256 $((Get-FileHash $file).Hash)"
}
