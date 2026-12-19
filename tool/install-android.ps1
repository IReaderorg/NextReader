[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)] [string] $Device,
    [ValidatePattern('^[0-9a-f]{32}$')] [string] $ProbeId
)
$ErrorActionPreference = 'Stop'
$abis = adb -s $Device shell getprop ro.product.cpu.abilist
if ($LASTEXITCODE -or !$abis) { throw 'Unable to read device architecture.' }
$targets = @{ 'x86_64' = 'android-x64'; 'arm64-v8a' = 'android-arm64'; 'armeabi-v7a' = 'android-arm' }
$target = $abis.Trim().Split(',') | ForEach-Object { $targets[$_] } |
    Where-Object { $_ } | Select-Object -First 1
if (!$target) { throw 'Unsupported device architecture.' }

Push-Location (Join-Path $PSScriptRoot '../app')
try {
    $build = @('build','apk','--no-pub','--debug','--target-platform',$target)
    if ($ProbeId) {
        $build += @('-t','integration_test/android_probe.dart',"--dart-define=NEXTREADER_PROBE_ID=$ProbeId")
    }
    flutter @build
    if ($LASTEXITCODE) { throw 'Android build failed.' }
    $apk = 'build/app/outputs/flutter-apk/app-debug.apk'
    # Keep the inspected APK open for reading through install. On Windows this
    # prevents a concurrent build from replacing it between those two steps.
    $reader = [IO.File]::OpenRead((Resolve-Path -LiteralPath $apk).Path)
    try {
        & "$PSScriptRoot/check-android-package.ps1" -Apk $apk -Probe:([bool]$ProbeId)
        adb -s $Device install --no-streaming -r -t $apk
        if ($LASTEXITCODE) { throw 'Android install failed. No uninstall was attempted.' }
    } finally {
        $reader.Dispose()
    }
} finally {
    Pop-Location
}
