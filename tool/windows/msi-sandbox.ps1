# Run only after the outer script has established a fresh, disconnected Sandbox.
# Each authenticated MSI stays read-locked. The manifest is held in memory.
function Assert-OmniraSandbox {
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT -or ![Environment]::Is64BitProcess) {
        throw 'Expected Windows x64.'
    }
    $machine = Get-CimInstance Win32_ComputerSystem -Property Manufacturer, Model, HypervisorPresent -ErrorAction Stop
    if (!$machine.HypervisorPresent -or $machine.Manufacturer -ne 'Microsoft Corporation' -or
        $machine.Model -ne 'Virtual Machine') { throw 'Windows Sandbox required.' }
    $who = [Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        if ($who.Name -notmatch '\\WDAGUtilityAccount\z' -or $who.User.Value -notmatch '-504\z' -or
            [Net.NetworkInformation.NetworkInterface]::GetIsNetworkAvailable()) {
            throw 'An offline disposable Windows Sandbox account is required.'
        }
    } finally { $who.Dispose() }
}

function Get-OmniraFiles([string] $Root) {
    Assert-OmniraLocalPath $Root
    $result = @{}
    $pending = [Collections.Generic.Stack[string]]::new()
    $pending.Push($Root)
    $count = 0
    $total = 0L
    while ($pending.Count) {
        foreach ($item in Get-ChildItem -LiteralPath $pending.Pop() -Force -ErrorAction Stop) {
            if ((++$count) -gt 4096 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                throw 'Unsafe test tree.'
            }
            if ($item.PSIsContainer) {
                $pending.Push($item.FullName)
                continue
            }
            $total += $item.Length
            if ($total -gt [int]::MaxValue) { throw 'Excessive test data.' }
            $key = $item.FullName.Substring($Root.Length + 1).Replace('\','/')
            $result.Add($key, (Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash)
        }
    }
    return $result
}

function Assert-OmniraFiles($Expected, $Actual) {
    if ($Expected.Count -ne $Actual.Count) { throw 'File inventory changed.' }
    foreach ($key in $Expected.Keys) {
        if (!$Actual.ContainsKey($key) -or $Actual[$key] -ine $Expected[$key]) {
            throw 'File digest mismatch.'
        }
    }
}

function Invoke-OmniraSandboxTest($Previous, $Candidate, [bool] $Upgrade) {
    $ErrorActionPreference = 'Stop'
    Assert-OmniraSandbox
    $local = [Environment]::GetFolderPath('LocalApplicationData')
    $roaming = [Environment]::GetFolderPath('ApplicationData')
    $menu = [Environment]::GetFolderPath('Programs')
    foreach ($path in $local, $roaming, $menu) { Assert-OmniraLocalPath $path }
    $programs = Join-Path $local 'Programs\Omnira RC'
    $profiles = @((Join-Path $local 'dev.omnira\Omnira'), (Join-Path $roaming 'dev.omnira\Omnira'))
    if ((Get-Process -Name omnira -ErrorAction SilentlyContinue) -or
        (Get-ChildItem -LiteralPath $menu -Filter 'Omnira*.lnk' -Force)) { throw 'Sandbox already in use.' }
    foreach ($path in @($programs) + $profiles) {
        if (Test-Path -LiteralPath $path) { throw 'A fresh Sandbox is required.' }
    }

    # msi.dll is in-box. Deliberately roll back an actual successful upgrade
    # using the outer Windows Installer transaction, without editing either MSI.
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
[assembly: DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
public static class OmniraSandboxMsi {
    [DllImport("msi.dll")] public static extern int MsiSetInternalUI(int level, IntPtr window);
    [DllImport("msi.dll", CharSet=CharSet.Unicode, ExactSpelling=true)]
    public static extern int MsiQueryProductStateW(string product);
    [DllImport("msi.dll", CharSet=CharSet.Unicode, ExactSpelling=true)]
    private static extern uint MsiInstallProductW(string path, string properties);
    [DllImport("msi.dll", CharSet=CharSet.Unicode, ExactSpelling=true)]
    private static extern uint MsiBeginTransactionW(string name, uint flags, out uint txn, out IntPtr evt);
    [DllImport("msi.dll")] private static extern uint MsiEndTransaction(uint state);
    [DllImport("msi.dll")] private static extern uint MsiCloseHandle(uint handle);
    [DllImport("kernel32.dll")] private static extern bool CloseHandle(IntPtr handle);

    public static void Apply(string path, string properties, uint expected) {
        uint code = MsiInstallProductW(path, "REBOOT=ReallySuppress " + properties);
        if (code != expected) throw new InvalidOperationException("Unexpected MSI status " + code);
    }
    public static void Rollback(string path, string before, string after) {
        uint transaction;
        IntPtr evt;
        uint code = MsiBeginTransactionW("Omnira-" + Guid.NewGuid().ToString("N"), 0, out transaction, out evt);
        if (code != 0) throw new InvalidOperationException("Cannot begin transaction " + code);
        try {
            Apply(path, "", 0);
            if (!File.Exists(after) || File.Exists(before))
                throw new InvalidOperationException("Replacement did not occur inside the transaction.");
        } finally {
            uint rolledBack = MsiEndTransaction(0);
            MsiCloseHandle(transaction);
            if (evt != IntPtr.Zero) CloseHandle(evt);
            if (rolledBack != 0) throw new InvalidOperationException("Rollback failed " + rolledBack);
        }
    }
}
'@

    function Install-Root($Rc) { Join-Path $programs $Rc.Folder }
    function Get-Launcher($Rc) { Join-Path (Install-Root $Rc) 'omnira.exe' }
    function Assert-Installed($Rc, [bool] $Present) {
        $root = Install-Root $Rc
        $link = Join-Path $menu "$($Rc.Name).lnk"
        $state = [OmniraSandboxMsi]::MsiQueryProductStateW($Rc.Product)
        if (!$Present) {
            if ($state -ne -1 -or (Test-Path -LiteralPath $root) -or (Test-Path -LiteralPath $link)) {
                throw 'Unexpected installed product, directory or shortcut.'
            }
            return
        }
        if ($state -ne 5) { throw 'Expected installed product.' }
        $expected = @{}
        foreach ($file in $Rc.Files.Values) { $expected.Add($file.Relative, $file.Sha256) }
        Assert-OmniraFiles $expected (Get-OmniraFiles $root)
        Assert-OmniraLocalPath $link
        $shell = New-Object -ComObject WScript.Shell
        $shortcut = $null
        try {
            $shortcut = $shell.CreateShortcut($link)
            if ($shortcut.TargetPath -ine (Get-Launcher $Rc) -or $shortcut.Arguments -or
                $shortcut.WorkingDirectory.TrimEnd('\') -ine $root) { throw 'Wrong installed shortcut.' }
        } finally {
            if ($shortcut) { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shortcut) }
            [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)
        }
    }
    function Assert-Window($Rc) {
        $process = Start-Process -FilePath (Get-Launcher $Rc) -WorkingDirectory (Install-Root $Rc) -PassThru -WindowStyle Normal
        try {
            $clock = [Diagnostics.Stopwatch]::StartNew()
            do {
                Start-Sleep -Milliseconds 250
                $process.Refresh()
                if ($process.HasExited) { throw 'Reader exited before first frame.' }
                # The runner calls Show from its first Flutter frame callback.
                if ($process.MainWindowHandle -and $process.MainWindowTitle -ceq 'Omnira' -and $process.Responding) {
                    if (!$process.CloseMainWindow() -or !$process.WaitForExit(15000) -or $process.ExitCode -ne 0) {
                        throw 'Reader did not exit cleanly.'
                    }
                    return
                }
            } while ($clock.Elapsed.TotalSeconds -lt 45)
            throw 'No responsive Omnira window.'
        } finally { $process.Dispose() }
    }
    function Assert-Profiles {
        for ($i = 0; $i -lt $profiles.Count; $i++) {
            Assert-OmniraFiles $snapshots[$i] (Get-OmniraFiles $profiles[$i])
        }
    }
    function Read-AfterLaunch {
        # The reader may write its own data. Preserve unrelated bytes and
        # require existing durable files to remain across a version change.
        for ($i = 0; $i -lt $profiles.Count; $i++) {
            $after = Get-OmniraFiles $profiles[$i]
            if ($after['rc-preservation.bin'] -cne $snapshots[$i]['rc-preservation.bin']) {
                throw 'Data lost on launch.'
            }
            foreach ($persistent in 'library.sqlite3', 'vault.dpapi', 'shared_preferences.json') {
                if ($snapshots[$i].ContainsKey($persistent) -and !$after.ContainsKey($persistent)) {
                    throw 'Existing application storage disappeared on launch.'
                }
            }
            $after
        }
    }

    $ui = [OmniraSandboxMsi]::MsiSetInternalUI(2, [IntPtr]::Zero)
    try {
        Assert-Installed $Previous $false
        Assert-Installed $Candidate $false
        # Seed only new data in this fresh guest, before the first install.
        foreach ($path in $profiles) {
            $null = [IO.Directory]::CreateDirectory($path)
            Assert-OmniraLocalPath $path
            $probe = [IO.File]::Open((Join-Path $path 'rc-preservation.bin'), 'CreateNew', 'Write', 'None')
            try { $probe.Write([guid]::NewGuid().ToByteArray(), 0, 16) } finally { $probe.Dispose() }
        }
        $snapshots = @($profiles | ForEach-Object { Get-OmniraFiles $_ })
        $first = if ($Upgrade) { $Previous } else { $Candidate }
        [OmniraSandboxMsi]::Apply($first.Msi, '', 0)
        Assert-Installed $first $true
        Assert-Profiles
        Assert-Window $first
        $snapshots = @(Read-AfterLaunch)
        Write-Output 'PASS clean install, installed bytes, shortcut and first frame'
        if ($Upgrade) {
            [OmniraSandboxMsi]::Rollback($Candidate.Msi, (Get-Launcher $Previous), (Get-Launcher $Candidate))
            Assert-Installed $Previous $true
            Assert-Installed $Candidate $false
            Assert-Profiles
            Write-Output 'PASS replacement rolled back to original files, registration, shortcut and data'
            [OmniraSandboxMsi]::Apply($Candidate.Msi, '', 0)
            Assert-Installed $Candidate $true
            Assert-Installed $Previous $false
            Assert-Profiles
            # A distinct, older ProductCode must fail its launch condition.
            [OmniraSandboxMsi]::Apply($Previous.Msi, '', 1603)
            Assert-Installed $Candidate $true
            Assert-Installed $Previous $false
            Assert-Profiles
            Assert-Window $Candidate
            $snapshots = @(Read-AfterLaunch)
            Write-Output 'PASS upgrade and downgrade refusal with data unchanged'
        }
        # Move a known, verified runtime file aside. No application data is deleted.
        $icu = Join-Path (Install-Root $Candidate) 'data\icudtl.dat'
        $backup = Join-Path $local ('rc-icu-' + [guid]::NewGuid().ToString('N') + '.bin')
        [IO.File]::Move($icu, $backup)
        if ([IO.File]::Exists($icu)) { throw 'Repair precondition failed.' }
        [OmniraSandboxMsi]::Apply($Candidate.Msi, 'REINSTALL=ALL REINSTALLMODE=p', 0)
        Assert-Installed $Candidate $true
        Assert-Profiles
        Assert-Window $Candidate
        Write-Output 'PASS missing-file repair and relaunch'
        $snapshots = @(Read-AfterLaunch)
        [OmniraSandboxMsi]::Apply($Candidate.Msi, 'REMOVE=ALL', 0)
        Assert-Installed $Candidate $false
        Assert-Installed $Previous $false
        Assert-Profiles
        Write-Output 'PASS removal with both reader data directories preserved'
    } finally {
        [void][OmniraSandboxMsi]::MsiSetInternalUI($ui, [IntPtr]::Zero)
    }
}
