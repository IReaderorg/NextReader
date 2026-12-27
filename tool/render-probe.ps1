[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)] [ValidatePattern('^[0-9A-Za-z][0-9A-Za-z_.:-]{0,127}$')] [string] $Device,
    [Parameter(Mandatory=$true)] [ValidateRange(1,9999)] [int] $Lab,
    [ValidateSet('profile','debug')] [string] $Mode = 'profile',
    [ValidateRange(1,10)] [int] $Repeats = 3,
    [ValidateRange(24,240)] [int] $Hz = 60,
    [ValidateRange(1000,30000)] [int] $Books = 10000,
    [ValidateRange(120,2000)] [int] $Paragraphs = 420,
    [ValidateRange(500,10000)] [int] $ScrollMs = 3000,
    [ValidateRange(2,30)] [int] $IdleSeconds = 5,
    [ValidateRange(0,3600)] [int] $SessionSeconds = 0,
    [string] $Baseline,
    [string[]] $Maximum,
    [string[]] $Regress,
    [switch] $Chrome
)
$ErrorActionPreference = 'Stop'
$package = 'dev.nextreader.app.probe'
$nonce = [Guid]::NewGuid().ToString('N')
$marker = "NextReader render $nonce "
$problem = 'probe_unavailable'
$ownedProcess = $null

function Stop-ReaderRenderProbe {
    param([string] $StartedProcess)
    if (!$StartedProcess -or $StartedProcess -notmatch '^\d+$') { return }
    $current = adb -s $Device shell pidof $package '|| { [ $? = 1 ] && echo stopped; }' 2>$null
    if (!$LASTEXITCODE -and $current -is [string] -and $current -ceq 'stopped') { return }
    if ($LASTEXITCODE -or $current -isnot [string] -or $current -cne $StartedProcess) {
        throw 'Cannot confirm render probe ownership.'
    }
    adb -s $Device shell am force-stop $package *> $null
    if ($LASTEXITCODE) { throw 'Probe cleanup failed.' }
}

try {
    if ((adb -s $Device get-state 2>$null) -cne 'device' -or $LASTEXITCODE) {
        throw 'Reader probe device unavailable.'
    }
    $probe = @{
        Device=$Device; Render=$true; ProbeId=$nonce; ProbeMode=$Mode.ToLowerInvariant()
        Repeats=$Repeats; Hz=$Hz; Books=$Books; Paragraphs=$Paragraphs
        ScrollMs=$ScrollMs; IdleSeconds=$IdleSeconds; SessionSeconds=$SessionSeconds
    }
    if ($Chrome) { $probe.RenderChrome = $true }
    $problem = 'probe_install_failed'
    & "$PSScriptRoot/install-android.ps1" @probe *> $null
    if ($LASTEXITCODE) { throw 'Probe installation failed.' }

    $problem = 'probe_launch_failed'
    adb -s $Device shell am start -S -W -n "$package/dev.nextreader.app.MainActivity" *> $null
    if ($LASTEXITCODE) { throw 'Probe launch failed.' }
    $process = adb -s $Device shell pidof $package 2>$null
    if ($LASTEXITCODE -or $process -isnot [string] -or $process -notmatch '^\d+$') {
        $process = $null
        throw 'Missing probe.'
    }
    $events = [System.Collections.Generic.List[string]]::new()
    $deadline = [DateTime]::UtcNow.AddSeconds(
        120 + ($Repeats * (12 + 2 * $ScrollMs / 1000)) + $IdleSeconds + $SessionSeconds * 1.6
    )
    $problem = 'probe_interrupted'
    $finished = $false
    do {
        Start-Sleep -Seconds 2
        if ((adb -s $Device shell pidof $package 2>$null) -ne $process -or $LASTEXITCODE) {
            throw 'Probe process changed.'
        }
        # The nonce scopes this launch. Never include a device ID, PID,
        # unrelated application, raw exception or console line in the report.
        $lines = adb -s $Device logcat "--pid=$process" -t 128 -s flutter 2>$null
        if ($LASTEXITCODE) { throw 'Log read failed.' }
        foreach ($line in $lines) {
            $offset = $line.IndexOf($marker, [StringComparison]::Ordinal)
            if ($offset -lt 0) { continue }
            $json = $line.Substring($offset + $marker.Length)
            if ($json.Length -gt 4096) { throw 'Oversize event.' }
            $row = $json | ConvertFrom-Json
            if ($row.kind -ceq 'start' -and
                $Chrome.IsPresent -ne ($null -ne $row.workload.PSObject.Properties['chromeVersion'])) {
                throw 'Unexpected rendering workload.'
            }
            if ($row.seq -lt $events.Count) { continue }
            if ($row.seq -ne $events.Count -or $events.Count -ge 540) {
                throw 'Missing or repeated event.'
            }
            $events.Add($marker + $json)
            $ownedProcess = $process
            if ($row.kind -in @('complete','failed')) {
                $finished = $true
                break
            }
        }
    } until ($finished -or [DateTime]::UtcNow -ge $deadline)
    if (!$finished) { throw 'Timed out.' }
    $problem = 'probe_cleanup_failed'
    $ownedProcess = $null
    Stop-ReaderRenderProbe -StartedProcess $process
    $problem = 'invalid_measurement'
    $arguments = @('-B', "$PSScriptRoot/render_report.py", '--lab', $Lab)
    if ($Baseline) { $arguments += @('--baseline', $Baseline) }
    foreach ($item in $Maximum) { $arguments += @('--max', $item) }
    foreach ($item in $Regress) { $arguments += @('--regress', $item) }
    $events | python @arguments
    exit $LASTEXITCODE
} catch {
    Write-Output (@{version=1; error=$problem} | ConvertTo-Json -Compress)
    exit 2
} finally {
    if ($ownedProcess) {
        try {
            Stop-ReaderRenderProbe -StartedProcess $ownedProcess
        } catch {
            # The selected device may have disconnected during a failed run.
        }
    }
}
