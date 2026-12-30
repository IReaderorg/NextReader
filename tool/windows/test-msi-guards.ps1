# No installer or user folders. A rejected case must fail for the named reason.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/msi-inputs.ps1"
. "$PSScriptRoot/msi-sandbox.ps1"

function Assert-Rejected([scriptblock] $Action, [string] $Expected) {
    try { $null = & $Action }
    catch {
        if ($_.Exception.Message -cne $Expected) { throw }
        return
    }
    throw "Expected rejection: $Expected"
}

function New-UpgradeFixture {
    $before = @{
        Family = 'family'; Number = 1; Folder = '11111111-rc1'; Product = 'first'
        Ids = @{ first = $true; packageA = $true; componentA = $true }
    }
    $matchOld = 'OMNIRARCOLD = "first" AND NOT DISABLEROLLBACK AND NOT RollbackDisabled'
    $guard = "NOT Installed AND NOT OMNIRARCNEW AND $matchOld"
    $after = @{
        Family = 'family'; Number = 2; Folder = '22222222-rc2'; Product = 'second'
        Ids = @{ second = $true; packageB = $true; componentB = $true }
        Upgrades = @(
            @{ ActionProperty = 'OMNIRARCNEW' }
            @{ ActionProperty = 'OMNIRARCOLD'; UpgradeCode = 'family'; Language = '1033'
               VersionMin = '1.0.0'; VersionMax = '1.0.1'; Attributes = '256'; Remove = 'ALL' }
        )
        Conditions = @("Installed OR NOT OMNIRARCOLD OR ($matchOld)")
        Actions = @{}
    }
    $sequence = 0
    foreach ($action in 'FindRelatedProducts','AppSearch','LaunchConditions','InstallInitialize',
                        'InstallFiles','InstallExecute','RemoveExistingProducts','InstallFinalize') {
        $condition = if ($action -in 'InstallExecute','RemoveExistingProducts') { $guard } else { '' }
        $after.Actions[$action] = @{ Sequence = ++$sequence; Condition = $condition }
    }
    return $before, $after
}

$old, $new = New-UpgradeFixture
Assert-OmniraUpgrade $old $new
foreach ($key in 'first', 'packageA', 'componentA') {
    $new.Ids[$key] = $true
    Assert-Rejected { Assert-OmniraUpgrade $old $new } 'Product, package or component identity reused.'
    $new.Ids.Remove($key)
}
foreach ($field in 'Folder', 'Number') {
    $old, $new = New-UpgradeFixture
    $new[$field] = $old[$field]
    Assert-Rejected { Assert-OmniraUpgrade $old $new } 'Expected adjacent RCs in the same family.'
}
$old, $new = New-UpgradeFixture
$new.Conditions = @($new.Conditions[0].Replace('first','another'))
Assert-Rejected { Assert-OmniraUpgrade $old $new } 'Upgrade must accept only the pinned predecessor with rollback enabled.'
foreach ($condition in '', 'NOT Installed', 'NOT Installed AND NOT OMNIRARCNEW AND OMNIRARCOLD = "first"') {
    $old, $new = New-UpgradeFixture
    $new.Actions.RemoveExistingProducts.Condition = $condition
    Assert-Rejected { Assert-OmniraUpgrade $old $new } 'Upgrade removal outside the guarded rollback transaction.'
}
foreach ($outside in 1, 9) {
    $old, $new = New-UpgradeFixture
    $new.Actions.RemoveExistingProducts.Sequence = $outside
    Assert-Rejected { Assert-OmniraUpgrade $old $new } 'Upgrade removal outside the guarded rollback transaction.'
}
Write-Output 'PASS exact predecessor, distinct identities, rollback conditions and transaction order'

$rows = @()
foreach ($leaf in 'omnira.exe','omnira_engine.dll','flutter_windows.dll','data/app.so','data/icudtl.dat') {
    $i = $rows.Count + 1
    $rows += @{ Id = 'F{0:D6}' -f $i; Sequence = $i; Relative = $leaf; Bytes = 8; Sha256 = 'a' * 64 }
}
$wire = ConvertTo-Json -InputObject $rows
$parsed = [object[]]($wire | ConvertFrom-Json)
if ((Read-OmniraInventory $parsed).Count -ne $rows.Count) { throw 'Unexpected file inventory.' }
foreach ($unsafe in '../file','data/../file','C:/file','data//file','data\file','data/nul.txt','data/view.',
                    'data/vault.dpapi','data/app.windows-x64.symbols','library.sqlite3-wal') {
    $rows[-1].Relative = $unsafe
    Assert-Rejected { Read-OmniraInventory $rows } 'Invalid payload path.'
}
$rows[-1].Relative = 'DATA/APP.SO'
Assert-Rejected { Read-OmniraInventory $rows } 'Invalid payload identity.'
$before = @{ 'rc-preservation.bin' = 'a'; 'library.sqlite3' = 'b' }
Assert-OmniraFiles $before $before.Clone()
Assert-Rejected { Assert-OmniraFiles $before @{'rc-preservation.bin'='a'} } 'File inventory changed.'
Assert-Rejected { Assert-OmniraFiles $before @{'rc-preservation.bin'='a'; 'library.sqlite3'='c'} } 'File digest mismatch.'
Write-Output 'PASS unsafe destinations, duplicate files, deletion and same-count data change'

# Check the boundary before any account lookup, native interop or installer call.
if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT -and [Environment]::Is64BitProcess) {
    & {
        function Get-CimInstance { [pscustomobject]@{ HypervisorPresent = $false } }
        Assert-Rejected { Invoke-OmniraSandboxTest $null $null $true } 'Windows Sandbox required.'
    }
    Assert-Rejected { Open-OmniraPinnedFile $PSCommandPath ('0' * 64) } 'Artifact digest mismatch.'
    Write-Output 'PASS refusal outside isolated guest and rejection of stale digest'
}
