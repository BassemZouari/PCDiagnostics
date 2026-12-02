# Elevated isolated qualification only. Do not execute against the production root.
param([Parameter(Mandatory)][string]$Root,[Parameter(Mandatory)][string]$ReaderSid,
      [Parameter(Mandatory)][string]$Archive1,[Parameter(Mandatory)][string]$Digest1,
      [Parameter(Mandatory)][string]$Archive2,[Parameter(Mandatory)][string]$Digest2)
$ErrorActionPreference='Stop'
$repo=Split-Path $PSScriptRoot
foreach($file in 'release-contract.ps1','deployment-store.ps1','managed-runtime.ps1','managed-reader.ps1','managed-handoff.ps1'){
    . (Join-Path $repo ('scripts/'+$file))
}
Assert-DeploymentAdministrator
if($Digest1 -ceq $Digest2){throw 'Distinct compatible packages required'}
if((Get-VerifiedRelease -Archive $Archive1 -ExpectedSha256 $Digest1).manifest.packageVersion -ne '0.3.0-rc.3' -or
   (Get-VerifiedRelease -Archive $Archive2 -ExpectedSha256 $Digest2).manifest.packageVersion -ne '0.3.0-rc.4'){throw 'Expected RC3 and RC4 packages'}
$checks=[Collections.Generic.List[object]]::new()
function Check([string]$Name,[bool]$Pass){
    $checks.Add([pscustomobject]@{test=$Name;pass=$Pass})
    if(-not $Pass){throw ('Acceptance failed: '+$Name)}
}
function Reject([string]$Name,[scriptblock]$Operation,[string]$Reason){
    try{$null=& $Operation}catch{Check $Name ($_.Exception.Message -like ('*'+$Reason+'*'));return}
    Check $Name $false
}
function Tx([string]$Action,[long]$Generation,[switch]$Fail){
    Invoke-ManagedHandoff -Root $Root -ReaderSid $ReaderSid -Action $Action -ExpectedGeneration $Generation -Archive $Archive2 -Digest $Digest2 -SimulateFailureBeforeCommit:$Fail
}
function Match($R,[long]$Generation,[string]$Digest){
    $R.fresh -and $R.generation -eq $Generation -and $R.digest -ceq $Digest -and $R.snapshot.deploymentDigest -ceq $Digest
}
function Assert-NoTask {
    if(@(Find-QualificationTask $Root).Count){throw 'Qualification task retained for reconciliation'}
}
New-DeploymentRoot $Root $ReaderSid
$state=Invoke-DeploymentTransaction -Root $Root -ReaderSid $ReaderSid -Action Install -ExpectedGeneration 0 -Archive $Archive1 -Digest $Digest1
Check 'initial_store_inactive_reader' (-not (Get-ManagedRead $Root $ReaderSid).fresh)
try{
    $first=Tx Start 1
    Check 'rc3_live_reader' (Match $first 1 $Digest1)
    Reject 'offline_mutation_rejected_while_running' {
        Invoke-DeploymentTransaction -Root $Root -ReaderSid $ReaderSid -Action Uninstall -ExpectedGeneration 1
    } 'Managed runtime must be stopped'
    Reject 'stale_handoff_generation' {Tx Switch 0} 'Active deployment generation mismatch'
    Check 'rejected_operations_preserve_worker' ((Get-ManagedRead $Root $ReaderSid).processId -eq $first.processId)
    Reject 'precommit_activation_failure' {Tx Switch 1 -Fail} 'Activation failed; previous worker restored'
    $restored=Get-ManagedRead $Root $ReaderSid
    Check 'failed_activation_restores_rc3' ((Match $restored 1 $Digest1) -and $restored.snapshot.startedAt -ne $first.snapshot.startedAt)
    Check 'failed_activation_preserves_generation' ((Read-DeploymentState $Root $ReaderSid).generation -eq 1)
    $upgraded=Tx Switch 1
    Check 'verified_rc4_upgrade' (Match $upgraded 2 $Digest2)
    Check 'old_worker_removed_after_upgrade' (@(Get-ManagedProcesses (Get-ManagedCollectorPath $Root $Digest1)).Count -eq 0)
    $rolled=Tx Rollback 2
    Check 'verified_rc3_rollback' (Match $rolled 3 $Digest1)
    Check 'candidate_worker_removed_after_rollback' (@(Get-ManagedProcesses (Get-ManagedCollectorPath $Root $Digest2)).Count -eq 0)
    # Simulate interruption after publishing transition record while the old task remains.
    Set-ManagedPhase $Root $ReaderSid 'transitioning' 3 $Digest2 $null
    Check 'transitioning_reader_rejects_live_old_worker' (-not (Get-ManagedRead $Root $ReaderSid).fresh)
    $recovered=Tx Recover 3
    Check 'explicit_interruption_recovery' ((Match $recovered 3 $Digest1) -and $recovered.snapshot.startedAt -ne $rolled.snapshot.startedAt)
    # Interrupted Stop must preserve stopped intent, even with recent running telemetry.
    Set-ManagedPhase $Root $ReaderSid 'transitioning' 3 $Digest1 $null 'stopped'
    $recoveredStop=Tx Recover 3
    Check 'interrupted_stop_does_not_restart' (-not $recoveredStop.fresh -and (Read-RuntimeRecord $Root $ReaderSid).phase -eq 'stopped' -and @(Find-QualificationTask $Root).Count -eq 0)
    $restarted=Tx Start 3
    Check 'restart_from_stopped_runtime' (Match $restarted 3 $Digest1)
    $stopped=Tx Stop 3
    Check 'stopped_reader_rejects_recent_snapshot' (-not $stopped.fresh)
    Assert-NoTask
    Check 'stop_removes_only_qualification_task' $true
    $state=Invoke-DeploymentTransaction -Root $Root -ReaderSid $ReaderSid -Action Uninstall -ExpectedGeneration 3
    Check 'offline_deactivation_after_confirmed_stop' ($state.generation -eq 4 -and $null -eq $state.active)
    Check 'inactive_reader_rejects_recent_snapshot' (-not (Get-ManagedRead $Root $ReaderSid).fresh)
    $history=@(Get-ChildItem (Join-Path $Root 'data/history') -File -Filter '*.jsonl'|ForEach-Object {Get-Content $_.FullName|ForEach-Object {$_|ConvertFrom-Json}})
    $digests=@($history|ForEach-Object deploymentDigest|Sort-Object -Unique)
    Check 'shared_history_contains_both_generations' ($digests.Count -eq 2 -and $Digest1 -cin $digests -and $Digest2 -cin $digests)
    Check 'historical_start_record_preserved' (@($history|Where-Object {$_.processId -eq $first.processId -and $_.deploymentDigest -ceq $Digest1}).Count -ge 1)
    $null=Assert-InstalledPayload $Root $ReaderSid $Digest1
    $null=Assert-InstalledPayload $Root $ReaderSid $Digest2
    Check 'both_immutable_payloads_verified' $true
    foreach($item in Get-ChildItem -LiteralPath (Join-Path $Root 'data') -Force -Recurse){Assert-ProtectedObject $item.FullName $ReaderSid}
    Check 'shared_telemetry_permissions' $true
}finally{
    # No blind task cleanup: require exact known action and verified task ACL.
    $tasks=@(Find-QualificationTask $Root)
    if($tasks.Count -eq 1){
        $matches=@($Digest1,$Digest2|Where-Object {(Get-ManagedCollectorPath $Root $_) -ceq $tasks[0].Actions.Execute})
        if($matches.Count -ne 1){throw 'Unknown task retained for reconciliation'}
        Remove-ManagedWorker $Root $ReaderSid $matches[0]
    }elseif($tasks.Count -gt 1){throw 'Ambiguous task retained for reconciliation'}
}
$checks.ToArray()|ConvertTo-Json -Depth 4 -Compress
