[CmdletBinding()]
param([Parameter(Mandatory=$true)] [string] $Device)
$ErrorActionPreference = 'Stop'

# The harness has its own application ID. Never replace or uninstall the reader.
$package = 'dev.nextreader.app.probe'
$nonce = [Guid]::NewGuid().ToString('N')
$stage = 'install'
$ownedProcess = $null
Push-Location (Join-Path $PSScriptRoot '../app')
try {
    & "$PSScriptRoot/install-android.ps1" -Device $Device -ProbeId $nonce
    $stage = 'launch'
    adb -s $Device shell am start -S -W -n "$package/dev.nextreader.app.MainActivity" | Out-Null
    if ($LASTEXITCODE) { throw 'Probe launch failed.' }
    $deadline = [DateTime]::UtcNow.AddMinutes(2)
    $completed = 0
    $passed = $null
    do {
        Start-Sleep -Seconds 2
        $stage = 'process'
        $process = adb -s $Device shell pidof $package
        if ($LASTEXITCODE -or $process -isnot [string] -or $process -notmatch '^\d+$') { throw 'Probe process exited.' }
        $stage = 'log'
        $lines = adb -s $Device logcat "--pid=$process" -d -v raw -s flutter |
            Where-Object { $_ -clike "NextReader * $nonce *" }
        if ($LASTEXITCODE) { throw 'Probe results unavailable.' }
        foreach ($line in $lines) {
            if ($line -cmatch "^NextReader progress $nonce ([0-9]{1,4})$") {
                $completed = [int]$Matches[1]
                $ownedProcess = $process
            } elseif ($line -cmatch "^NextReader probe $nonce passed \(([1-9][0-9]{0,3}) cases\)$") {
                $ownedProcess = $process
                $passed = $Matches[1]
                break
            } elseif ($line -cmatch "^NextReader probe $nonce failed \(([0-9]{1,4}) cases\) at ([0-9]{1,4})$") {
                $ownedProcess = $process
                $failed = [int]$Matches[2]
                $stage = if ($failed -gt 0 -and $failed -le [int]$Matches[1]) { "case $failed" } else { 'empty' }
                throw 'Integration test failure.'
            }
        }
    } until ($passed -or [DateTime]::UtcNow -ge $deadline)
    if (!$passed) {
        $stage = "timeout $completed"
        throw 'Current integration run timed out.'
    }
} catch {
    Write-Output "NextReader Android failure $stage"
    throw
} finally {
    Pop-Location
    # Close only this run's synthetic window, including on assertion failure.
    if ($ownedProcess) {
        $current = adb -s $Device shell pidof $package '|| { [ $? = 1 ] && echo stopped; }'
        if ($LASTEXITCODE -or $current -isnot [string] -or $current -cnotin @('stopped', $ownedProcess)) {
            throw 'Cannot confirm test window ownership.'
        }
        if ($current -ceq $ownedProcess) {
            adb -s $Device shell am force-stop $package | Out-Null
            if ($LASTEXITCODE) { throw 'Test window cleanup failed.' }
        }
    }
}
Write-Output "NextReader probe passed ($passed cases)"
