# Native-elevated isolated periodic recovery qualification.
param([Parameter(Mandatory)][string]$Root,[Parameter(Mandatory)][string]$ReaderSid,
      [Parameter(Mandatory)][string]$Archive,[Parameter(Mandatory)][string]$Digest,
      [Parameter(Mandatory)][string]$Engine,[Parameter(Mandatory)][string]$Bundle,[Parameter(Mandatory)][string]$BundleDigest)
$ErrorActionPreference='Stop'
$repo=Split-Path $PSScriptRoot
foreach($file in 'release-contract.ps1','deployment-store.ps1','managed-runtime.ps1','managed-reader.ps1','managed-handoff.ps1','recovery-supervisor.ps1'){
    . (Join-Path $repo ('scripts/'+$file))
}
Assert-DeploymentAdministrator
$checks=[Collections.Generic.List[object]]::new()
function Check([string]$Name,[bool]$Pass){
    $checks.Add([pscustomobject]@{test=$Name;pass=$Pass})
    if(-not $Pass){throw ('Acceptance failed: '+$Name)}
}
function Tx([string]$Action) {
    $clock=[Diagnostics.Stopwatch]::StartNew()
    do{
        try{return (Invoke-ManagedHandoff -Root $Root -ReaderSid $ReaderSid -Action $Action -ExpectedGeneration 1)}
        catch{
            $e=$_.Exception.GetBaseException()
            if($e -isnot [IO.IOException] -or ($e.HResult -band 65535) -notin 32,33){throw}
            if($clock.Elapsed.TotalSeconds -ge 60){throw}
            Start-Sleep -Milliseconds 500
        }
    }while($true)
}
function Wait-Tick([datetimeoffset]$After,[string]$Outcome,[long]$WorkerId=0,[int]$Seconds=130) {
    $config=Read-RecoveryConfiguration $Root $ReaderSid
    $clock=[Diagnostics.Stopwatch]::StartNew()
    do{
        try{
            $path=Join-Path $Root 'supervisor-status.json'
            Assert-ProtectedObject $path $ReaderSid
            $status=Read-ManagedJson $path
            if($status.installationId -ceq $config.installationId -and $status.bundleSha256 -ceq $config.bundleSha256 -and [DateTimeOffset]$status.timestamp -gt $After -and $status.generation -eq 1 -and $status.outcome -ceq $Outcome -and $status.exitCode -eq 0 -and ($WorkerId -eq 0 -or $status.processId -eq $WorkerId)){return $status}
        }catch{}
        Start-Sleep -Seconds 1
    }while($clock.Elapsed.TotalSeconds -lt $Seconds)
    throw ('Periodic supervisor result not observed: '+$Outcome)
}
function With-StoreLease([scriptblock]$Operation) {
    $clock=[Diagnostics.Stopwatch]::StartNew()
    $lease=$null
    do{
        try{$lease=[IO.File]::Open((Join-Path $Root 'deployment.lock'),'Open','ReadWrite','None')}
        catch{if($clock.Elapsed.TotalSeconds -ge 60){throw};Start-Sleep -Milliseconds 500}
    }while(-not $lease)
    try{& $Operation}finally{$lease.Dispose()}
}
New-DeploymentRoot $Root $ReaderSid
$null=Invoke-DeploymentTransaction -Root $Root -ReaderSid $ReaderSid -Action Install -ExpectedGeneration 0 -Archive $Archive -Digest $Digest
$installed=$false
try{
    $installedAt=[DateTimeOffset]::UtcNow
    Install-ProtectedRecoverySupervisor $Root $ReaderSid 1 $Engine $Bundle $BundleDigest
    $installed=$true
    $task=Assert-RecoveryTask $Root $ReaderSid
    Check 'protected_system_supervisor_boot_and_periodic_config' ($task.Enabled -and $task.Definition.Triggers.Count -eq 2)
    Check 'protected_bundle_exact_bytes' ((Get-FileHash (Join-Path $Root 'supervisor.ps1')).Hash -ceq $BundleDigest)
    $offline=Wait-Tick $installedAt 'inactive'
    Check 'automatic_offline_tick_does_not_activate' (@(Find-QualificationTask $Root).Count -eq 0)
    $first=Tx Start
    Check 'managed_worker_started' $first.fresh
    $workerTask=Assert-QualificationTask $Root $Digest $ReaderSid
    Check 'supervised_worker_has_no_forced_two_minute_expiry' ($workerTask.Settings.ExecutionTimeLimit -eq 'PT0S')
    $healthy=Wait-Tick ([DateTimeOffset]$first.snapshot.startedAt) 'fresh' $first.processId
    $same=Get-ManagedRead $Root $ReaderSid
    Check 'automatic_healthy_tick_preserves_worker' ($same.fresh -and $same.processId -eq $first.processId -and @(Get-ManagedProcesses (Get-ManagedCollectorPath $Root $Digest)).Count -eq 1)
    $exe=Get-ManagedCollectorPath $Root $Digest
    $procs=@(Get-ManagedProcesses $exe)
    if($procs.Count -ne 1 -or $procs[0].ProcessId -ne $first.processId){throw 'Fault injection identity mismatch'}
    $owner=Invoke-CimMethod -InputObject $procs[0] -MethodName GetOwnerSid
    if($owner.ReturnValue -ne 0 -or $owner.Sid -ne 'S-1-5-18'){throw 'Expected SYSTEM worker'}
    $proc=Get-Process -Id $first.processId -ErrorAction Stop
    try{
        if($proc.Path -cne $exe -or [math]::Abs(([DateTimeOffset]$proc.StartTime-[DateTimeOffset]$first.snapshot.startedAt).TotalMilliseconds) -gt 2){throw 'Fault injection process identity mismatch'}
        $proc.Kill()
        if(-not $proc.WaitForExit(5000)){throw 'Injected exit not confirmed'}
    }finally{$proc.Dispose()}
    $faultAt=[DateTimeOffset]::UtcNow
    Check 'real_worker_exit_confirmed' (@(Get-ManagedProcesses $exe).Count -eq 0)
    # No manual demand start or Reconcile call after the injected exit.
    $recoveredTick=Wait-Tick $faultAt 'fresh' 0 165
    $recovered=Get-ManagedRead $Root $ReaderSid
    Check 'periodic_trigger_restores_fresh_worker' ($recovered.fresh -and $recovered.processId -ne $first.processId -and $recoveredTick.processId -eq $recovered.processId)
    Check 'automatic_recovery_keeps_generation_and_single_worker' ((Read-DeploymentState $Root $ReaderSid).generation -eq 1 -and @(Get-ManagedProcesses $exe).Count -eq 1)
    $later=Wait-Tick ([DateTimeOffset]$recoveredTick.timestamp) 'fresh' $recovered.processId
    Check 'subsequent_periodic_tick_is_idempotent' ((Get-ManagedRead $Root $ReaderSid).processId -eq $recovered.processId)
    $null=Tx Stop
    $stopAt=[DateTimeOffset]::UtcNow
    $stopped=Wait-Tick $stopAt 'inactive'
    Check 'periodic_supervisor_respects_explicit_stop' (@(Find-QualificationTask $Root).Count -eq 0 -and (Read-RuntimeRecord $Root $ReaderSid).phase -eq 'stopped')
    $rejected=$false
    try{$null=Invoke-DeploymentTransaction -Root $Root -ReaderSid $ReaderSid -Action Uninstall -ExpectedGeneration 1}
    catch{$rejected=$_.Exception.Message -like '*Remove recovery supervisor*'}
    Check 'offline_change_requires_supervisor_removal' $rejected
    With-StoreLease {Suspend-RecoveryTaskUnderLease $Root $ReaderSid}
    Remove-ProtectedRecoverySupervisor $Root $ReaderSid
    $installed=$false
    Check 'supervisor_removed_without_worker_restart' (@(Find-RecoveryTask $Root).Count -eq 0 -and @(Find-QualificationTask $Root).Count -eq 0 -and -not (Test-Path -LiteralPath (Join-Path $Root 'supervisor.ps1')) -and -not (Test-Path -LiteralPath (Join-Path $Root 'supervisor.json')))
    $state=Invoke-DeploymentTransaction -Root $Root -ReaderSid $ReaderSid -Action Uninstall -ExpectedGeneration 1
    Check 'store_inactive_after_cleanup' ($state.generation -eq 2 -and -not $state.active)
    $history=@(Get-ChildItem (Join-Path $Root 'data/history') -File -Filter '*.jsonl'|ForEach-Object {Get-Content $_.FullName|ForEach-Object {$_|ConvertFrom-Json}})
    Check 'history_preserves_both_worker_identities' ($history.processId -contains $first.processId -and $history.processId -contains $recovered.processId)
    $checks.Add([pscustomobject]@{test='automatic_recovery_elapsed_seconds';pass=$true;seconds=[math]::Round(([DateTimeOffset]$recoveredTick.timestamp-$faultAt).TotalSeconds,1);beforePid=$first.processId;afterPid=$recovered.processId})
}finally{
    # Fail closed. Only verified task identities may be touched.
    if(@(Find-RecoveryTask $Root).Count -eq 1){
        With-StoreLease {Suspend-RecoveryTaskUnderLease $Root $ReaderSid}
        $record=Read-RuntimeRecord $Root $ReaderSid
        if($record -and $record.phase -eq 'transitioning'){$null=Tx Recover;$record=Read-RuntimeRecord $Root $ReaderSid}
        if($record -and $record.phase -eq 'running'){
            if(@(Find-QualificationTask $Root).Count -eq 0){$null=Tx Reconcile}
            $null=Tx Stop
        }
        Remove-ProtectedRecoverySupervisor $Root $ReaderSid
    }
}
$checks.ToArray()|ConvertTo-Json -Depth 4 -Compress
