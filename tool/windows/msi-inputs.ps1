# Read-only checks for locally packaged per-user RCs. The caller must have
# independently retained both SHA-256 values from the completed CAB/table audit.
function Assert-OmniraLocalPath([string] $Path) {
    if ($Path -notmatch '\A[A-Z]:[\\/][^:]+\z' -or $Path -match '(^|[\\/])\.\.?([\\/]|$)') {
        throw 'An absolute local path is required.'
    }
    $full = [IO.Path]::GetFullPath($Path)
    $prefix = [IO.Path]::GetPathRoot($full)
    if ([IO.DriveInfo]::new($prefix).DriveType -ne 'Fixed') { throw 'Expected a local drive.' }
    foreach ($part in $full.Substring($prefix.Length).Split('\')) {
        $prefix = [IO.Path]::Combine($prefix, $part)
        if ([IO.File]::GetAttributes($prefix) -band [IO.FileAttributes]::ReparsePoint) {
            throw 'Refusing a redirected path.'
        }
    }
}

function Open-OmniraPinnedFile([string] $Path, [string] $Sha256) {
    if ($Sha256 -notmatch '\A[0-9a-f]{64}\z') { throw 'Expected a recorded SHA-256.' }
    Assert-OmniraLocalPath $Path
    $stream = [IO.File]::Open($Path, 'Open', 'Read', 'Read')
    try {
        if ((Get-FileHash -InputStream $stream -Algorithm SHA256).Hash -ine $Sha256) {
            throw 'Artifact digest mismatch.'
        }
        $stream.Position = 0
        return $stream
    } catch {
        $stream.Dispose()
        throw
    }
}

function Read-OmniraInventory([object[]] $Rows) {
    if (!$Rows.Count -or $Rows.Count -gt 32767) { throw 'Invalid file count.' }
    $files = @{}
    $total = 0L
    for ($i = 0; $i -lt $Rows.Count; $i++) {
        $item = $Rows[$i]
        if ($item.Id -cne ('F{0:D6}' -f ($i + 1)) -or $item.Sequence -ne ($i + 1) -or
            $item.Sha256 -notmatch '\A[0-9a-f]{64}\z' -or $item.Bytes -notmatch '\A[0-9]{1,10}\z' -or
            $item.Relative -isnot [string] -or $files.ContainsKey($item.Relative)) {
            throw 'Invalid payload identity.'
        }
        foreach ($part in $item.Relative.Split('/')) {
            if (!$part -or $part -match '[\x00-\x1f\\:*?"<>|]|[. ]\z|^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|$)' -or
                $part -match '\.(symbols|pdb|dpapi|db|sqlite3?)(-shm|-wal|-journal)?\z') {
                throw 'Invalid payload path.'
            }
        }
        $total += [long]$item.Bytes
        if ($total -gt [int]::MaxValue) { throw 'Invalid payload size.' }
        $files.Add($item.Relative, $item)
    }
    foreach ($name in 'omnira.exe','omnira_engine.dll','flutter_windows.dll','data/app.so','data/icudtl.dat') {
        if (!$files.ContainsKey($name) -or !$files[$name].Bytes) { throw 'Missing Windows runtime file.' }
    }
    return $files
}

function Read-OmniraMsi([string] $Msi, [string] $Sha256, [string] $PayloadSha256) {
    $ErrorActionPreference = 'Stop'
    if ($Msi -notmatch '\.msi\z') { throw 'Expected a Windows installer.' }
    $installer = $database = $summary = $null
    $held = Open-OmniraPinnedFile $Msi $Sha256
    $Msi = $held.Name
    $success = $false
    function Get-Field($Object, $Name, [int] $Index) {
        $Object.GetType().InvokeMember($Name, 'GetProperty', $null, $Object, @($Index))
    }
    function Read-Rows($Table, $Columns) {
        $quote = [string][char]96
        $fields = $Columns.Split(',')
        $names = $quote + ($fields -join ($quote + ',' + $quote)) + $quote
        $view = $database.OpenView("SELECT $names FROM $quote$Table$quote")
        try {
            [void]$view.Execute()
            while ($null -ne ($row = $view.Fetch())) {
                try {
                    $values = @{}
                    for ($n = 0; $n -lt $fields.Count; $n++) {
                        $values[$fields[$n]] = [string](Get-Field $row 'StringData' ($n + 1))
                    }
                    [pscustomobject]$values
                } finally { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($row) }
            }
        } finally { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($view) }
    }
    try {
        $manifest = Join-Path ([IO.Path]::GetDirectoryName($Msi)) 'payload.json'
        $data = Open-OmniraPinnedFile $manifest $PayloadSha256
        try {
            if ($data.Length -gt 16MB) { throw 'Oversize inventory.' }
            $reader = [IO.StreamReader]::new($data)
            # In Windows PowerShell 5.1 ConvertFrom-Json returns an array as a
            # single pipeline item. Do not wrap that array in another array.
            try { $rows = [object[]]($reader.ReadToEnd() | ConvertFrom-Json) } finally { $reader.Dispose() }
            $files = Read-OmniraInventory $rows
        } finally { $data.Dispose() }

        $installer = New-Object -ComObject WindowsInstaller.Installer
        $database = $installer.OpenDatabase($Msi, 0)
        $tables = @(Read-Rows '_Tables' 'Name' | ForEach-Object Name)
        $expectedTables = @('Property','Upgrade','AppSearch','DrLocator','Signature','LaunchCondition',
            'Directory','Feature','Component','FeatureComponents','File','Shortcut','Media',
            'InstallExecuteSequence','InstallUISequence','AdminExecuteSequence','AdminUISequence')
        if (Compare-Object $expectedTables $tables -CaseSensitive) { throw 'Unexpected installer actions or tables.' }
        $summary = Get-Field $database 'SummaryInformation' 0
        $properties = @{}
        foreach ($row in Read-Rows Property 'Property,Value') { $properties[$row.Property] = $row.Value }
        $name = $properties.ProductName
        if ((Get-Field $summary 'Property' 7) -cne 'x64;1033' -or (Get-Field $summary 'Property' 15) -ne 10 -or
            $properties.Manufacturer -cne 'Omnira' -or $properties.ProductLanguage -ne '1033' -or
            $properties.ContainsKey('ALLUSERS') -or $properties.ContainsKey('MSIINSTALLPERUSER') -or
            $properties.UpgradeCode -cne '{AF43A9F8-CDFE-4E06-BE04-29EB442A9840}' -or
            $name -cnotmatch '\AOmnira 1\.0 RC ([1-9][0-9]{0,4}) \(([0-9a-f]{8})\)\z') {
            throw 'Not an identified per-user Omnira x64 RC.'
        }
        $number = [int]$Matches[1]
        $folder = "$($Matches[2])-rc$number"
        $installDir = @(Read-Rows Directory 'Directory,Directory_Parent,DefaultDir' | Where-Object Directory -CEQ 'InstallDir')
        if ($properties.ProductVersion -cne "1.0.$($number - 1)" -or $number -gt 65536 -or
            $installDir.Count -ne 1 -or $installDir[0].Directory_Parent -cne 'RcRoot' -or
            $installDir[0].DefaultDir -cne ('R{0:D7}|{1}' -f $number, $folder)) { throw 'Unexpected RC layout.' }
        $ids = @($properties.ProductCode, (Get-Field $summary 'Property' 9))
        $ids += @(Read-Rows Component 'ComponentId' | ForEach-Object ComponentId)
        $seen = @{}
        foreach ($guid in $ids) {
            if ($guid -cnotmatch '^\{[A-F0-9]{8}-(?:[A-F0-9]{4}-){3}[A-F0-9]{12}\}$' -or
                $guid -in @($properties.UpgradeCode, [guid]::Empty.ToString('B')) -or $seen.ContainsKey($guid)) {
                throw 'Unsafe installation identity.'
            }
            $seen.Add($guid, $true)
        }
        $entries = @(Read-Rows File 'File,FileSize,Sequence')
        if ($entries.Count -ne $files.Count -or $ids.Count -ne $files.Count + 2) { throw 'Payload count mismatch.' }
        foreach ($entry in $entries) {
            $seq = [int]$entry.Sequence
            if ($seq -lt 1 -or $seq -gt $rows.Count -or $entry.File -cne $rows[$seq - 1].Id -or
                $entry.FileSize -ne $rows[$seq - 1].Bytes) { throw 'Unexpected payload sequence.' }
        }
        $actions = @{}
        foreach ($row in Read-Rows InstallExecuteSequence 'Action,Condition,Sequence') { $actions.Add($row.Action, $row) }
        $conditions = @(Read-Rows LaunchCondition 'Condition' | ForEach-Object Condition)
        $upgrades = @(Read-Rows Upgrade 'VersionMin,VersionMax,Attributes,ActionProperty,UpgradeCode,Language,Remove')
        $newer = @($upgrades | Where-Object ActionProperty -CEQ 'OMNIRARCNEW')
        if ($newer.Count -ne 1 -or $newer[0].UpgradeCode -cne $properties.UpgradeCode -or
            $newer[0].VersionMin -cne $properties.ProductVersion -or $newer[0].VersionMax -or
            $newer[0].Language -ne '1033' -or $newer[0].Attributes -ne '258' -or $newer[0].Remove -or
            'Installed OR NOT OMNIRARCNEW' -cnotin $conditions -or
            'VersionNT64 AND NOT ALLUSERS' -cnotin $conditions -or
            'Installed OR (NOT RCFOLDERFOUND AND NOT RCLINKFOUND)' -cnotin $conditions) {
            throw 'Missing collision, scope or downgrade guards.'
        }
        $result = [pscustomobject]@{
            Msi = $Msi; Handle = $held; Name = $name; Folder = $folder; Files = $files
            Number = $number; Ids = $seen; Product = $properties.ProductCode; Family = $properties.UpgradeCode
            Actions = $actions; Conditions = $conditions; Upgrades = $upgrades
        }
        $success = $true
        return $result
    } finally {
        if (!$success) { $held.Dispose() }
        foreach ($object in $summary, $database, $installer) {
            if ($null -ne $object) { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($object) }
        }
    }
}

function Assert-OmniraUpgrade($Previous, $Candidate) {
    # Cross-package checks supplement the individual MSI and cabinet audits.
    if ($Candidate.Family -cne $Previous.Family -or $Candidate.Number -ne $Previous.Number + 1 -or
        $Previous.Folder -ieq $Candidate.Folder) { throw 'Expected adjacent RCs in the same family.' }
    foreach ($guid in $Candidate.Ids.Keys) {
        if ($Previous.Ids.ContainsKey($guid)) { throw 'Product, package or component identity reused.' }
    }
    $old = @($Candidate.Upgrades | Where-Object ActionProperty -CEQ 'OMNIRARCOLD')
    $matchOld = 'OMNIRARCOLD = "' + $Previous.Product + '" AND NOT DISABLEROLLBACK AND NOT RollbackDisabled'
    if ($old.Count -ne 1 -or $Candidate.Upgrades.Count -ne 2 -or $old[0].UpgradeCode -cne $Previous.Family -or
        $old[0].Language -ne '1033' -or $old[0].VersionMin -cne '1.0.0' -or
        $old[0].VersionMax -cne "1.0.$($Candidate.Number - 1)" -or $old[0].Attributes -ne '256' -or
        $old[0].Remove -cne 'ALL' -or "Installed OR NOT OMNIRARCOLD OR ($matchOld)" -cnotin $Candidate.Conditions) {
        throw 'Upgrade must accept only the pinned predecessor with rollback enabled.'
    }
    $order = 0
    foreach ($key in 'FindRelatedProducts','AppSearch','LaunchConditions','InstallInitialize',
                      'InstallFiles','InstallExecute','RemoveExistingProducts','InstallFinalize') {
        $entry = $Candidate.Actions[$key]
        $condition = if ($key -in 'InstallExecute','RemoveExistingProducts') {
            "NOT Installed AND NOT OMNIRARCNEW AND $matchOld"
        } else { '' }
        if (!$entry -or [int]$entry.Sequence -le $order -or $entry.Condition -cne $condition) {
            throw 'Upgrade removal outside the guarded rollback transaction.'
        }
        $order = [int]$entry.Sequence
    }
}
