[CmdletBinding()]
param(
    [ValidateSet('preview','playground','windows','android','test','verify','check','generate','native','apk','doctor','serve','web','app','cache','workspace','queue','cli','benchmark')]
    [string] $Task = 'preview',
    [string] $Device,
    [string] $Story,
    [string] $TestPath = 'test',
    [string] $Bind = '127.0.0.1:8787',
    [string] $AllowOrigin,
    [string] $DataDir,
    [switch] $Lan,
    [switch] $Watch,
    [switch] $SkipWebBuild,
    [switch] $CommunityDefaults,
    [switch] $NoCommunityDefaults,
    [string] $DefinesFile,
    [switch] $Release,
    [switch] $SplitPerAbi,
    [ValidateSet('arm64-v8a','armeabi-v7a','x86_64')] [string] $ApkAbi,
    [switch] $Changed,
    [string[]] $Feature,
    [string] $Base,
    [string] $Level,
    [switch] $Full,
    [switch] $Rust,
    [switch] $Flutter,
    [switch] $Native,
    [switch] $DownloadProbe,
    [switch] $FinishInterruptedDownload,
    [switch] $SpeechProbe,
    [switch] $SpeechControlsProbe,
    [switch] $DocumentProbe,
    [switch] $Web,
    [switch] $Integration,
    [switch] $CompareFull,
    [switch] $Reuse,
    [ValidateRange(1,3)] [int] $Jobs,
    [switch] $DryRun,
    [switch] $Json,
    [switch] $ShowProgress,
    [switch] $Status,
    [switch] $Plan,
    [switch] $Check,
    [string] $Manifest,
    [switch] $TrustCode,
    [switch] $Invalidate,
    [switch] $Create,
    [switch] $Verify,
    [switch] $Cleanup,
    [string] $Name,
    [string[]] $Scope,
    [switch] $ReserveDevice,
    [switch] $Server,
    [switch] $Browser,
    [switch] $IsolatedBuild,
    [string[]] $CliArgs,
    [switch] $Yes
)
$ErrorActionPreference = 'Stop'
$instrumentation = $SpeechProbe -or $SpeechControlsProbe -or $DocumentProbe
if (($instrumentation -and $DownloadProbe) -or ($SpeechProbe -and $DocumentProbe) -or
    ($SpeechControlsProbe -and ($SpeechProbe -or $DocumentProbe))) {
    throw 'Choose one Android probe at a time.'
}
if ($FinishInterruptedDownload -and !$DownloadProbe) { throw 'Finishing an interrupted run requires -DownloadProbe.' }
if (($instrumentation -or $DownloadProbe) -and ($Task -ne 'native' -or !$Device -or $Device -eq 'windows' -or $Release)) {
    throw 'This Android probe requires native -Device <id> in debug mode.'
}
if ($ShowProgress -and $Task -notin @('test','verify')) { throw '-ShowProgress requires test or verify.' }
if ($Lan -and $Task -ne 'serve') { throw '-Lan requires the serve task.' }
if ($Watch) {
    if ($Task -notin @('serve','android')) { throw '-Watch requires the serve or android task.' }
    if ($Task -eq 'serve' -and ($Lan -or $Release -or $Name -or $SkipWebBuild -or $CommunityDefaults)) {
        throw '-Watch requires local debug serve without -Lan, -Release, -Name, -SkipWebBuild or -CommunityDefaults.'
    }
    if ($Task -eq 'android' -and !$Device) {
        throw '-Watch requires -Device <id> with the android task.'
    }
}
if ($AllowOrigin -and ($Task -ne 'serve' -or $Lan -or $Name)) {
    throw '-AllowOrigin requires local serve without -Lan or -Name.'
}
$communityTasks = @('preview','windows','android','web','serve','app','apk')
if (($CommunityDefaults -and $NoCommunityDefaults) -or ($DefinesFile -and ($CommunityDefaults -or $NoCommunityDefaults))) {
    throw 'Choose only one of -CommunityDefaults, -NoCommunityDefaults or -DefinesFile.'
}
if ($DefinesFile) {
    if ($Lan -or $Name -or $Task -notin @('preview','windows','web','apk')) {
        throw 'Defines files are available only for preview, windows, web or apk builds.'
    }
    if (!(Test-Path -LiteralPath $DefinesFile -PathType Leaf)) {
        throw 'The specified defines file does not exist.'
    }
    $resolvedDefinesFile = (Resolve-Path -LiteralPath $DefinesFile).Path
} else {
    $resolvedDefinesFile = $null
}
$localCommunityFile = Join-Path $PSScriptRoot '../.local/ireader-community.json'
if ($CommunityDefaults) {
    if ($Lan -or $Name -or $Task -notin $communityTasks) {
        throw 'Community defaults are available only for local reader runs and builds.'
    }
    if (!(Test-Path -LiteralPath $localCommunityFile -PathType Leaf)) {
        throw 'Explicit community defaults require a local configuration file.'
    }
}
$useCommunityDefaults = $false
if ($CommunityDefaults) {
    $useCommunityDefaults = $true
} elseif (!$NoCommunityDefaults -and !$resolvedDefinesFile -and !$Lan -and !$Name -and
    $Task -in $communityTasks -and (Test-Path -LiteralPath $localCommunityFile -PathType Leaf)) {
    $useCommunityDefaults = $true
}
if ($Release -and $Task -notin @('app','serve','apk','windows')) {
    throw '-Release requires app, serve, apk or windows.'
}
if ($SplitPerAbi -and $Task -ne 'apk') {
    throw '-SplitPerAbi requires the apk task.'
}
if ($ApkAbi -and !$SplitPerAbi) {
    throw '-ApkAbi requires -SplitPerAbi.'
}
$previousRegistry = $env:PUB_HOSTED_URL
$previousPath = $env:PATH
$previousClang = $env:LIBCLANG_PATH
$root = Split-Path $PSScriptRoot -Parent
$localFlutter = @(
    (Join-Path $HOME 'flutter/bin'),
    (Join-Path $HOME 'develop/flutter/bin')
) | Where-Object { Test-Path $_ } | Select-Object -First 1
if (!(Get-Command flutter -ErrorAction SilentlyContinue) -and $localFlutter) {
    $env:PATH = $localFlutter + [IO.Path]::PathSeparator + $env:PATH
}
$localNuget = Join-Path $root '.local/nuget'
if (!(Get-Command nuget -ErrorAction SilentlyContinue) -and (Test-Path (Join-Path $localNuget 'nuget.exe'))) {
    $env:PATH = $localNuget + [IO.Path]::PathSeparator + $env:PATH
}

