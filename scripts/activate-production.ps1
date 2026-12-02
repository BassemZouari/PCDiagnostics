# Native local activation of an already staged and rehearsed generation.
# Ordinary-user CLI routing is a separate, nonprivileged operation.
param([Parameter(Mandatory)][ValidateSet('Activate','Rollback')][string]$Action,
      [Parameter(Mandatory)][string]$ReaderSid,[Parameter(Mandatory)][string]$Digest,
      [Parameter(Mandatory)][long]$Generation,[Parameter(Mandatory)][string]$LegacyManifest,
      [Parameter(Mandatory)][string]$LegacyManifestSha256,
      [string]$Engine,[string]$Bundle,[string]$BundleDigest)
$ErrorActionPreference='Stop'
$repo=Split-Path $PSScriptRoot
foreach($file in 'release-contract.ps1','deployment-store.ps1','managed-runtime.ps1','managed-reader.ps1','managed-handoff.ps1','recovery-supervisor.ps1','production-migration.ps1'){
    . (Join-Path $repo ('scripts/'+$file))
}
Assert-DeploymentAdministrator
$root=Get-ProductionRoot
Assert-ProtectedObject $root $ReaderSid $true
$state=Read-DeploymentState $root $ReaderSid
if($state.generation -ne $Generation -or $state.active -cne $Digest -or $state.previous){throw 'Unexpected staged generation'}
$null=Get-ManagedCollectorVersion $root $ReaderSid $Digest
$backupPath=Join-Path $root 'legacy-rollback.json'
Assert-ProtectedObject $backupPath $ReaderSid
$backup=Read-ManagedJson $backupPath
$legacy=Get-LegacyTaskIdentity $ReaderSid
if($backup.schemaVersion -ne 1 -or $backup.generation -ne $Generation -or $backup.managedDigest -cne $Digest -or $backup.legacyTaskFingerprint -cne $legacy.fingerprint -or $backup.legacyManifestSha256 -cne $LegacyManifestSha256){throw 'Protected rollback identity mismatch'}
$null=Assert-LegacyPayload $ReaderSid $LegacyManifest $LegacyManifestSha256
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
            if($s.installationId -ceq $config.installationId -and $s.bundleSha256 -ceq $config.bundleSha256 -and [DateTimeOffset]$s.timestamp -gt $After -and $s.generation -eq $Generation -and $s.outcome -ceq $Outcome -and $s.exitCode -eq 0 -and ($WorkerId -eq 0 -or $s.processId -eq $WorkerId)){return $s}
        }catch{}
        Start-Sleep -Seconds 1
    }while($clock.Elapsed.TotalSeconds -lt 135)
    throw ('Supervisor result not observed: '+$Outcome)
}
function Restore-Legacy {
    Retry-Lease {Stop-ManagedProductionForRollback $ReaderSid $Generation $Digest}
    try{
        if(@(Find-RecoveryTask $root).Count -eq 1){Retry-Lease {Remove-ProtectedRecoverySupervisor $root $ReaderSid}}
    }finally{
        # The qualified restore function independently verifies managed quiescence.
        $restored=Restore-VerifiedLegacyCollector $ReaderSid $backup.legacyTaskFingerprint
    }
    $restored
}
if($Action -eq 'Rollback'){
    $restored=Restore-Legacy
    [pscustomobject]@{success=$true;action='Rollback';legacyPid=$restored.processId;fresh=$true;generation=$Generation;digest=$Digest}|ConvertTo-Json -Compress
    return
}
$record=Read-RuntimeRecord $root $ReaderSid
if(-not $legacy.enabled -or -not $record -or $record.phase -cne 'stopped' -or $record.generation -ne $Generation -or $record.digest -cne $Digest){throw 'Expected enabled legacy and stopped managed stage'}
if(@(Get-ScheduledTask -TaskPath '\' -ErrorAction Stop|Where-Object {$_.TaskName -like 'PCDiagnostics*' -and $_.TaskName -ne 'PCDiagnostics-Collector'}).Count){throw 'Unexpected diagnostic task'}
Assert-StoreWorkerAbsent $root
foreach($n in 'supervisor.ps1','supervisor.json'){if(Test-Path -LiteralPath (Join-Path $root $n)){throw 'Existing supervisor files; reconcile first'}}
$old=Get-LegacyFreshSample $ReaderSid ([DateTimeOffset]::UtcNow.AddSeconds(-25))
if(@(Get-CollectorProcesses).Count -ne 1){throw 'Legacy is not the sole collector'}
$legacyMutationAttempted=$false
try{
    $installedAt=[DateTimeOffset]::UtcNow
    Install-ProtectedRecoverySupervisor $root $ReaderSid $Generation $Engine $Bundle $BundleDigest
    $offline=Wait-Tick $installedAt 'inactive'
    if(@(Find-QualificationTask $root).Count){throw 'Offline tick unexpectedly activated worker'}
    $legacyMutationAttempted=$true
    Disable-VerifiedLegacyCollector $ReaderSid $backup.legacyTaskFingerprint
    if(@(Get-CollectorProcesses).Count -or (Get-LegacyTaskIdentity $ReaderSid).enabled){throw 'Legacy quiescence unconfirmed'}
    $sample=Retry-Lease {Invoke-ManagedHandoff -Root $root -ReaderSid $ReaderSid -Action Start -ExpectedGeneration $Generation}
    if(-not $sample.fresh -or $sample.digest -cne $Digest -or $sample.generation -ne $Generation -or $sample.snapshot.collectorVersion -cne '0.2.0-dev.5'){throw 'Managed worker not qualified'}
    $tick=Wait-Tick ([DateTimeOffset]$sample.snapshot.startedAt) 'fresh' $sample.processId
    $read=Get-ManagedRead $root $ReaderSid
    $workers=@(Get-CollectorProcesses)
    if(-not $read.fresh -or $read.processId -ne $sample.processId -or $workers.Count -ne 1 -or $workers[0].ExecutablePath -cne (Get-ManagedCollectorPath $root $Digest)){throw 'Managed identity or freshness changed'}
    $after=Get-LegacyTaskIdentity $ReaderSid
    if($after.enabled -or $after.fingerprint -cne $backup.legacyTaskFingerprint){throw 'Legacy task changed'}
    $null=Assert-LegacyPayload $ReaderSid $LegacyManifest $LegacyManifestSha256
    [pscustomobject]@{success=$true;action='Activate';generation=$Generation;digest=$Digest;previousLegacyPid=$old.processId;managedPid=$read.processId;fresh=$true;supervisorInstallationId=$tick.installationId;supervisorBundleSha256=$tick.bundleSha256;supervisorTick=$tick.timestamp;legacyDisabled=$true;singleWorker=$true}|ConvertTo-Json -Compress
}catch{
    $cause=$_
    if($legacyMutationAttempted){
        try{$restored=Restore-Legacy}catch{throw ('Activation failed and safe legacy restore could not be established: '+$_.Exception.Message)}
        throw ('Activation failed; legacy restored with PID '+$restored.processId+': '+$cause.Exception.Message)
    }
    if(@(Find-RecoveryTask $root).Count -eq 1){
        Retry-Lease {Stop-ManagedProductionForRollback $ReaderSid $Generation $Digest}
        Retry-Lease {Remove-ProtectedRecoverySupervisor $root $ReaderSid}
    }
    throw $cause
}
