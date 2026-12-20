# Inspect only the merged, signed APK. These fields are private coordination
# data shared with the host and never enter a performance report.
function Read-StartupProfile {
    param([string] $PackageLine, [string[]] $Manifest, [string[]] $Certificates)
    if ($PackageLine -cnotmatch "^package: name='dev\.nextreader\.app\.probe\.startup' versionCode='([1-9][0-9]{0,9})'") {
        throw 'Unexpected startup package.'
    }
    $version = [int]$Matches[1]
    if (($Manifest -cmatch 'android\.permission\.INTERNET|android\.intent\.category\.BROWSABLE|dev\.nextreader\.app\.MainActivity') -or
        !($Manifest -cmatch 'android:name[^=]*="dev\.nextreader\.app\.probe\.startup\.StartupActivity"') -or
        !($Manifest -cmatch 'android:permission[^=]*="android\.permission\.DUMP"') -or
        !($Manifest -cmatch 'android:allowBackup[^=]*=\(type 0x12\)0x0\s*$') -or
        !($Manifest -cmatch 'android:fullBackupContent[^=]*=\(type 0x12\)0x0\s*$') -or
        !($Manifest -cmatch 'android:testOnly[^=]*=\(type 0x12\)0xffffffff\s*$')) {
        throw 'Unsafe startup permissions or activity.'
    }
    $markers = @($Manifest -cmatch 'android:value[^=]*="startup-v1-')
    if ($markers.Count -ne 1 -or $markers[0] -cnotmatch 'android:value[^=]*="startup-v1-([a-f0-9]{32})"') {
        throw 'Missing startup scope.'
    }
    $owner = $Matches[1]
    return @{package='dev.nextreader.app.probe.startup';versionCode=$version;scope=1;
             owner=$owner;signer=(Read-ProbeSigner $Certificates)}
}

function Read-ProbeSigner([string[]] $Certificates) {
    $signers = @($Certificates -cmatch '^Signer #\d+ certificate SHA-256 digest:')
    if ($signers.Count -ne 1 -or $signers[0] -notmatch '^Signer #1 certificate SHA-256 digest: ([a-f0-9]{64})\s*$') {
        throw 'Expected one signed test package.'
    }
    return $Matches[1].ToLowerInvariant()
}