function Invoke-ReaderTool {
    param([string] $Executable, [string[]] $Arguments)
    # Public client defaults only. Keep keys and local paths out of command output.
    if ($Executable -eq 'flutter' -and $Arguments[0] -in @('run','build')) {
        if ($resolvedDefinesFile) {
            $Arguments += "--dart-define-from-file=$resolvedDefinesFile"
        } elseif ($useCommunityDefaults) {
            $Arguments += '--dart-define-from-file=../.local/ireader-community.json'
        }
    }
    $releaseBuild = $Executable -eq 'flutter' -and $Arguments[0] -in @('run','build') -and $Arguments -contains '--release'
    if ($releaseBuild) {
        # Flutter must regenerate the release plugin list without development
        # plugins such as integration_test. Keep the enforced lock unchanged.
        $locked = (Get-FileHash -LiteralPath 'pubspec.lock').Hash
        $Arguments = @($Arguments | Where-Object { $_ -ne '--no-pub' })
    }
    & $Executable @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Executable $Arguments exited with $LASTEXITCODE" }
    if ($releaseBuild -and $locked -cne (Get-FileHash -LiteralPath 'pubspec.lock').Hash) {
        throw 'The release build changed pubspec.lock. Discard its outputs and resolve the dependency mismatch.'
    }
}

