# Pure synthetic merged manifests. Never invokes adb, aapt or the signer.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/startup-package.ps1"
. "$PSScriptRoot/worker-package.ps1"
function Assert-WorkerRefused([hashtable]$Candidate) {
    try { Read-WorkerProfile @Candidate | Out-Null } catch { return }
    throw 'Unsafe worker APK accepted.'
}

$nonce = 'a' * 32
$cert = 'Signer #1 certificate SHA-256 digest: ' + ('b' * 64)
foreach ($kind in 'download','speech') {
    $package = if ($kind -eq 'download') { 'dev.nextreader.app.probe.jobs' } else { 'dev.nextreader.app.probe.voice' }
    $manifest = @(
        '  E: application (line=10)'
        '    A: android:debuggable(0x0101000f)=(type 0x12)0xffffffff'
        '    A: android:testOnly(0x01010272)=(type 0x12)0xffffffff'
        '    A: android:allowBackup(0x01010280)=(type 0x12)0x0'
        '    A: android:fullBackupContent(0x010104eb)=(type 0x12)0x0'
        '    E: meta-data (line=11)'
        ('      A: android:name(0x01010003)="nextreader.' + $kind + '"')
        ('      A: android:value(0x01010024)="' + $kind + '-v1-' + $nonce + '" (Raw: "unused")')
    )
    if ($kind -eq 'download') {
        $manifest += @(
            '    E: activity (line=12)'
            '      A: android:name(0x01010003)="dev.nextreader.app.MainActivity"'
            '      A: android:exported(0x01010010)=(type 0x12)0xffffffff'
            '      A: android:permission(0x01010006)="android.permission.DUMP"'
            '  E: uses-permission (line=4)'
            '    A: android:name(0x01010003)="android.permission.INTERNET"'
        )
    } else {
        $manifest += @(
            '  E: instrumentation (line=12)'
            '    A: android:name(0x01010003)="dev.nextreader.app.speech.SpeechProbe"'
            '    A: android:targetPackage(0x01010021)="dev.nextreader.app.probe.voice"'
            '    A: android:targetProcesses(0x01010501)="dev.nextreader.app.probe.voice"'
        )
    }
    $valid = @{
        PackageLine="package: name='$package' versionCode='1' versionName='test'"
        Worker=$kind
        ProbeId=$nonce
        Manifest=$manifest
        Certificates=@($cert)
    }
    $checked = Read-WorkerProfile @valid
    if ($checked.owner -cne $nonce -or $checked.package -cne $package -or $checked.signer -cne ('b' * 64)) {
        throw 'Signed probe mismatch.'
    }
    foreach ($change in @(
        @{ProbeId='c' * 32}
        @{PackageLine="package: name='dev.nextreader.app.probe' versionCode='1'"}
        @{Certificates=@($cert,$cert)}
        @{Manifest=$manifest + '    E: instrumentation (line=20)'}
        @{Manifest=$manifest + '    A: android:name="android.intent.category.BROWSABLE"'}
        @{Manifest=$manifest + '    A: android:name="android.intent.category.LAUNCHER"'}
        @{Manifest=$manifest + '    A: android:name="dev.nextreader.app.speech.SpeechService"'}
        @{Manifest=($manifest -creplace 'android:allowBackup','android:removed')}
        @{Manifest=($manifest -creplace 'android:testOnly','android:removed')}
        @{Manifest=($manifest -creplace 'android:debuggable','android:removed')}
        @{Manifest=($manifest -creplace 'android:fullBackupContent','android:removed')}
        @{Manifest=($manifest -creplace 'nextreader\.(speech|download)"','nextreader.startup"')}
        @{Manifest=($manifest -creplace '-v1-','-v2-')}
        @{Manifest=($manifest -creplace 'android\.permission\.DUMP|targetPackage','unexpected')}
        @{Manifest=($manifest -creplace 'android\.permission\.INTERNET|targetProcesses','unexpected')}
    )) {
        $bad = $valid.Clone()
        foreach ($key in $change.Keys) { $bad[$key] = $change[$key] }
        Assert-WorkerRefused $bad
    }
    if ($kind -eq 'speech') {
        foreach ($value in @('android.permission.INTERNET','dev.nextreader.app.MainActivity')) {
            $bad = $valid.Clone()
            $bad.Manifest = $manifest + ('    A: android:name="' + $value + '"')
            Assert-WorkerRefused $bad
        }
    }
}
Write-Output 'Signed worker probe manifest tests passed.'
