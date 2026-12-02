# Native-elevated disposable qualification. Never targets the legacy production installation.
param([Parameter(Mandatory)][string]$Root,[Parameter(Mandatory)][string]$ReaderSid,
      [Parameter(Mandatory)][string]$Archive1,[Parameter(Mandatory)][string]$Digest1,
      [Parameter(Mandatory)][string]$Archive2,[Parameter(Mandatory)][string]$Digest2)
$ErrorActionPreference='Stop'
$repo=Split-Path $PSScriptRoot
foreach($file in 'release-contract.ps1','deployment-store.ps1','managed-runtime.ps1','managed-reader.ps1','managed-handoff.ps1','retire-payload.ps1'){
    . (Join-Path $repo ('scripts/'+$file))
}
Assert-DeploymentAdministrator
if($Digest1 -ceq $Digest2){throw 'Distinct verified packages required'}
$null=Get-VerifiedRelease -Archive $Archive1 -ExpectedSha256 $Digest1
$null=Get-VerifiedRelease -Archive $Archive2 -ExpectedSha256 $Digest2
$checks=[Collections.Generic.List[object]]::new()
function Check([string]$Name,[bool]$Pass){
    $checks.Add([pscustomobject]@{test=$Name;pass=$Pass})
    if(-not $Pass){throw ('Acceptance failed: '+$Name)}
}
function Reject([string]$Name,[scriptblock]$Operation,[string]$Reason){
    try{$null=& $Operation}catch{Check $Name ($_.Exception.Message -like ('*'+$Reason+'*'));return}
    Check $Name $false
}
function Tx([string]$Action,[long]$Generation){
    Invoke-ManagedHandoff -Root $Root -ReaderSid $ReaderSid -Action $Action -ExpectedGeneration $Generation
}
function Retire([long]$Generation,[switch]$Interrupt){
    Remove-VerifiedInactivePayload -Root $Root -ReaderSid $ReaderSid -ExpectedGeneration $Generation -Archive $Archive2 -Digest $Digest2 -SimulateInterruptionAfterMove:$Interrupt
}
function Get-PreservedHashes {
    $paths=@((Join-Path $Root 'state.json'),(Join-Path $Root 'runtime.json'))+@(Get-ChildItem (Join-Path $Root 'data') -File -Recurse -Force|ForEach-Object FullName)
    @($paths|Sort-Object|ForEach-Object {"$_="+(Get-FileHash -LiteralPath $_).Hash})
}
New-DeploymentRoot $Root $ReaderSid
$null=Invoke-DeploymentTransaction -Root $Root -ReaderSid $ReaderSid -Action Install -ExpectedGeneration 0 -Archive $Archive1 -Digest $Digest1
$state=Invoke-DeploymentTransaction -Root $Root -ReaderSid $ReaderSid -Action Install -ExpectedGeneration 1 -Archive $Archive2 -Digest $Digest2
Check 'two_verified_payloads' ($state.generation -eq 2 -and $state.active -ceq $Digest2 -and $state.previous -ceq $Digest1)
try{
    $offline=Tx Reconcile 2
    Check 'reconcile_does_not_start_offline_payload' (-not $offline.fresh -and @(Find-QualificationTask $Root).Count -eq 0)
    $first=Tx Start 2
    Check 'initial_managed_worker_live' ($first.fresh -and $first.digest -ceq $Digest2)
    $same=Tx Reconcile 2
    Check 'healthy_reconcile_is_noop' ($same.fresh -and $same.processId -eq $first.processId)
    Reject 'retirement_rejects_active_store' {Retire 2} 'fully inactive store'
    $null=Assert-QualificationTask $Root $Digest2 $ReaderSid
    $exe=Get-ManagedCollectorPath $Root $Digest2
    $procs=@(Get-ManagedProcesses $exe)
    if($procs.Count -ne 1 -or $procs[0].ProcessId -ne $first.processId){throw 'Fault injection worker identity mismatch'}
    $owner=Invoke-CimMethod -InputObject $procs[0] -MethodName GetOwnerSid
    if($owner.ReturnValue -ne 0 -or $owner.Sid -ne 'S-1-5-18'){throw 'Fault injection requires verified SYSTEM worker'}
    $process=Get-Process -Id $first.processId -ErrorAction Stop
    try{
        if($process.Path -cne $exe -or [math]::Abs(([DateTimeOffset]$process.StartTime-[DateTimeOffset]$first.snapshot.startedAt).TotalMilliseconds) -gt 2){throw 'Fault injection process identity mismatch'}
        $process.Kill()
        if(-not $process.WaitForExit(5000)){throw 'Injected worker exit not confirmed'}
    }finally{$process.Dispose()}
    Check 'actual_worker_exit_injected' (@(Get-ManagedProcesses $exe).Count -eq 0)
    $clock=[Diagnostics.Stopwatch]::StartNew()
    $restored=$null
    do{
        $restored=Tx Reconcile 2
        if($restored.fresh){break}
        Start-Sleep -Milliseconds 500
    }while($clock.Elapsed.TotalSeconds -lt 45)
    Check 'reconcile_restores_fresh_worker' ($restored.fresh -and $restored.digest -ceq $Digest2 -and $restored.snapshot.startedAt -ne $first.snapshot.startedAt)
    Check 'recovery_preserves_generation' ((Read-DeploymentState $Root $ReaderSid).generation -eq 2)
    Check 'recovery_single_worker' (@(Get-ManagedProcesses $exe).Count -eq 1)
    $null=Tx Stop 2
    $stopped=Tx Reconcile 2
    Check 'reconcile_preserves_stopped_intent' (-not $stopped.fresh -and @(Find-QualificationTask $Root).Count -eq 0)
    $state=Invoke-DeploymentTransaction -Root $Root -ReaderSid $ReaderSid -Action Uninstall -ExpectedGeneration 2
    Check 'deactivated_before_retirement' ($state.generation -eq 3 -and -not $state.active -and -not $state.previous)
    $inactive=Tx Reconcile 3
    Check 'reconcile_preserves_inactive_store' (-not $inactive.fresh -and @(Find-QualificationTask $Root).Count -eq 0)
    $before=Get-PreservedHashes
    Reject 'retirement_generation_conflict' {Retire 2} 'Deployment generation conflict'
    Reject 'retirement_interruption' {Retire 3 -Interrupt} 'Injected interruption'
    $source=Join-Path $Root ('payloads/'+$Digest2)
    $retired=Join-Path $Root ('payloads/.retired-'+$Digest2)
    Check 'retirement_move_isolates_payload' (-not (Test-Path -LiteralPath $source) -and (Test-Path -LiteralPath $retired))
    Reject 'reinstall_blocked_during_retirement' {
        Invoke-DeploymentTransaction -Root $Root -ReaderSid $ReaderSid -Action Install -ExpectedGeneration 3 -Archive $Archive2 -Digest $Digest2
    } 'Incomplete retirement'
    # Tampered remaining file must prevent even the other valid files being removed.
    $probe=Join-Path $retired 'cli/pcdiag.ps1';$original=[IO.File]::ReadAllBytes($probe)
    try{
        [IO.File]::WriteAllBytes($probe,[byte[]]@(1))
        Reject 'retirement_tamper_refused' {Retire 3} 'Retired content integrity mismatch'
        Check 'tamper_rejection_preserves_other_files' (Test-Path -LiteralPath (Join-Path $retired 'collector/PCDiagnostics.Collector.exe'))
    }finally{[IO.File]::WriteAllBytes($probe,$original)}
    $sentinel=Join-Path $retired 'unknown.txt'
    try{
        Write-DeploymentFile $sentinel ([byte[]]@(1,2,3))
        Reject 'unexpected_retired_content_refused' {Retire 3} 'Unexpected retired content'
        Check 'unknown_file_and_known_files_untouched' ((Test-Path -LiteralPath $sentinel) -and (Test-Path -LiteralPath (Join-Path $retired 'collector/PCDiagnostics.Collector.exe')))
    }finally{[IO.File]::Delete($sentinel)}
    # Simulate one completed file deletion before interruption. Only a known inert file.
    [IO.File]::Delete((Join-Path $retired 'cli/pcdiag.ps1'))
    $result=Retire 3
    Check 'resume_partial_physical_removal' ($result.removed -and -not $result.alreadyAbsent -and -not (Test-Path -LiteralPath $source) -and -not (Test-Path -LiteralPath $retired))
    Check 'repeat_retirement_idempotent' ((Retire 3).alreadyAbsent)
    $null=Assert-InstalledPayload $Root $ReaderSid $Digest1
    Check 'unselected_payload_preserved' $true
    Check 'telemetry_and_control_records_byte_identical' (@(Compare-Object $before (Get-PreservedHashes) -CaseSensitive).Count -eq 0)
    $history=@(Get-ChildItem (Join-Path $Root 'data/history') -File -Filter '*.jsonl'|ForEach-Object {Get-Content $_.FullName|ForEach-Object {$_|ConvertFrom-Json}})
    Check 'history_retains_both_worker_instances' (@($history|ForEach-Object processId|Sort-Object -Unique).Count -ge 2)
}finally{
    $tasks=@(Find-QualificationTask $Root)
    if($tasks.Count -eq 1){Remove-ManagedWorker $Root $ReaderSid $Digest2}
    elseif($tasks.Count -gt 1){throw 'Ambiguous task retained for reconciliation'}
}
$checks.ToArray()|ConvertTo-Json -Depth 4 -Compress
