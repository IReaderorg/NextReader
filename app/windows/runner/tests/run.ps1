# Run after 'flutter build windows --debug --no-pub'. Requires a system voice.
# Playback is muted and no system-wide transport buttons are registered.
$ErrorActionPreference = 'Stop'
$runner = (Resolve-Path "$PSScriptRoot\..").Path
$flutter = "$runner\..\flutter\ephemeral"
$build = "$runner\..\..\build"
$compiled = "$build\windows\x64"
$wrapper = "$compiled\flutter\Debug\flutter_wrapper_app.lib"
if (-not (Test-Path -LiteralPath $wrapper)) {
    throw 'In app, run flutter build windows --debug --no-pub first.'
}

$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (-not $vs) { throw 'Install the Visual Studio Desktop development with C++ workload.' }
Import-Module "$vs\Common7\Tools\Microsoft.VisualStudio.DevShell.dll"
Enter-VsDevShell -VsInstallPath $vs -SkipAutomaticLocation -DevCmdArguments '-arch=x64 -host_arch=x64 -no_logo' | Out-Null

$testBuild = New-Item -ItemType Directory -Force -Path "$build\speech-native-test"
Push-Location -LiteralPath $testBuild.FullName
try {
    $env:Path = "$compiled\runner\Debug;$env:Path"
    $flags = @('/nologo', '/std:c++20', '/utf-8', '/W4', '/WX', '/wd4100', '/EHsc', '/MDd',
               '/DUNICODE', '/D_UNICODE', '/DNOMINMAX', "/I$runner", "/I$flutter",
               "/I$flutter\cpp_client_wrapper\include")
    # Compile from the working tree so a stale app library can't mask changes.
    & cl.exe @flags /c "$runner\speech_engine.cpp" "$runner\speech_plugin.cpp" "$runner\speech_store.cpp" "$runner\vault_store.cpp" "$runner\notification_plugin.cpp"
    if ($LASTEXITCODE) { throw 'Failed to compile Windows speech/vault/notifications.' }

    & cl.exe @flags "$PSScriptRoot\notification_test.cpp" notification_plugin.obj /Fe:notification_test.exe /link $wrapper "$flutter\flutter_windows.dll.lib" user32.lib shell32.lib ole32.lib
    if ($LASTEXITCODE) { throw 'Failed to compile Windows notification actions.' }
    & .\notification_test.exe
    if ($LASTEXITCODE) { throw "Windows notification test failed (exit code $LASTEXITCODE)." }

    foreach ($name in 'speech', 'store', 'engine', 'channel') {
        $case = "${name}_test"
        & cl.exe @flags "$PSScriptRoot\$case.cpp" speech_engine.obj speech_plugin.obj speech_store.obj "/Fe:$case.exe" /link $wrapper "$flutter\flutter_windows.dll.lib" windowsapp.lib user32.lib bcrypt.lib shell32.lib ole32.lib
        if ($LASTEXITCODE) { throw "Failed to compile $case." }
        & ".\$case.exe"
        if ($LASTEXITCODE) { throw "$case failed (exit code $LASTEXITCODE)." }
    }

    & cl.exe @flags "$PSScriptRoot\vault_test.cpp" vault_store.obj /Fe:vault_test.exe /link crypt32.lib shell32.lib ole32.lib
    if ($LASTEXITCODE) { throw 'Failed to compile vault_test.' }
    & .\vault_test.exe
    if ($LASTEXITCODE) { throw "vault_test failed (exit code $LASTEXITCODE)." }
} finally {
    Pop-Location
}
