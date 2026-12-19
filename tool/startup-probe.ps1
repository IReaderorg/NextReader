[CmdletBinding(DefaultParameterSetName='Fresh')]
param(
    [Parameter(Mandatory=$true)] [ValidatePattern('^[0-9A-Za-z][0-9A-Za-z_.:-]{0,127}$')] [string] $Device,
    [Parameter(Mandatory=$true)] [ValidateRange(1,9999)] [int] $Lab,
    [ValidateRange(1,10)] [int] $Repeats = 3,
    [Parameter(ParameterSetName='Reuse', Mandatory=$true)] [switch] $ReuseInstalled,
    [Parameter(ParameterSetName='Upgrade', Mandatory=$true)] [switch] $UpgradeProbe,
    [Parameter(ParameterSetName='Resume', Mandatory=$true)] [switch] $ResumeSetup
)
$ErrorActionPreference = 'Stop'
$action = if ($ReuseInstalled) { 'reuse' } elseif ($UpgradeProbe) { 'upgrade' } elseif ($ResumeSetup) { 'resume' } else { 'fresh' }
python -B "$PSScriptRoot/startup_probe.py" --device $Device --lab $Lab --repeats $Repeats --action $action
exit $LASTEXITCODE
