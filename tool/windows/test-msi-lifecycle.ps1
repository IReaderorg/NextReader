# Each MSI must be beside its original payload.json. Use the four independently
# recorded digests from packaging. Inspect is offline and performs no installation.
# Run each Sandbox scenario in a separate fresh, network-disabled x64 Sandbox.
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $PreviousMsi,
    [Parameter(Mandatory)] [string] $PreviousSha256,
    [Parameter(Mandatory)] [string] $PreviousPayloadSha256,
    [Parameter(Mandatory)] [string] $CandidateMsi,
    [Parameter(Mandatory)] [string] $CandidateSha256,
    [Parameter(Mandatory)] [string] $CandidatePayloadSha256,
    [ValidateSet('Inspect','SandboxClean','SandboxUpgrade')] [string] $Scenario = 'Inspect'
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/msi-inputs.ps1"
. "$PSScriptRoot/msi-sandbox.ps1"

$before = $after = $null
try {
    if ($Scenario -ne 'Inspect') { Assert-OmniraSandbox }
    $before = Read-OmniraMsi $PreviousMsi $PreviousSha256 $PreviousPayloadSha256
    $after = Read-OmniraMsi $CandidateMsi $CandidateSha256 $CandidatePayloadSha256
    Assert-OmniraUpgrade $before $after
    Write-Output "PASS offline RC$($before.Number) to RC$($after.Number) package identities and upgrade guards"
    if ($Scenario -ne 'Inspect') {
        Invoke-OmniraSandboxTest $before $after ($Scenario -eq 'SandboxUpgrade')
    }
} finally {
    if ($null -ne $after) { $after.Handle.Dispose() }
    if ($null -ne $before) { $before.Handle.Dispose() }
}