$caller = Get-Location
Push-Location (Join-Path $root app)
try {
    $env:PUB_HOSTED_URL = 'https://pub.dev'
    if ($Task -eq 'playground') {
        $supported = @('Task','Story','Device','DryRun','Json','Verbose','Debug','ErrorAction')
        if ($PSBoundParameters.Keys | Where-Object { $_ -notin $supported }) {
            throw 'Use -Story, -Device and optionally -DryRun with playground.'
        }
        $options = @('-B',(Join-Path $PSScriptRoot 'dev.py'),'playground')
        if ($PSBoundParameters.ContainsKey('Story')) { $options += "--story=$Story" }
        if ($PSBoundParameters.ContainsKey('Device')) { $options += "--device=$Device" }
        if ($DryRun) { $options += '--dry-run' }
        if ($Json) { $options += '--json' }
        & python @options
        exit $LASTEXITCODE
    }
    if ($PSBoundParameters.ContainsKey('Story')) { throw 'Use -Story with playground.' }
    if ($Task -in @('cli','benchmark')) {
        Set-Location -LiteralPath $caller.Path
        $supported = @('Task','CliArgs','Json','DryRun','Verbose','Debug','ErrorAction')
        if ($PSBoundParameters.Keys | Where-Object { $_ -notin $supported }) {
            throw 'Pass terminal options as separate strings with -CliArgs.'
        }
        $options = @('-B', (Join-Path $PSScriptRoot 'dev.py'), $Task.ToLowerInvariant())
        if ($CliArgs) { $options += $CliArgs }
        if ($Json) { $options += '--json' }
        if ($DryRun) { $options += '--dry-run' }
        & python @options
        exit $LASTEXITCODE
    }
    if ($CliArgs) { throw 'Use -CliArgs only with cli or benchmark.' }
    $queueFlags = @('Plan','Check','Manifest','TrustCode')
    if ($Task -eq 'queue') {
        $action = @('Plan','Check','Status') | Where-Object { $PSBoundParameters[$_] }
        $supported = $queueFlags + @('Task','Status','Level','Json','DryRun','Verbose','Debug','ErrorAction')
        $unknown = $PSBoundParameters.Keys | Where-Object { $_ -notin $supported }
        if (@($action).Count -ne 1 -or $unknown -or !$Manifest -or ($TrustCode -and !$Check)) {
            if ($Json) {
                @{ schemaVersion = 1; command = 'queue'; status = 'error'; code = 'arguments' } | ConvertTo-Json -Compress
            } else { [Console]::Error.WriteLine('Choose one queue action and supply its manifest. Only -Check accepts -TrustCode.') }
            exit 2
        }
        $options = @('-B',(Join-Path $PSScriptRoot 'dev.py'),'queue',$action.ToLowerInvariant(),"--manifest=$Manifest")
        if ($Level) { $options += "--level=$Level" }
        if ($TrustCode) { $options += '--trust-code' }
        if ($DryRun) { $options += '--dry-run' }
        if ($Json) { $options += '--json' }
        & python @options
        exit $LASTEXITCODE
    }
    if ($queueFlags | Where-Object { $PSBoundParameters.ContainsKey($_) }) {
        throw 'Queue options require the queue task.'
    }
    $workspaceFlags = @('Create','Verify','Cleanup','Name','Scope','ReserveDevice','Server','Browser','IsolatedBuild','Yes')
    if ($Task -eq 'workspace') {
        $action = @('Create','Status','Verify','Cleanup') | Where-Object { $PSBoundParameters[$_] }
        $supported = $workspaceFlags + @('Task','Status','Feature','Json','DryRun','Verbose','Debug','ErrorAction')
        $unknown = $PSBoundParameters.Keys | Where-Object { $_ -notin $supported }
        if (@($action).Count -ne 1 -or $unknown -or @($Feature).Count -gt 1) {
            $message = 'Choose one workspace action and use only its documented options.'
            if ($Json) {
                @{ schemaVersion = 1; status = 'error'; code = 'arguments'; message = $message } | ConvertTo-Json -Compress
            } else { [Console]::Error.WriteLine($message) }
            exit 2
        }
        $options = @('-B', (Join-Path $PSScriptRoot 'dev.py'), 'workspace', $action.ToLowerInvariant())
        if ($Name) { $options += "--name=$Name" }
        foreach ($item in $Scope) { $options += "--scope=$item" }
        foreach ($item in $Feature) { $options += "--feature=$item" }
        if ($ReserveDevice) { $options += '--device' }
        if ($IsolatedBuild) { $options += '--isolated-build' }
        if ($Server) { $options += '--server' }
        if ($Browser) { $options += '--browser' }
        if ($DryRun) { $options += '--dry-run' }
        if ($Yes) { $options += '--yes' }
        if ($Json) { $options += '--json' }
        & python @options
        exit $LASTEXITCODE
    }
    if ($Task -eq 'serve' -and $PSBoundParameters.ContainsKey('Name')) {
        if (!$Name -or $DataDir -or $PSBoundParameters.ContainsKey('Bind') -or $Lan -or $Release) {
            throw 'The reserved workspace supplies its own loopback port and server data.'
        }
        $workspaceFlags = $workspaceFlags | Where-Object { $_ -ne 'Name' }
    }
    if ($workspaceFlags | Where-Object { $PSBoundParameters.ContainsKey($_) }) {
        throw 'Workspace options require the workspace task.'
    }
    if ($Task -eq 'cache') {
        if ($Invalidate -and $Status) { throw 'Choose either -Invalidate or -Status.' }
        $action = if ($Invalidate -and !$DryRun) { 'invalidate' } else { 'status' }
        $options = @('-B', (Join-Path $PSScriptRoot 'dev.py'), 'cache', $action)
        if ($Json) { $options += '--json' }
        & python @options
        exit $LASTEXITCODE
    }
    if ($Invalidate -or $Status) { throw 'Cache options require the cache task.' }
    $selection = $Changed -or $Feature -or $Base -or $Level -or $Full -or $Rust -or
        $Flutter -or $Native -or $Web -or $Integration -or $CompareFull -or $DryRun -or $Json -or $Jobs -or $Reuse -or $ShowProgress
    if ($Task -eq 'verify' -or ($Task -eq 'test' -and $selection)) {
        if ($PSBoundParameters.ContainsKey('TestPath')) {
            throw 'Choose a single legacy -TestPath or verification scopes.'
        }
        $options = @('-B', (Join-Path $PSScriptRoot 'dev.py'), $Task.ToLowerInvariant())
        foreach ($scope in $Feature) { $options += "--feature=$scope" }
        if ($Base) { $options += "--base=$Base" }
        if ($Level) { $options += "--level=$Level" }
        if ($Device) { $options += "--device=$Device" }
        foreach ($key in @('Changed','Full','Rust','Flutter','Native','Web','Integration','Json')) {
            if ($PSBoundParameters[$key]) { $options += '--' + $key.ToLowerInvariant() }
        }
        if ($ShowProgress) { $options += '--progress' }
        if ($CompareFull) { $options += '--compare-full' }
        if ($Reuse) { $options += '--reuse' }
        if ($Jobs) { $options += "--jobs=$Jobs" }
        if ($DryRun) { $options += '--dry-run' }
        & python @options
        exit $LASTEXITCODE
    }
    if ($selection) { throw 'Use verification options with verify or test.' }
    # Portable tasks above perform their own preflight in Python.
    $maintenance = Join-Path $PSScriptRoot 'build_cache.py'
    if ($Task -ne 'doctor' -and (Test-Path -LiteralPath $maintenance) -and (Get-Command python -ErrorAction SilentlyContinue)) {
        try { & python -B $maintenance }
        catch { Write-Verbose 'Build cache maintenance was unavailable.' }
    }
    if ($Task -notin @('doctor','check') -and !($Watch -and $Task -in @('serve','android'))) {
        Invoke-ReaderTool flutter @('pub','get','--enforce-lockfile')
    }
    if ($Task -in @('serve','app') -and !($Task -eq 'serve' -and $Watch)) {
        $action = if ($SkipWebBuild) { 'check' } else { 'ensure' }
        $webArgs = @('-B',(Join-Path $PSScriptRoot 'dev.py'),'cache',$action)
        if ($useCommunityDefaults) { $webArgs += '--community-defaults' }
        Invoke-ReaderTool python $webArgs
    }
    switch ($Task) {
        preview { Invoke-ReaderTool flutter @('run','--no-pub','-d','chrome') }
        serve {
            $served = $null
            if ($Name) {
                $detail = & python -B (Join-Path $PSScriptRoot 'warm.py') $Name
                if ($LASTEXITCODE -ne 0) { throw 'A current workspace, web build and server reservation are required.' }
                $served = $detail | ConvertFrom-Json
                $Bind = "127.0.0.1:$($served.port)"
                $DataDir = Join-Path $root ".local/workspaces/$($Name.ToLowerInvariant())/server"
            }
            $serverArgs = @('run','--locked','--manifest-path',(Join-Path $root 'engine/Cargo.toml'),'-p','omnira_server')
            if ($Release) { $serverArgs += @('--release') }
            $serverArgs += @('--','--headless','--bind',$Bind)
            if ($Lan) { $serverArgs += '--lan' }
            if ($AllowOrigin) { $serverArgs += @('--allow-origin',$AllowOrigin) }
            if ($DataDir) { $serverArgs += @('--data-dir',$DataDir) }
            $webRoot = Join-Path $root 'app/build/web'
            if (Test-Path (Join-Path $webRoot 'index.html')) {
                $serverArgs += @('--web-root',$webRoot,'--web-gzip-dir',(Join-Path $root '.local/build/web-gzip'))
            }
            Push-Location $root
            $previousKey = $env:OMNIRA_SERVED_WORKSPACE
            $previousTarget = $env:CARGO_TARGET_DIR
            try {
                if ($served) {
                    $env:OMNIRA_SERVED_WORKSPACE = $served.key
                    if ($served.isolatedBuild) {
                        $env:CARGO_TARGET_DIR = Join-Path (Split-Path -Parent $DataDir) 'cargo'
                    }
                    & cargo @serverArgs
                    if ($LASTEXITCODE) { throw 'The workspace server exited with a failure.' }
                } elseif ($Watch) {
                    if (!(Get-Command watchexec -ErrorAction SilentlyContinue)) {
                        throw 'watchexec is required for -Watch. Install it with: winget install watchexec.watchexec'
                    }
                    $watchArgs = @('-r','-w',(Join-Path $root 'engine'),'-e','rs,toml','--','cargo') + $serverArgs
                    Invoke-ReaderTool watchexec $watchArgs
                } else {
                    Invoke-ReaderTool cargo $serverArgs
                }
            } finally {
                $env:OMNIRA_SERVED_WORKSPACE = $previousKey
                $env:CARGO_TARGET_DIR = $previousTarget
                Pop-Location
            }
        }
        app {
            $serverArgs = @('run','--locked','--manifest-path',(Join-Path $root 'engine/Cargo.toml'),'-p','omnira_server')
            if ($Release) { $serverArgs += @('--release') }
            $serverArgs += @('--','--window','--bind',$Bind)
            if ($DataDir) { $serverArgs += @('--data-dir',$DataDir) }
            $webRoot = Join-Path $root 'app/build/web'
            if (Test-Path (Join-Path $webRoot 'index.html')) {
                $serverArgs += @('--web-root',$webRoot,'--web-gzip-dir',(Join-Path $root '.local/build/web-gzip'))
            }
            Push-Location $root
            try { Invoke-ReaderTool cargo $serverArgs } finally { Pop-Location }
        }
        web {
            Invoke-ReaderTool flutter @('run','--no-pub','-d','web-server','--web-port=8080',"--dart-define=OMNIRA_SERVER=http://$Bind")
        }
        windows {
            $mode = if ($Release) { '--release' } else { '--debug' }
            Invoke-ReaderTool flutter @('run','--no-pub','-d','windows',$mode)
        }
        android {
            if (!$Device) { throw 'Choose a device with flutter devices, then pass -Device <id>.' }
            if ($Watch) {
                if (!(Get-Command watchexec -ErrorAction SilentlyContinue)) {
                    throw 'watchexec is required for -Watch. Install it with: winget install watchexec.watchexec'
                }
                $shell = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh' } else { 'powershell' }
                $androidArgs = @('-NoProfile','-ExecutionPolicy','Bypass','-File',(Join-Path $root 'tool/dev.ps1'),'android','-Device',$Device)
                if ($CommunityDefaults) { $androidArgs += '-CommunityDefaults' }
                elseif ($NoCommunityDefaults) { $androidArgs += '-NoCommunityDefaults' }
                $watchArgs = @('-r','-w',(Join-Path $root 'engine'),'-e','rs,toml','--shell=none','--',$shell) + $androidArgs
                Push-Location $root
                try { Invoke-ReaderTool watchexec $watchArgs } finally { Pop-Location }
            } else {
                & "$PSScriptRoot/install-android.ps1" -Device $Device -CommunityDefaults:$useCommunityDefaults
                Invoke-ReaderTool adb @('-s',$Device,'shell','am','start','-W','-n','dev.omnira.app.debug/dev.omnira.app.MainActivity')
                Invoke-ReaderTool flutter @('attach','-d',$Device,'--app-id','dev.omnira.app.debug')
            }
        }
        test { Invoke-ReaderTool flutter @('test','--no-pub','--concurrency=1','--reporter','expanded',$TestPath) }
        native {
            if ($DownloadProbe -or $instrumentation) {
                $run = [Guid]::NewGuid().ToString('N')
                $probeScript = if ($instrumentation) { 'android_speech_probe.py' } else { 'android_download_probe.py' }
                $probeArgs = @('-B',"$PSScriptRoot/$probeScript",'--device',$Device,'--run',$run)
                if ($DocumentProbe) { $probeArgs += '--documents' }
                if ($SpeechControlsProbe) { $probeArgs += '--controls' }
                $previous = $null
                if ($FinishInterruptedDownload) {
                    $previous = & python @probeArgs --preflight --interrupted-owner
                    if ($LASTEXITCODE -or $previous -isnot [string] -or $previous -cnotmatch '^[a-f0-9]{32}$') {
                        throw 'Expected a previous authorized download probe with an active synthetic library.'
                    }
                    $probeArgs += @('--finish',$previous)
                } else {
                    & python @probeArgs --preflight
                }
                if ($DownloadProbe -and $LASTEXITCODE -eq 2) { throw 'Android is deferring scheduled work. Retry after normal foreground use.' }
                if ($LASTEXITCODE) { throw 'Android probe preflight failed.' }
                & "$PSScriptRoot/install-android.ps1" -Device $Device -ProbeId $run -DownloadProbe:$DownloadProbe -SpeechProbe:$instrumentation -PreviousDownload $previous
                & python @probeArgs
                if ($DownloadProbe -and $LASTEXITCODE -eq 2) { throw 'Android is deferring scheduled work. Retry after normal foreground use.' }
                if ($SpeechProbe -and $LASTEXITCODE -eq 2) { throw 'Offline synthesis could not be verified.' }
                if ($DocumentProbe -and $LASTEXITCODE -eq 2) { throw 'Document checks require Android API 29 or later.' }
                if ($LASTEXITCODE) { throw 'Android probe failed.' }
                break
            }
            if (!$Device) { $Device='windows' }
            # The Flutter test runner may use a previous reader APK's ID for
            # teardown. Launch a verified standalone test package on Android.
            if ($Device -ne 'windows') {
                & "$PSScriptRoot/android-probe.ps1" -Device $Device
                break
            }
            Invoke-ReaderTool flutter @('test','--no-pub','integration_test/library_test.dart','--reporter','expanded','-d',$Device)
        }
        apk {
            $mode = if ($Release) { '--release' } else { '--debug' }
            $apkArgs = @('build','apk','--no-pub',$mode)
            if ($SplitPerAbi) {
                $targets = switch ($ApkAbi) {
                    'arm64-v8a' { 'android-arm64' }
                    'armeabi-v7a' { 'android-arm' }
                    'x86_64' { 'android-x64' }
                    default { 'android-arm,android-arm64,android-x64' }
                }
                $apkArgs += @('--split-per-abi','--target-platform',$targets)
            } else {
                $apkArgs += @('--target-platform','android-arm64')
            }
            if ($Release) {
                $apkArgs += @('--obfuscate','--split-debug-info=build/app/outputs/symbols/android-release')
            }
            Invoke-ReaderTool flutter $apkArgs
        }
        doctor { Invoke-ReaderTool flutter @('doctor','-v') }
        generate {
            if (!$env:LIBCLANG_PATH -and $env:ANDROID_HOME) {
                $ndk = Join-Path $env:ANDROID_HOME 'ndk'
                if (Test-Path -LiteralPath $ndk) {
                    $clang = Get-ChildItem -LiteralPath $ndk -Directory |
                        Sort-Object Name -Descending |
                        ForEach-Object { Join-Path $_.FullName 'toolchains/llvm/prebuilt/windows-x86_64/bin' } |
                        Where-Object { Test-Path -LiteralPath (Join-Path $_ 'libclang.dll') } |
                        Select-Object -First 1
                    if ($clang) {
                        $env:LIBCLANG_PATH = $clang
                        $env:PATH = $clang + [IO.Path]::PathSeparator + $env:PATH
                    }
                }
            }
            $contracts = Join-Path $root 'tool/contracts.py'
            $inputs = Invoke-ReaderTool python @('-B', $contracts, 'stamp', '--json')
            Invoke-ReaderTool flutter_rust_bridge_codegen @('generate')
            Set-Location (Join-Path $root engine)
            Invoke-ReaderTool cargo @('fmt')
            Set-Location (Join-Path $root app)
            Invoke-ReaderTool python @('-B', (Join-Path $root 'tool/gen_http_models.py'))
            Invoke-ReaderTool dart @('format', 'lib/bridge/http/wire_models.dart')
            $current = Invoke-ReaderTool python @('-B', $contracts, 'stamp', '--json')
            if (!$inputs -or $inputs -cne $current) {
                throw 'Contract inputs changed during generation. Run generate again on stable inputs.'
            }
            Invoke-ReaderTool python @('-B', $contracts, 'stamp', '--write')
            Invoke-ReaderTool python @('-B', $contracts, 'verify', '--require-stamp')
        }
        check {
            Set-Location (Join-Path $root engine)
            Invoke-ReaderTool cargo @('fmt','--all','--','--check')
            Invoke-ReaderTool cargo @('test','--workspace','--locked','--jobs','3')
            Invoke-ReaderTool cargo @('clippy','--workspace','--locked','--jobs','3','--all-targets','--','-D','warnings')
            Set-Location (Join-Path $root app)
            Invoke-ReaderTool flutter @('pub','get','--enforce-lockfile')
            Invoke-ReaderTool dart @('format','--output=none','--set-exit-if-changed','lib','hook','test','integration_test')
            Invoke-ReaderTool flutter @('analyze','--no-pub')
            Invoke-ReaderTool flutter @('test','--no-pub','--concurrency=1','--reporter','expanded')
        }
    }
} finally {
    Pop-Location
    $env:PUB_HOSTED_URL = $previousRegistry
    $env:PATH = $previousPath
    $env:LIBCLANG_PATH = $previousClang
}
