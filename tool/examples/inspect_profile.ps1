[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $ProfileName,
    [string] $Executable = 'nextreader'
)
$ErrorActionPreference = 'Stop'
$tool = Get-Command -CommandType Application -Name $Executable -ErrorAction Stop | Select-Object -First 1
$raw = & $tool.Source --profile $ProfileName --json --quiet database verify
$code = $LASTEXITCODE
$reply = $raw | ConvertFrom-Json
if ($reply.version -ne 1 -or $reply.command -ne 'database verify') {
    throw 'Unexpected NextReader response.'
}
if ($code -or $reply.ok -ne $true) {
    Write-Output $reply.error.code
    exit $code
}
$reply.result.counts | Select-Object books, chapters, downloadedChapters, queuedDownloads
