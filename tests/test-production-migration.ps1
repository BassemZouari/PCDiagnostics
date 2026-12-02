# Native local migration rehearsal. Restores the existing legacy collector before exit.
param([Parameter(Mandatory)][string]$ReaderSid,[Parameter(Mandatory)][string]$Archive,[Parameter(Mandatory)][string]$Digest,
      [Parameter(Mandatory)][string]$Engine,[Parameter(Mandatory)][string]$Bundle,[Parameter(Mandatory)][string]$BundleDigest,
      [Parameter(Mandatory)][string]$LegacyManifest,[Parameter(Mandatory)][string]$LegacyManifestSha256)
$ErrorActionPreference='Stop'
$repo=Split-Path $PSScriptRoot
foreach($file in 'release-contract.ps1','deployment-store.ps1','managed-runtime.ps1','managed-reader.ps1','managed-handoff.ps1','recovery-supervisor.ps1','production-migration.ps1'){. (Join-Path $repo ('scripts/'+$file))}
Assert-DeploymentAdministrator
$root=Get-ProductionRoot
$checks=[Collections.Generic.List[object]]::new()
function Check([string]$Name,[bool]$Pass){
    $checks.Add([pscustomobject]@{test=$Name;pass=$Pass})
    if(-not $Pass){throw ('Acceptance failed: '+$Name)}
}
function Retry-Lease([scriptblock]$Operation){
    $clock=[Diagnostics.Stopwatch]::StartNew()
    do{
        try{return (& $Operation)}
        catch{
            $e=$_.Exception.GetBaseException()
            if($e -isnot [IO.IOException] -or ($e.HResult -band 65535) -notin 32,33 -or $clock.Elapsed.TotalSeconds -ge 60){throw}
            Start-Sleep -Milliseconds 500
        }
    }while($true)
}
function Wait-Tick([datetimeoffset]$After,[string]$Outcome,[long]$WorkerId=0){
    $config=Read-RecoveryConfiguration $root $ReaderSid
    $clock=[Diagnostics.Stopwatch]::StartNew()
    do{
        try{
            $path=Join-Path $root 'supervisor-status.json'
            Assert-ProtectedObject $path $ReaderSid
            $s=Read-ManagedJson $path
            if($s.installationId -ceq $config.installationId -and $s.bundleSha256 -ceq $config.bundleSha256 -and [DateTimeOffset]$s.timestamp -gt $After -and $s.generation -eq 1 -and $s.outcome -ceq $Outcome -and $s.exitCode -eq 0 -and ($WorkerId -eq 0 -or $s.processId -eq $WorkerId)){return $s}
        }catch{}
        Start-Sleep -Seconds 1
    }while($clock.Elapsed.TotalSeconds -lt 135)
    throw ('Supervisor result not observed: '+$Outcome)
}
function Get-LegacyHistoryHashes {
    $dir=Join-Path $legacy.root 'data/history'
    $files=@(Get-ChildItem -LiteralPath $dir -File -Force)
    if($files.Count -gt 8){throw 'Unexpected legacy history count'}
    foreach($file in $files){
        if($file.Name -cnotmatch '^\d{8}\.jsonl$' -or $file.Length -gt 24MB){throw 'Unexpected legacy history file'}
        Assert-ProtectedObject $file.FullName $ReaderSid
        [pscustomobject]@{name=$file.Name;length=$file.Length;sha256=(Get-FileHash -LiteralPath $file.FullName).Hash}
    }
}
$verified=Get-VerifiedRelease -Archive $Archive -ExpectedSha256 $Digest
Check 'trusted_rc6_package' ($verified.manifest.packageVersion -ceq '0.3.0-rc.6')
$payload=Assert-LegacyPayload $ReaderSid $LegacyManifest $LegacyManifestSha256
$legacy=Get-LegacyTaskIdentity $ReaderSid
$oldSample=Get-LegacyFreshSample $ReaderSid ([DateTimeOffset]::UtcNow.AddSeconds(-25))
Check 'legacy_verified_and_live' ($payload.files -eq 12 -and $legacy.enabled -and $legacy.state -eq 4 -and $oldSample.processId -gt 0)
if(@(Get-ScheduledTask -TaskPath '\' -ErrorAction Stop|Where-Object {$_.TaskName -like 'PCDiagnostics*' -and $_.TaskName -ne 'PCDiagnostics-Collector'}).Count){throw 'Unexpected diagnostic task'}
if(Test-Path -LiteralPath $root){
    Assert-ProtectedObject $root $ReaderSid $true
    $state=Read-DeploymentState $root $ReaderSid
    $record=Read-RuntimeRecord $root $ReaderSid
    if($state.generation -ne 1 -or $state.active -cne $Digest -or $state.previous -or -not $record -or $record.phase -cne 'stopped' -or $record.generation -ne 1 -or $record.digest -cne $Digest){throw 'Existing stable store is not the expected stopped stage'}
    Assert-StoreWorkerAbsent $root
    foreach($n in 'supervisor.ps1','supervisor.json'){if(Test-Path -LiteralPath (Join-Path $root $n)){throw 'Existing supervisor files; reconcile first'}}
    $null=Assert-InstalledPayload $root $ReaderSid $Digest
}else{
    New-DeploymentRoot $root $ReaderSid
    $state=Invoke-DeploymentTransaction -Root $root -ReaderSid $ReaderSid -Action Install -ExpectedGeneration 0 -Archive $Archive -Digest $Digest
    Write-DeploymentFile (Join-Path $root 'legacy-task-before.xml') ([Text.UTF8Encoding]::new($false).GetBytes($legacy.xml))
    Write-DeploymentFile (Join-Path $root 'legacy-task-before.sddl') ([Text.UTF8Encoding]::new($false).GetBytes($legacy.sddl))
    $backup=[ordered]@{schemaVersion=1;legacyTaskFingerprint=$legacy.fingerprint;legacyManifestSha256=$LegacyManifestSha256;managedDigest=$Digest;generation=1}
    Write-DeploymentFile (Join-Path $root 'legacy-rollback.json') ([Text.UTF8Encoding]::new($false).GetBytes(($backup|ConvertTo-Json -Compress)))
}
Check 'stable_payload_staged' ($state.generation -eq 1 -and $state.active -ceq $Digest)
foreach($n in 'legacy-task-before.xml','legacy-task-before.sddl','legacy-rollback.json'){Assert-ProtectedObject (Join-Path $root $n) $ReaderSid}
$persisted=Read-ManagedJson (Join-Path $root 'legacy-rollback.json')
Check 'protected_rollback_record_created' ($persisted.schemaVersion -eq 1 -and $persisted.legacyTaskFingerprint -ceq $legacy.fingerprint -and $persisted.legacyManifestSha256 -ceq $LegacyManifestSha256 -and $persisted.managedDigest -ceq $Digest -and $persisted.generation -eq 1)
$legacyMutationAttempted=$false;$managedSample=$null;$restored=$null;$oldHistory=@()
try{
    $installedAt=[DateTimeOffset]::UtcNow
    Install-ProtectedRecoverySupervisor $root $ReaderSid 1 $Engine $Bundle $BundleDigest
    $null=Wait-Tick $installedAt 'inactive'
    Check 'stable_supervisor_offline_tick' (@(Find-QualificationTask $root).Count -eq 0)
    $beforeRuntime=Read-RuntimeRecord $root $ReaderSid
    $blocked=$false
    try{$null=Retry-Lease {Invoke-ManagedHandoff -Root $root -ReaderSid $ReaderSid -Action Start -ExpectedGeneration 1}}
    catch{$blocked=$_.Exception.Message -like '*Legacy collector task must be disabled*'}
    Check 'actual_enabled_legacy_blocks_start_without_transition' ($blocked -and ((Read-RuntimeRecord $root $ReaderSid|ConvertTo-Json -Compress) -ceq ($beforeRuntime|ConvertTo-Json -Compress)) -and @(Find-QualificationTask $root).Count -eq 0)
    $legacyMutationAttempted=$true
    Disable-VerifiedLegacyCollector $ReaderSid $persisted.legacyTaskFingerprint
    Check 'legacy_quiescent_before_managed_start' (@(Get-CollectorProcesses).Count -eq 0 -and -not (Get-LegacyTaskIdentity $ReaderSid).enabled)
    $oldHistory=@(Get-LegacyHistoryHashes)
    $managedSample=Retry-Lease {Invoke-ManagedHandoff -Root $root -ReaderSid $ReaderSid -Action Start -ExpectedGeneration 1}
    Check 'stable_managed_worker_fresh' ($managedSample.fresh -and $managedSample.digest -ceq $Digest -and $managedSample.snapshot.collectorVersion -ceq '0.2.0-dev.5')
    Check 'single_collector_during_cutover' (@(Get-CollectorProcesses).Count -eq 1 -and @(Get-ManagedProcesses (Get-ManagedCollectorPath $root $Digest)).Count -eq 1)
    $tick=Wait-Tick ([DateTimeOffset]$managedSample.snapshot.startedAt) 'fresh' $managedSample.processId
    Check 'stable_supervisor_observes_managed_worker' ($tick.processId -eq $managedSample.processId)
    # Allow an independent ordinary-user reader to complete. No user-writable signals.
    Start-Sleep -Seconds 35
    $same=Get-ManagedRead $root $ReaderSid
    Check 'stable_worker_remains_fresh' ($same.fresh -and $same.processId -eq $managedSample.processId)
}finally{
    # No legacy re-enable until managed task and running intent are stopped and
    # the periodic supervisor is disabled/quiescent. Never touch unknown tasks.
    try{Retry-Lease {Stop-ManagedProductionForRollback $ReaderSid 1 $Digest}}catch{throw ('Managed quiescence not established; legacy restore withheld: '+$_.Exception.Message)}
    try{
        if(@(Find-RecoveryTask $root).Count -eq 1){Retry-Lease {Remove-ProtectedRecoverySupervisor $root $ReaderSid}}
    }finally{
        if($legacyMutationAttempted){
            $unchanged=$false
            try{$unchanged=@(Compare-Object @($oldHistory|ConvertTo-Json -Compress) @((Get-LegacyHistoryHashes)|ConvertTo-Json -Compress) -CaseSensitive).Count -eq 0}
            finally{$restored=Restore-VerifiedLegacyCollector $ReaderSid $persisted.legacyTaskFingerprint}
        }
    }
}
Check 'legacy_history_byte_identical_while_stopped' ($oldHistory.Count -gt 0 -and $unchanged)
Check 'legacy_restart_verified' ($restored -and $restored.processId -ne $oldSample.processId -and $restored.quality -eq 'cpu_available')
$legacyAfter=Get-LegacyTaskIdentity $ReaderSid
Check 'legacy_task_definition_and_acl_preserved' ($legacyAfter.enabled -and $legacyAfter.fingerprint -ceq $legacy.fingerprint -and $legacyAfter.sddl -ceq $legacy.sddl)
Check 'legacy_payload_preserved' ((Assert-LegacyPayload $ReaderSid $LegacyManifest $LegacyManifestSha256).files -eq 12)
Check 'managed_tasks_removed_and_intent_stopped' (@(Find-RecoveryTask $root).Count -eq 0 -and @(Find-QualificationTask $root).Count -eq 0 -and (Read-RuntimeRecord $root $ReaderSid).phase -ceq 'stopped')
Check 'stable_payload_retained_for_cutover' ((Read-DeploymentState $root $ReaderSid).active -ceq $Digest -and (Get-ManagedCollectorVersion $root $ReaderSid $Digest) -ceq '0.2.0-dev.5')
Check 'one_legacy_collector_restored' (@(Get-CollectorProcesses).Count -eq 1 -and @(Get-ManagedProcesses $legacy.exe).Count -eq 1)
$checks.Add([pscustomobject]@{test='worker_identities';pass=$true;before=$oldSample.processId;managed=$managedSample.processId;restored=$restored.processId})
$checks.ToArray()|ConvertTo-Json -Depth 4 -Compress
