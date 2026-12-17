[CmdletBinding()]
param([Parameter(Mandatory=$true)] [string] $Device)
$ErrorActionPreference = 'Stop'

# The harness has its own application ID. Never replace or uninstall the reader.
$package = 'dev.nextreader.app.probe'
$nonce = [Guid]::NewGuid().ToString('N')
Push-Location (Join-Path $PSScriptRoot '../app')
try {
    flutter build apk --no-pub --debug --target-platform android-arm64 -t integration_test/android_probe.dart --dart-define=NEXTREADER_REQUIRE_JS_HOST=true "--dart-define=NEXTREADER_PROBE_ID=$nonce"
    if ($LASTEXITCODE) { throw 'Probe build failed.' }
    & "$PSScriptRoot/check-source-package.ps1" android -Probe
    adb -s $Device install --no-streaming -r -t build/app/outputs/flutter-apk/app-debug.apk
    if ($LASTEXITCODE) { throw 'Probe install failed. No uninstall was attempted.' }
    adb -s $Device shell am start -W -n "$package/dev.nextreader.app.MainActivity"
    if ($LASTEXITCODE) { throw 'Probe launch failed.' }
    $deadline = [DateTime]::UtcNow.AddMinutes(2)
    do {
        Start-Sleep -Seconds 2
        $process = adb -s $Device shell pidof $package
        if ($LASTEXITCODE -or $process -notmatch '^\d+$') { throw 'Probe process exited.' }
        $lines = adb -s $Device logcat "--pid=$process" -d -s flutter AndroidRuntime |
            Where-Object { $_ -notmatch 'VM service|Dart DevTools' }
        $result = $lines | Select-String -SimpleMatch "NextReader probe $nonce " | Select-Object -Last 1
        if ($result -and $result.Line.Contains(" $nonce passed (")) {
            $lines | Select-String -SimpleMatch 'NextReader ' | ForEach-Object { $_.Line }
            return
        }
    } until ($result -or [DateTime]::UtcNow -ge $deadline)
    $lines | Select-Object -Last 60
    throw 'Failed or timed out waiting for the current integration run.'
} finally {
    Pop-Location
}
