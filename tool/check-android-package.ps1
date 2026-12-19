[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)] [string] $Apk,
    [switch] $Probe,
    [switch] $Startup
)
$ErrorActionPreference = 'Stop'
# Inspect the actual artifact immediately before installation. Flutter reuses
# app-debug.apk for the reader, the integration listener and standalone tests.
if ($Probe -and $Startup) { throw 'Select only one probe identity.' }
$expected = if ($Startup) { 'dev.nextreader.app.probe.startup' } elseif ($Probe) { 'dev.nextreader.app.probe' } else { 'dev.nextreader.app' }
$platformTools = Split-Path (Get-Command adb -CommandType Application).Source
$roots = @($env:ANDROID_HOME, $env:ANDROID_SDK_ROOT, (Split-Path $platformTools))
$aapt = $null
foreach ($root in $roots) {
    if (!$root) { continue }
    $tools = Join-Path $root 'build-tools'
    if (!(Test-Path -LiteralPath $tools -PathType Container)) { continue }
    $binary = if ([IO.Path]::DirectorySeparatorChar -eq '\') { 'aapt.exe' } else { 'aapt' }
    $aapt = Get-ChildItem -LiteralPath $tools -Directory |
        Where-Object { $_.Name -match '^\d+\.\d+\.\d+$' } |
        Sort-Object -Property { [version]$_.Name } -Descending |
        ForEach-Object { Join-Path $_.FullName $binary } |
        Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } |
        Select-Object -First 1
    if ($aapt) { break }
}
if (!$aapt) { throw 'Android SDK build-tools (aapt) required to verify the APK before installation.' }
$path = (Resolve-Path -LiteralPath $Apk).Path
$badging = & $aapt dump badging $path
if ($LASTEXITCODE) { throw 'Cannot read APK identity. Nothing installed.' }
$packageLine = @($badging | Where-Object { $_ -match '^package: ' })
if ($packageLine.Count -ne 1 -or $packageLine[0] -cnotmatch "^package: name='([^']+)'" -or $Matches[1] -cne $expected) {
    throw "Expected $expected. Refusing to install a different APK."
}
if ($Startup) {
    . "$PSScriptRoot/startup-package.ps1"
    $name = if ([IO.Path]::DirectorySeparatorChar -eq '\') { 'apksigner.bat' } else { 'apksigner' }
    $signer = Join-Path (Split-Path -Parent $aapt) $name
    if (!(Test-Path -LiteralPath $signer -PathType Leaf)) { throw 'Missing package signer verifier.' }
    $tree = & $aapt dump xmltree $path AndroidManifest.xml
    if ($LASTEXITCODE) { throw 'Cannot inspect startup manifest.' }
    $certs = & $signer verify --print-certs $path
    if ($LASTEXITCODE) { throw 'Startup APK signature validation failed.' }
    Read-StartupProfile -PackageLine $packageLine[0] -Manifest $tree -Certificates $certs |
        ConvertTo-Json -Compress
    return
}
Write-Output "Verified Android package $expected"
