[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)]
    [ValidateSet('windows','android')]
    [string] $Platform
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$build = Join-Path $root 'app/build'
if ($Platform -eq 'windows') {
    $supervisor = 'nextreader-js-supervisor.exe'
    $packaged = Join-Path $build "windows/x64/runner/Debug/$supervisor"
    $compiled = Join-Path $root "engine/js_windows_host/target/release/$supervisor"
    if (!(Test-Path -LiteralPath $packaged -PathType Leaf)) { throw 'Missing packaged source supervisor.' }
    if ((Get-FileHash -LiteralPath $packaged).Hash -ne (Get-FileHash -LiteralPath $compiled).Hash) {
        throw 'Packaged source supervisor differs from the built binary.'
    }
} else {
    $apk = Join-Path $build 'app/outputs/flutter-apk/app-debug.apk'
    $sdk = if ($env:ANDROID_HOME) { $env:ANDROID_HOME } else { $env:ANDROID_SDK_ROOT }
    $tools = Get-ChildItem (Join-Path $sdk 'build-tools') -Directory |
        Sort-Object Name -Descending |
        Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'aapt.exe') } |
        Select-Object -First 1
    $aapt = Join-Path $tools.FullName 'aapt.exe'
    $files = & $aapt list $apk
    if ($LASTEXITCODE -or 'lib/arm64-v8a/libnextreader_js_host.so' -notin $files) {
        throw 'Missing Android ARM64 source worker.'
    }
    $manifest = & $aapt dump xmltree $apk AndroidManifest.xml
    $service = $manifest | Select-String -SimpleMatch 'dev.nextreader.app.extensions.IsolatedSourceService' -Context 0,8
    if ($LASTEXITCODE -or !$service -or
        !($service.Context.PostContext -match 'android:enabled.*0xffffffff') -or
        !($service.Context.PostContext -match 'android:isolatedProcess.*0xffffffff') -or
        !($service.Context.PostContext -match 'android:exported.*0x0$')) {
        throw 'The Android extension worker must be enabled, private and isolated.'
    }
}
Write-Output "Verified $Platform source worker packaging."
