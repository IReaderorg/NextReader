[CmdletBinding()]
param(
    [ValidateSet('preview','windows','android','test','check','generate','native','apk','doctor','serve','web','app')]
    [string] $Task = 'preview',
    [string] $Device,
    [string] $TestPath = 'test',
    [string] $Bind = '127.0.0.1:8787',
    [string] $DataDir,
    [switch] $SkipWebBuild,
    [switch] $Release
)
$ErrorActionPreference = 'Stop'
$previousRegistry = $env:PUB_HOSTED_URL
$previousPath = $env:PATH
$previousClang = $env:LIBCLANG_PATH
$previousCl = $env:CL
$previousLink = $env:_LINK_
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
    & $Executable @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Executable $Arguments exited with $LASTEXITCODE" }
}

Push-Location (Join-Path $root app)
try {
    $env:PUB_HOSTED_URL = 'https://pub.dev'
    $atl = Join-Path $root '.local/atl'
    if ($Task -in @('native','windows') -and (Test-Path "$atl/include/atlstr.h")) {
        $env:CL = '/I"' + $atl + '/include" ' + $env:CL
        $env:_LINK_ = '/LIBPATH:"' + $atl + '/lib/x64" ' + $env:_LINK_
    }
    if ($Task -notin @('doctor','check')) {
        Invoke-ReaderTool flutter @('pub','get','--enforce-lockfile')
    }
    switch ($Task) {
        preview { Invoke-ReaderTool flutter @('run','--no-pub','-d','chrome') }
        serve {
            if (!$SkipWebBuild) {
                Invoke-ReaderTool flutter @('build','web','--no-pub')
            }
            $serverArgs = @('run','--manifest-path',(Join-Path $root 'engine/Cargo.toml'),'-p','nextreader_server','--','--headless','--bind',$Bind)
            if ($DataDir) { $serverArgs += @('--data-dir',$DataDir) }
            $webRoot = Join-Path $root 'app/build/web'
            if (Test-Path (Join-Path $webRoot 'index.html')) {
                $serverArgs += @('--web-root',$webRoot)
            }
            Push-Location $root
            try { Invoke-ReaderTool cargo $serverArgs } finally { Pop-Location }
        }
        app {
            if (!$SkipWebBuild) {
                Invoke-ReaderTool flutter @('build','web','--no-pub')
            }
            $serverArgs = @('run','--manifest-path',(Join-Path $root 'engine/Cargo.toml'),'-p','nextreader_server')
            if ($Release) { $serverArgs += @('--release') }
            $serverArgs += @('--','--window','--bind',$Bind)
            if ($DataDir) { $serverArgs += @('--data-dir',$DataDir) }
            $webRoot = Join-Path $root 'app/build/web'
            if (Test-Path (Join-Path $webRoot 'index.html')) {
                $serverArgs += @('--web-root',$webRoot)
            }
            Push-Location $root
            try { Invoke-ReaderTool cargo $serverArgs } finally { Pop-Location }
        }
        web {
            Invoke-ReaderTool flutter @('run','--no-pub','-d','web-server','--web-port=8080',"--dart-define=NEXTREADER_SERVER=http://$Bind")
        }
        windows { Invoke-ReaderTool flutter @('run','--no-pub','-d','windows') }
        android {
            if (!$Device) { throw 'Choose a device with flutter devices, then pass -Device <id>.' }
            # Never fall back to uninstalling the reader on an install error.
            $abis = (& adb -s $Device shell getprop ro.product.cpu.abilist)
            if ($LASTEXITCODE -or !$abis) { throw 'Unable to read device architecture.' }
            $target = switch -Regex ($abis) {
                'arm64-v8a' { 'android-arm64'; break }
                'x86_64' { 'android-x64'; break }
                'armeabi-v7a' { 'android-arm'; break }
                default { throw 'Unsupported device architecture.' }
            }
            Invoke-ReaderTool flutter @('build','apk','--debug','--no-pub','--target-platform',$target)
            Invoke-ReaderTool adb @('-s',$Device,'install','--no-streaming','-r','-t','build/app/outputs/flutter-apk/app-debug.apk')
            Invoke-ReaderTool adb @('-s',$Device,'shell','am','start','-W','-n','dev.nextreader.app/.MainActivity')
            Invoke-ReaderTool flutter @('attach','-d',$Device,'--app-id','dev.nextreader.app')
        }
        test { Invoke-ReaderTool flutter @('test','--no-pub','--concurrency=1','--reporter','expanded',$TestPath) }
        native {
            if (!$Device) { $Device='windows' }
            if ($Device -ne 'windows') {
                & "$PSScriptRoot/android-probe.ps1" -Device $Device
                break
            }
            Invoke-ReaderTool flutter @('test','--no-pub','integration_test/library_test.dart','--reporter','expanded','-d',$Device)
        }
        apk { Invoke-ReaderTool flutter @('build','apk','--no-pub','--debug','--target-platform','android-arm64') }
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
            Invoke-ReaderTool flutter_rust_bridge_codegen @('generate')
            Set-Location (Join-Path $root engine)
            Invoke-ReaderTool cargo @('fmt')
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
    $env:CL = $previousCl
    $env:_LINK_ = $previousLink
}
