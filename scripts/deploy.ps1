# Offline payload lifecycle qualification only; no task registration or execution.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Initialize','Status','Install','Rollback','Uninstall')][string]$Action,
    [Parameter(Mandatory)][string]$Root,
    [Parameter(Mandatory)][string]$ReaderSid,
    [long]$ExpectedGeneration=-1,
    [string]$Archive,
    [string]$Digest
)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'release-contract.ps1')
. (Join-Path $PSScriptRoot 'deployment-store.ps1')
$Root=Assert-DeploymentRootName $Root
if($Action -eq 'Initialize'){
    New-DeploymentRoot $Root $ReaderSid
}elseif($Action -ne 'Status'){
    if($ExpectedGeneration -lt 0){throw 'ExpectedGeneration required for mutation'}
    $null=Invoke-DeploymentTransaction -Root $Root -ReaderSid $ReaderSid -Action $Action -ExpectedGeneration $ExpectedGeneration -Archive $Archive -Digest $Digest
}
Assert-ProtectedObject $Root $ReaderSid $true
Assert-ProtectedObject (Join-Path $Root 'payloads') $ReaderSid
$state=Read-DeploymentState $Root $ReaderSid
foreach($id in $state.active,$state.previous){if($null -ne $id){$null=Assert-InstalledPayload $Root $ReaderSid $id}}
$state|ConvertTo-Json -Compress
