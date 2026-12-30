[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)] [string] $Apk,
    [switch] $DebugBuild,
    [switch] $Probe,
    [switch] $Startup,
    [switch] $Arm64Release,
    [ValidateSet('arm64-v8a','armeabi-v7a','x86_64')] [string] $ReleaseAbi,
    [ValidateSet('speech','download')] [string] $Worker,
    [string] $ProbeId
)
$ErrorActionPreference = 'Stop'
# Inspect the actual artifact immediately before installation. Flutter reuses
# app-debug.apk for the reader, the integration listener and standalone tests.
if (($Arm64Release -and $ReleaseAbi) -or
    ($DebugBuild -and ($Arm64Release -or $ReleaseAbi -or $Probe -or $Startup -or $Worker)) -or
    (($Arm64Release -or $ReleaseAbi) -and ($Probe -or $Startup -or $Worker)) -or
    ($Probe -and $Startup) -or ($Worker -and ($Probe -or $Startup)) -or
    ($Worker -and $ProbeId -cnotmatch '^[a-f0-9]{32}$') -or (!$Worker -and $ProbeId)) {
    throw 'Select only one valid probe identity.'
}
$releaseTarget = if ($ReleaseAbi) { $ReleaseAbi } elseif ($Arm64Release) { 'arm64-v8a' } else { $null }
$expected = if ($Worker -eq 'download') { 'dev.omnira.app.probe.jobs' }
    elseif ($Worker -eq 'speech') { 'dev.omnira.app.probe.voice' }
    elseif ($Startup) { 'dev.omnira.app.probe.startup' }
    elseif ($Probe) { 'dev.omnira.app.probe' }
    elseif ($DebugBuild) { 'dev.omnira.app.debug' }
    else { 'dev.omnira.app' }
# Inspecting an APK needs build-tools only. Use adb as an optional SDK hint.
$roots = @($env:ANDROID_HOME, $env:ANDROID_SDK_ROOT)
$adb = Get-Command adb -CommandType Application -ErrorAction SilentlyContinue
if ($adb) { $roots += Split-Path (Split-Path $adb.Source) }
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
if ($DebugBuild -and $badging -cnotcontains 'application-debuggable') {
    throw 'Expected a debuggable APK for dev.omnira.app.debug.'
}
if ($releaseTarget) {
    if ($badging -contains 'application-debuggable' -or
        @($badging | Where-Object { $_ -match '^native-code:' }).Count -ne 1 -or
        !($badging -contains "native-code: '$releaseTarget'")) {
        throw "Expected a non-debuggable $releaseTarget-only release APK."
    }
    $entries = & $aapt list $path
    if ($LASTEXITCODE) { throw 'Cannot inspect the APK contents.' }
    foreach ($library in 'libapp.so','libflutter.so','libomnira_engine.so') {
        if ($entries -cnotcontains "lib/$releaseTarget/$library") {
            throw "Missing runtime library $library from the $releaseTarget release."
        }
    }
    $escapedAbi = [regex]::Escape($releaseTarget)
    if ($entries -match "^lib/(?!$escapedAbi/)|(^|/)(integration_test|fixtures|playground)/|(^|/)omnira[-_](cli|source|server)(\.|$)") {
        throw 'Unexpected architecture or development files in the release APK.'
    }
}
if ($Startup -or $Worker) {
    $name = if ([IO.Path]::DirectorySeparatorChar -eq '\') { 'apksigner.bat' } else { 'apksigner' }
    $signer = Join-Path (Split-Path -Parent $aapt) $name
    if (!(Test-Path -LiteralPath $signer -PathType Leaf)) { throw 'Missing package signer verifier.' }
    $tree = & $aapt dump xmltree $path AndroidManifest.xml
    if ($LASTEXITCODE) { throw 'Cannot inspect test manifest.' }
    $certs = & $signer verify --print-certs $path
    if ($LASTEXITCODE) { throw 'Test APK signature validation failed.' }
    . "$PSScriptRoot/startup-package.ps1"
    if ($Worker) {
        . "$PSScriptRoot/worker-package.ps1"
        Read-WorkerProfile -PackageLine $packageLine[0] -Manifest $tree -Certificates $certs -Worker $Worker -ProbeId $ProbeId |
            ConvertTo-Json -Compress
        return
    }
    Read-StartupProfile -PackageLine $packageLine[0] -Manifest $tree -Certificates $certs |
        ConvertTo-Json -Compress
    return
}
Write-Output "Verified Android package $expected"
