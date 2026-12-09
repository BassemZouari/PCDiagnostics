# Protected managed transactions. Requires release-contract, deployment-store,
# managed-runtime, managed-reader and recovery-supervisor for production.
function Get-ManagedCollectorVersion([string]$Root,[string]$ReaderSid,[string]$Digest) {
    $manifest=Assert-InstalledPayload $Root $ReaderSid $Digest
    if((Test-ProductionRoot $Root) -and $manifest.packageVersion -cnotin '0.3.0-rc.6','0.3.0','0.3.1'){throw 'Package lacks stable production-root support'}
    switch($manifest.packageVersion){
        '0.3.0-rc.3' { '0.2.0-dev.3' }
        '0.3.0-rc.4' { '0.2.0-dev.4' }
        '0.3.0-rc.5' { '0.2.0-dev.4' }
        '0.3.0-rc.6' { '0.2.0-dev.5' }
        '0.3.0' { '0.2.0-dev.5' }
        '0.3.1' { '0.2.0-dev.5' }
        default { throw 'Package does not support managed handoff' }
    }
}
function Write-ManagedControlRecord([string]$Root,[string]$ReaderSid,[string]$Name,$Record) {
    if($Name -cnotin 'runtime.json','state.json'){throw 'Invalid control record name'}
    $path=Join-Path $Root $Name
    if(Test-Path -LiteralPath $path){Assert-ProtectedObject $path $ReaderSid}
    $temp=Join-Path $Root ('control-'+[guid]::NewGuid().ToString('N')+'.tmp')
    Write-DeploymentFile $temp ([Text.UTF8Encoding]::new($false).GetBytes(($Record|ConvertTo-Json -Depth 6 -Compress)))
    Assert-ProtectedObject $temp $ReaderSid
    [IO.File]::Move($temp,$path,$true)
}
function Set-ManagedPhase([string]$Root,[string]$ReaderSid,[string]$Phase,[long]$Generation,[string]$Digest,$Sample,[ValidateSet('running','stopped')][string]$Intent='running') {
    $record=[ordered]@{
        schemaVersion=1;phase=$Phase;intent=$Intent;generation=$Generation;operation=[guid]::NewGuid().ToString('N')
        digest=$Digest;processId=if($Sample){$Sample.processId}else{$null}
        startedAt=if($Sample){$Sample.startedAt}else{$null}
    }
    Write-ManagedControlRecord $Root $ReaderSid 'runtime.json' $record
}
function Find-QualificationTask([string]$Root) {
    $name=Get-QualificationTaskName $Root
    # Enumerate root folder only; errors are not mistaken for task absence.
    @(Get-ScheduledTask -TaskPath '\' -ErrorAction Stop|Where-Object TaskName -ceq $name)
}
function Remove-ManagedWorker([string]$Root,[string]$ReaderSid,[string]$Digest) {
    $name=Get-QualificationTaskName $Root
    $exe=Get-ManagedCollectorPath $Root $Digest
    $tasks=@(Find-QualificationTask $Root)
    if($tasks.Count -gt 1){throw 'Ambiguous qualification task'}
    if($tasks.Count -eq 1){
        Stop-QualificationTask $Root $Digest $ReaderSid
        $null=Assert-QualificationTask $Root $Digest $ReaderSid
        Unregister-ScheduledTask -TaskName $name -TaskPath '\' -Confirm:$false -ErrorAction Stop
    }
    if(@(Find-QualificationTask $Root).Count -or @(Get-ManagedProcesses $exe).Count){throw 'Managed worker removal unconfirmed'}
}
function Start-ManagedWorker([string]$Root,[string]$ReaderSid,[string]$Digest) {
    $version=Get-ManagedCollectorVersion $Root $ReaderSid $Digest
    $exe=Get-ManagedCollectorPath $Root $Digest
    $name=Get-QualificationTaskName $Root
    if(@(Find-QualificationTask $Root).Count -or @(Get-ManagedProcesses $exe).Count){throw 'Existing qualification task or worker; reconcile'}
    Assert-StoreWorkerAbsent $Root
    Assert-ProductionStartAllowed $Root $ReaderSid
    $data=Join-Path $Root 'data'
    if(-not (Test-Path -LiteralPath $data)){[IO.Directory]::CreateDirectory($data)|Out-Null}
    Assert-ProtectedObject $data $ReaderSid
    foreach($item in Get-ChildItem -LiteralPath $data -Force -Recurse){Assert-ProtectedObject $item.FullName $ReaderSid}
    $registered=$false;$secured=$false
    try{
        Register-ProtectedQualificationTask $Root $Digest $ReaderSid
        $registered=$true
        $null=Assert-QualificationTask $Root $Digest $ReaderSid
        $secured=$true
        $started=[DateTimeOffset]::UtcNow
        Start-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction Stop
        Wait-ManagedSample $Root $Digest $started 0 1 $version
    }catch{
        $cause=$_
        if($registered){
            if($secured){Remove-ManagedWorker $Root $ReaderSid $Digest}
            else{throw 'Task validation failed; retained for reconciliation'}
        }
        throw $cause
    }
}
function Invoke-ManagedHandoff {
    param([Parameter(Mandatory)][string]$Root,[Parameter(Mandatory)][string]$ReaderSid,
          [Parameter(Mandatory)][ValidateSet('Start','Switch','Rollback','Stop','Recover','Reconcile')][string]$Action,
          [Parameter(Mandatory)][long]$ExpectedGeneration,[string]$Archive,[string]$Digest,
          [switch]$SimulateFailureBeforeCommit)
    Assert-DeploymentAdministrator
    $Root=Assert-DeploymentRootName $Root
    Assert-ProtectedObject $Root $ReaderSid $true
    Assert-ProtectedObject (Join-Path $Root 'payloads') $ReaderSid
    $lock=Join-Path $Root 'deployment.lock'
    Assert-ProtectedObject $lock $ReaderSid
    $lease=[IO.File]::Open($lock,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    try{
        $state=Read-DeploymentState $Root $ReaderSid
        if($state.generation -ne $ExpectedGeneration){throw 'Active deployment generation mismatch'}
        $record=Read-RuntimeRecord $Root $ReaderSid
        if($Action -eq 'Reconcile'){
            if(-not $state.active -or -not $record -or $record.phase -eq 'stopped'){
                if(@(Find-QualificationTask $Root).Count -or ($record -and $record.phase -ne 'stopped')){throw 'Unexpected inactive runtime; reconcile manually'}
                Assert-StoreWorkerAbsent $Root
                return (Get-ManagedRead $Root $ReaderSid)
            }
            if($record.phase -eq 'running'){
                if($record.generation -ne $state.generation -or $record.digest -cne $state.active){throw 'Running runtime identity mismatch'}
                $null=Get-ManagedCollectorVersion $Root $ReaderSid $state.active
                $tasks=@(Find-QualificationTask $Root)
                if($tasks.Count -gt 1){throw 'Ambiguous qualification task'}
                $task=$null
                if($tasks.Count -eq 1){$task=Assert-QualificationTask $Root $state.active $ReaderSid}
                $exe=Get-ManagedCollectorPath $Root $state.active
                $procs=@(Get-ManagedProcesses $exe)
                # Never replace a live but stale worker on a single observation.
                if($procs.Count -gt 1){throw 'Ambiguous managed worker identity'}
                if($procs.Count -or ($task -and $task.State -eq 'Running')){
                    return (Get-ManagedRead $Root $ReaderSid)
                }
                # Confirmed absent worker; mark the transition while holding the lease.
                Set-ManagedPhase $Root $ReaderSid 'transitioning' $state.generation $state.active $null
                $record=Read-RuntimeRecord $Root $ReaderSid
            }
            $Action='Recover'
        }
        if(-not $state.active){throw 'Active deployment generation mismatch'}
        $oldDigest=$state.active
        $null=Get-ManagedCollectorVersion $Root $ReaderSid $oldDigest
        if($Action -eq 'Recover'){
            if(-not $record -or $record.phase -ne 'transitioning'){throw 'No interrupted handoff to reconcile'}
            # Authoritative state decides the recovery target. Never stop an unknown task.
            $known=@(@($oldDigest,$state.previous,$record.digest)|Where-Object {$_}|Sort-Object -Unique)
            foreach($id in $known){$null=Get-ManagedCollectorVersion $Root $ReaderSid $id}
            $tasks=@(Find-QualificationTask $Root)
            if($tasks.Count -gt 1){throw 'Ambiguous qualification task'}
            if($tasks.Count -eq 1){
                $matches=@($known|Where-Object {(Get-ManagedCollectorPath $Root $_) -ceq $tasks[0].Actions.Execute})
                if($matches.Count -ne 1){throw 'Unknown interrupted task; manual reconciliation required'}
                Remove-ManagedWorker $Root $ReaderSid $matches[0]
            }
            foreach($id in $known){if(@(Get-ManagedProcesses (Get-ManagedCollectorPath $Root $id)).Count){throw 'Unmanaged worker exists; manual reconciliation required'}}
            if($record.intent -eq 'stopped'){
                Set-ManagedPhase $Root $ReaderSid 'stopped' $state.generation $oldDigest $null 'stopped'
                return (Get-ManagedRead $Root $ReaderSid)
            }
            $sample=Start-ManagedWorker $Root $ReaderSid $oldDigest
            Set-ManagedPhase $Root $ReaderSid 'running' $state.generation $oldDigest $sample
            return (Get-ManagedRead $Root $ReaderSid)
        }
        if($record -and $record.phase -eq 'transitioning'){throw 'Interrupted handoff; run explicit recovery after verifying state'}
        if($Action -eq 'Start'){
            Assert-ProductionStartAllowed $Root $ReaderSid
            if(($record -and $record.phase -ne 'stopped') -or @(Find-QualificationTask $Root).Count){throw 'Runtime not quiescent'}
            Set-ManagedPhase $Root $ReaderSid 'transitioning' $state.generation $oldDigest $null
            $sample=Start-ManagedWorker $Root $ReaderSid $oldDigest
            Set-ManagedPhase $Root $ReaderSid 'running' $state.generation $oldDigest $sample
            return (Get-ManagedRead $Root $ReaderSid)
        }
        if(-not $record -or $record.phase -ne 'running' -or $record.generation -ne $state.generation -or $record.digest -cne $oldDigest){throw 'Running runtime identity mismatch'}
        $null=Assert-QualificationTask $Root $oldDigest $ReaderSid
        if($Action -eq 'Stop'){
            Set-ManagedPhase $Root $ReaderSid 'transitioning' $state.generation $oldDigest $null 'stopped'
            Remove-ManagedWorker $Root $ReaderSid $oldDigest
            Set-ManagedPhase $Root $ReaderSid 'stopped' $state.generation $oldDigest $null 'stopped'
            return (Get-ManagedRead $Root $ReaderSid)
        }
        if($state.generation -eq [long]::MaxValue){throw 'Deployment generation exhausted'}
        if($Action -eq 'Switch'){
            Assert-Digest $Digest
            if($Digest -ceq $oldDigest){throw 'Already active digest'}
            if(-not $Archive){throw 'Archive required'}
            $null=Add-DeploymentPayload $Root $ReaderSid $Archive $Digest
            $target=$Digest
        }else{
            if(-not $state.previous){throw 'No rollback target'}
            $target=$state.previous
        }
        $null=Get-ManagedCollectorVersion $Root $ReaderSid $target
        if(-not (Get-ManagedRead $Root $ReaderSid).fresh){throw 'Current worker is not qualified fresh'}
        Set-ManagedPhase $Root $ReaderSid 'transitioning' $state.generation $target $null
        Remove-ManagedWorker $Root $ReaderSid $oldDigest
        # Before commit, old offline state remains authoritative. Never restore a worker
        # unless candidate removal has been confirmed. After commit, mismatches fail closed.
        try{
            $sample=Start-ManagedWorker $Root $ReaderSid $target
            if($SimulateFailureBeforeCommit){throw 'Injected activation failure before commit'}
        }catch{
            $cause=$_
            Remove-ManagedWorker $Root $ReaderSid $target
            $restored=Start-ManagedWorker $Root $ReaderSid $oldDigest
            Set-ManagedPhase $Root $ReaderSid 'running' $state.generation $oldDigest $restored
            if(-not (Get-ManagedRead $Root $ReaderSid).fresh){throw 'Restored worker not qualified'}
            throw ('Activation failed; previous worker restored: '+$cause.Exception.GetType().Name)
        }
        $next=[ordered]@{schemaVersion=1;generation=($state.generation+1);active=$target;previous=$oldDigest}
        Write-ManagedControlRecord $Root $ReaderSid 'state.json' $next
        Set-ManagedPhase $Root $ReaderSid 'running' $next.generation $target $sample
        Get-ManagedRead $Root $ReaderSid
    }finally{$lease.Dispose()}
}
