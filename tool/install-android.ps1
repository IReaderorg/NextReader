[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)] [string] $Device,
    [ValidatePattern('^[0-9a-f]{32}$')] [string] $ProbeId,
    [switch] $Render,
    [switch] $StartupBuild,
    [switch] $DownloadProbe,
    [string] $PreviousDownload,
    [switch] $SpeechProbe,
    [ValidateSet('debug','profile')] [string] $ProbeMode = 'debug',
    [ValidateRange(1,10)] [int] $Repeats = 3,
    [ValidateRange(24,240)] [int] $Hz = 60,
    [ValidateRange(1000,30000)] [int] $Books = 10000,
    [ValidateRange(120,2000)] [int] $Paragraphs = 420,
    [ValidateRange(500,10000)] [int] $ScrollMs = 3000,
    [ValidateRange(2,30)] [int] $IdleSeconds = 5,
    [ValidateRange(0,3600)] [int] $SessionSeconds = 0,
    [switch] $RenderChrome,
    [switch] $CommunityDefaults
)
$ErrorActionPreference = 'Stop'
if ($CommunityDefaults -and ($ProbeId -or $Render -or $StartupBuild -or $DownloadProbe -or $SpeechProbe)) {
    throw 'Android verification probes do not accept community defaults.'
}
if ($CommunityDefaults -and !(Test-Path -LiteralPath (Join-Path $PSScriptRoot '../.local/ireader-community.json') -PathType Leaf)) {
    throw 'Explicit community defaults require a local configuration file.'
}
if ($RenderChrome -and !$Render) { throw 'Floating controls require the render probe.' }
if ($SpeechProbe -and $DownloadProbe) { throw 'Choose one Android probe at a time.' }
if ($PreviousDownload -and (!$DownloadProbe -or $PreviousDownload -cnotmatch '^[a-f0-9]{32}$')) {
    throw 'Only an identified interrupted download probe can use this recovery path.'
}
if (($SpeechProbe -or $DownloadProbe) -and ($StartupBuild -or $Render -or !$ProbeId -or $ProbeId -cnotmatch '^[0-9a-f]{32}$' -or $ProbeMode -ne 'debug')) {
    throw 'This standalone probe requires a fresh debug test identifier.'
}
if ($Render -and (!$ProbeId -or $ProbeId -cnotmatch '^[0-9a-f]{32}$')) {
    throw 'The render probe needs a fresh test identifier.'
}
if ($StartupBuild -and ($Render -or $ProbeMode -ne 'profile' -or !$ProbeId -or $ProbeId -cnotmatch '^[0-9a-f]{32}$')) {
    throw 'A startup build requires an explicit standalone profile and fresh identifier.'
}
if (!$StartupBuild -and !$Render -and $ProbeMode -ne 'debug') { throw 'Profile mode requires the render probe.' }
$ProbeMode = $ProbeMode.ToLowerInvariant()
$abis = adb -s $Device shell getprop ro.product.cpu.abilist
if ($LASTEXITCODE -or !$abis) { throw 'Unable to read device architecture.' }
$targets = @{ 'x86_64' = 'android-x64'; 'arm64-v8a' = 'android-arm64'; 'armeabi-v7a' = 'android-arm' }
$target = $abis.Trim().Split(',') | ForEach-Object { $targets[$_] } |
    Where-Object { $_ } | Select-Object -First 1
if (!$target) { throw 'Unsupported device architecture.' }
if ($Render -or $StartupBuild) {
    if ($target -ne 'android-arm64' -or $Device -match '^emulator-') {
        throw 'Choose the designated physical ARM64 device.'
    }
    foreach ($key in @('ro.kernel.qemu','ro.boot.qemu')) {
        $flag = adb -s $Device shell getprop $key
        if ($LASTEXITCODE -or $flag -eq '1') { throw 'A physical device is required.' }
    }
    $ticks = 0
    try {
        $clock = adb -s $Device shell getconf CLK_TCK 2>$null
        if (!$LASTEXITCODE -and $clock -match '^[1-9][0-9]{0,4}$') { $ticks = [int]$clock }
    } catch {
        # A missing clock rate leaves CPU utilization unavailable.
        $ticks = 0
    }
}

