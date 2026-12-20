# Verify the merged, signed APK, including the target of an instrumentation.
# Associate permissions and markers with their own element, never a sibling.
function Read-WorkerProfile {
    param([string] $PackageLine, [string[]] $Manifest, [string[]] $Certificates,
          [ValidateSet('download','speech')] [string] $Worker, [string] $ProbeId)
    $download = $Worker -ceq 'download'
    $expected = if ($download) { 'dev.nextreader.app.probe.jobs' } else { 'dev.nextreader.app.probe.voice' }
    if ($ProbeId -cnotmatch '^[a-f0-9]{32}$' -or
        $PackageLine -cnotmatch "^package: name='([^']+)' versionCode='([1-9][0-9]{0,9})'" -or
        $Matches[1] -cne $expected) {
        throw 'Wrong worker package or identity.'
    }
    $version = [int]$Matches[2]
    $yes = '=\(type 0x12\)0xffffffff\s*$'
    $no = '=\(type 0x12\)0x0\s*$'
    $entries = ($Manifest -join "`n") -csplit '(?m)^[ \t]*E: '
    $app = @($entries -cmatch '^application\s')
    $metadata = @($entries -cmatch '^meta-data\s' -cmatch 'android:name[^=]*="nextreader\.(speech|download|startup)"')
    $name = 'android:name[^=]*="nextreader\.' + $Worker + '"'
    $value = 'android:value[^=]*="' + $Worker + '-v1-' + $ProbeId + '"'
    if ($app.Count -ne 1 -or $metadata.Count -ne 1 -or
        $metadata[0] -cnotmatch $name -or $metadata[0] -cnotmatch $value -or
        $app[0] -cnotmatch ('(?m)android:debuggable[^=]*' + $yes) -or
        $app[0] -cnotmatch ('(?m)android:testOnly[^=]*' + $yes) -or
        $app[0] -cnotmatch ('(?m)android:allowBackup[^=]*' + $no) -or
        $app[0] -cnotmatch ('(?m)android:fullBackupContent[^=]*' + $no) -or
        ($Manifest -cmatch 'android\.intent\.category\.(BROWSABLE|LAUNCHER)|dev\.nextreader\.app\.speech\.SpeechService|android:sharedUserId')) {
        throw 'Unsafe worker permissions, backup policy or build identifier.'
    }
    $instruments = @($entries -cmatch '^instrumentation\s')
    $activities = @($entries -cmatch '^activity\s' -cmatch 'android:name[^=]*="dev\.nextreader\.app\.MainActivity"')
    if ($download) {
        if ($instruments.Count -or $activities.Count -ne 1 -or
            $activities[0] -cnotmatch 'android:permission[^=]*="android\.permission\.DUMP"' -or
            $activities[0] -cnotmatch ('(?m)android:exported[^=]*' + $yes) -or
            !($entries -cmatch '^uses-permission\s' -cmatch 'android:name[^=]*="android\.permission\.INTERNET"')) {
            throw 'Wrong download activity or permission.'
        }
    } elseif ($instruments.Count -ne 1 -or
        ($Manifest -cmatch 'android\.permission\.INTERNET|dev\.nextreader\.app\.MainActivity|androidx\.startup\.InitializationProvider') -or
        $instruments[0] -cnotmatch 'android:name[^=]*="dev\.nextreader\.app\.speech\.SpeechProbe"' -or
        $instruments[0] -cnotmatch 'android:targetPackage[^=]*="dev\.nextreader\.app\.probe\.voice"' -or
        $instruments[0] -cnotmatch 'android:targetProcesses[^=]*="dev\.nextreader\.app\.probe\.voice"') {
        throw 'Wrong speech instrumentation or permission.'
    }
    return @{package=$expected;versionCode=$version;scope=1;
             owner=$ProbeId;signer=(Read-ProbeSigner $Certificates)}
}
