# Synthetic observations only; never touches a real task or process.
$ErrorActionPreference='Stop'
. (Join-Path (Split-Path $PSScriptRoot) 'scripts/production-migration.ps1')
$script:observations=0
$script:mode='transient'
$script:enabled=$false
$script:fingerprint='known'
$script:instances=0
$task=[pscustomobject]@{}
$task|Add-Member -MemberType ScriptMethod -Name GetInstances -Value {param($flags) ,([object[]]::new($script:instances))}
function Get-LegacyTaskIdentity([string]$ReaderSid){[pscustomobject]@{task=$task;enabled=$script:enabled;fingerprint=$script:fingerprint}}
function Get-CollectorProcesses {
    $script:observations++
    if($script:mode -eq 'unknown' -or ($script:mode -eq 'transient' -and $script:observations -eq 1)){throw 'Collector process path unavailable; absence not established'}
    if($script:mode -eq 'other'){[pscustomobject]@{ExecutablePath='other.exe'}}
    if($script:mode -eq 'query_error'){throw 'CIM query failed'}
}
$checks=[Collections.Generic.List[object]]::new()
function Check([string]$Name,[bool]$Pass){$checks.Add([pscustomobject]@{test=$Name;pass=$Pass});if(-not $Pass){throw ('Failed: '+$Name)}}
function Reject([string]$Name,[string]$Reason){try{Wait-VerifiedLegacyQuiescence 'fixture' 'known' 1}catch{Check $Name ($_.Exception.Message -ceq $Reason);return};Check $Name $false}
Wait-VerifiedLegacyQuiescence 'fixture' 'known' 3
Check 'unknown_path_requires_subsequent_empty_observation' ($script:observations -ge 2)
$script:mode='unknown';Reject 'persistent_unknown_never_accepted' 'Legacy collector quiescence not confirmed'
$script:mode='other';Reject 'other_collector_never_accepted' 'Legacy collector quiescence not confirmed'
$script:mode='query_error';Reject 'unexpected_query_error_not_suppressed' 'CIM query failed'
$script:mode='empty';$script:enabled=$true;Reject 'enabled_task_rejected' 'Legacy task changed during stop'
$script:enabled=$false;$script:fingerprint='changed';Reject 'changed_fingerprint_rejected' 'Legacy task changed during stop'
$script:fingerprint='known';$script:instances=1;Reject 'running_task_instance_not_accepted' 'Legacy collector quiescence not confirmed'
$script:instances=0;Wait-VerifiedLegacyQuiescence 'fixture' 'known' 1
Check 'confirmed_empty_accepted' $true
$checks.ToArray()|ConvertTo-Json -Compress