Push-Location (Join-Path $PSScriptRoot '../app')
try {
    $build = @('build','apk','--no-pub',"--$ProbeMode",'--target-platform',$target)
    if ($CommunityDefaults) {
        $build += '--dart-define-from-file=../.local/ireader-community.json'
    }
    if ($StartupBuild) {
        # The guarded startup launcher owns the install after retaining the
        # exact signed APK. This branch is build-only.
        $build += @('-t','performance_test/startup_probe.dart',"--dart-define=NEXTREADER_PROBE_ID=$ProbeId")
        $prior = $env:NEXTREADER_STARTUP_ID
        try {
            $env:NEXTREADER_STARTUP_ID = $ProbeId
            flutter @build
            if ($LASTEXITCODE) { throw 'Startup build failed.' }
        } finally {
            $env:NEXTREADER_STARTUP_ID = $prior
        }
        return
    } elseif ($Render) {
        $build += @('-t','performance_test/render_probe.dart',"--dart-define=NEXTREADER_PROBE_ID=$ProbeId",
            "--dart-define=RENDER_BOOKS=$Books","--dart-define=RENDER_PARAGRAPHS=$Paragraphs",
            "--dart-define=RENDER_REPEATS=$Repeats","--dart-define=RENDER_SCROLL_MS=$ScrollMs",
            "--dart-define=RENDER_IDLE_SECONDS=$IdleSeconds","--dart-define=RENDER_SESSION_SECONDS=$SessionSeconds",
            "--dart-define=RENDER_HZ=$Hz","--dart-define=RENDER_TICKS=$ticks")
        if ($RenderChrome) { $build += '--dart-define=RENDER_CHROME=true' }
    } elseif ($DownloadProbe) {
        $build += @('-t','integration_test/android_download_probe.dart',"--dart-define=NEXTREADER_PROBE_ID=$ProbeId")
    } elseif ($ProbeId) {
        $build += @('-t','integration_test/android_probe.dart',"--dart-define=NEXTREADER_PROBE_ID=$ProbeId")
    }
    $previousNano = $env:ORG_GRADLE_PROJECT_nextreaderNano
    $useNano = $false
    if (!$ProbeId) {
        $api = adb -s $Device shell getprop ro.build.version.sdk
        $useNano = !$LASTEXITCODE -and $api -match '^\d+$' -and [int]$api -ge 34
    }
    $previousSpeechId = $env:NEXTREADER_SPEECH_ID
    $previousDownloadId = $env:NEXTREADER_DOWNLOAD_ID
    try {
        $env:ORG_GRADLE_PROJECT_nextreaderNano = if ($useNano) { 'true' } else { 'false' }
        $env:NEXTREADER_SPEECH_ID = if ($SpeechProbe) { $ProbeId } else { $null }
        $env:NEXTREADER_DOWNLOAD_ID = if ($DownloadProbe) { $ProbeId } else { $null }
        flutter @build
        if ($LASTEXITCODE) { throw 'Android build failed.' }
    } finally {
        $env:ORG_GRADLE_PROJECT_nextreaderNano = $previousNano
        $env:NEXTREADER_SPEECH_ID = $previousSpeechId
        $env:NEXTREADER_DOWNLOAD_ID = $previousDownloadId
    }
    if ($DownloadProbe -or $SpeechProbe) {
        $purpose = if ($SpeechProbe) { 'speech' } else { 'download' }
        $installArgs = @('-B',"$PSScriptRoot/android_probe_host.py",'--device',$Device,'--run',$ProbeId,'--install',$purpose)
        if ($PreviousDownload) { $installArgs += @('--finish',$PreviousDownload) }
        & python @installArgs
        if ($LASTEXITCODE) { throw 'Android probe install refused. Preserve the test package for review.' }
        return
    }
    $apk = "build/app/outputs/flutter-apk/app-$ProbeMode.apk"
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
