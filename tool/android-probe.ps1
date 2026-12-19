[CmdletBinding()]
param([Parameter(Mandatory=$true)] [string] $Device)
$ErrorActionPreference = 'Stop'

# The harness has its own application ID. Never replace or uninstall the reader.
$package = 'dev.nextreader.app.probe'
$nonce = [Guid]::NewGuid().ToString('N')
Push-Location (Join-Path $PSScriptRoot '../app')
try {
    & "$PSScriptRoot/install-android.ps1" -Device $Device -ProbeId $nonce
    adb -s $Device shell am start -S -W -n "$package/dev.nextreader.app.MainActivity"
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
