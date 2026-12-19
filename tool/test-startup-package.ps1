# Pure identity checks. No SDK or device commands.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/startup-package.ps1"
$owner = 'a' * 32
$valid = @{
    PackageLine="package: name='dev.nextreader.app.probe.startup' versionCode='1' versionName='0.1.0'"
    Manifest=@(
        'A: android:allowBackup(0x01010280)=(type 0x12)0x0',
        'A: android:fullBackupContent(0x010104eb)=(type 0x12)0x0',
        'A: android:testOnly(0x01010272)=(type 0x12)0xffffffff',
        'A: android:name(0x01010003)="dev.nextreader.app.probe.startup.StartupActivity"',
        'A: android:permission(0x01010006)="android.permission.DUMP"',
        ('A: android:value(0x01010024)="startup-v1-' + $owner + '"')
    )
    Certificates=@("Signer #1 certificate SHA-256 digest: " + ('7' * 64))
}
$value = Read-StartupProfile @valid
if ($value.owner -cne $owner -or $value.versionCode -ne 1 -or $value.scope -ne 1) { throw 'Wrong identity.' }
function Assert-StartupRefused {
    param([hashtable] $Candidate)
    try { Read-StartupProfile @Candidate | Out-Null } catch { return }
    throw 'Unsafe startup APK accepted.'
}
foreach ($suffix in @('', '.probe','.probe.startup2')) {
    $case = $valid.Clone()
    $case.PackageLine = $valid.PackageLine.Replace('.probe.startup', $suffix)
    Assert-StartupRefused $case
}
foreach ($bad in @('android.permission.INTERNET','android.intent.category.BROWSABLE','dev.nextreader.app.MainActivity')) {
    $case = $valid.Clone()
    $case.Manifest += $bad
    Assert-StartupRefused $case
}
foreach ($missing in 0..5) {
    $case = $valid.Clone()
    $case.Manifest = @($valid.Manifest | Where-Object { $_ -cne $valid.Manifest[$missing] })
    Assert-StartupRefused $case
}
$case = $valid.Clone()
$case.Certificates += 'Signer #2 certificate SHA-256 digest: ' + ('a' * 64)
Assert-StartupRefused $case
Write-Output 'Startup identity parser passed.'
