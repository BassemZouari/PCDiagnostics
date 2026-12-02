# Read-only qualification reader. Source release-contract, deployment-store and managed-runtime first.
function Read-RuntimeRecord([string]$Root,[string]$ReaderSid) {
    $path=Join-Path $Root 'runtime.json'
    if(-not (Test-Path -LiteralPath $path)){return $null}
    Assert-ProtectedObject $path $ReaderSid
    if((Get-Item -LiteralPath $path).Length -gt 4096){throw 'Runtime record exceeds limit'}
    $v=Read-ManagedJson $path
    if($v.schemaVersion -ne 1 -or $v.phase -cnotin 'transitioning','running','stopped' -or $v.intent -cnotin 'running','stopped' -or ($v.phase -ne 'transitioning' -and $v.phase -cne $v.intent) -or ($v.generation -isnot [int] -and $v.generation -isnot [long]) -or $v.generation -lt 0 -or $v.operation -cnotmatch '^[0-9a-f]{32}$'){throw 'Invalid runtime record'}
    if($v.phase -eq 'running'){
        Assert-Digest $v.digest
        if(($v.processId -isnot [int] -and $v.processId -isnot [long]) -or $v.processId -le 0 -or -not $v.startedAt){throw 'Invalid running identity'}
        $null=[DateTimeOffset]$v.startedAt
    }
    $v
}
function Get-ManagedRead([string]$Root,[string]$ReaderSid) {
    $Root=Assert-DeploymentRootName $Root
    Assert-ProtectedObject $Root $ReaderSid $true
    $state=Read-DeploymentState $Root $ReaderSid
    $record=Read-RuntimeRecord $Root $ReaderSid
    if(-not $record -or $record.phase -ne 'running' -or -not $state.active -or $record.generation -ne $state.generation -or $record.digest -cne $state.active){
        return [pscustomobject]@{fresh=$false;state='inactive_or_transitioning';generation=$state.generation;digest=$state.active}
    }
    $task=Assert-QualificationTask $Root $state.active $ReaderSid
    if($task.State -ne 'Running'){return [pscustomobject]@{fresh=$false;state='not_running';generation=$state.generation;digest=$state.active}}
    $data=Join-Path $Root 'data'
    Assert-ProtectedObject $data $ReaderSid
    foreach($name in 'latest.json','status.json'){Assert-ProtectedObject (Join-Path $data $name) $ReaderSid}
    $latest=Read-ManagedJson (Join-Path $data 'latest.json')
    $status=Read-ManagedJson (Join-Path $data 'status.json')
    $failure=$null
    $failurePath=Join-Path $data 'failure.json'
    if(Test-Path -LiteralPath $failurePath){Assert-ProtectedObject $failurePath $ReaderSid;$failure=Read-ManagedJson $failurePath}
    $age=([DateTimeOffset]::UtcNow-[DateTimeOffset]$latest.timestamp).TotalSeconds
    $ok=$latest.schemaVersion -eq 1 -and $latest.deploymentDigest -ceq $state.active -and $status.deploymentDigest -ceq $state.active -and $latest.processId -eq $record.processId -and $status.processId -eq $record.processId -and $latest.sequence -gt 0 -and $latest.sequence -eq $status.sequence -and $latest.timestamp -eq $status.timestamp -and $status.state -ceq 'running' -and [DateTimeOffset]$latest.startedAt -eq [DateTimeOffset]$record.startedAt -and [DateTimeOffset]$latest.timestamp -ge [DateTimeOffset]$record.startedAt -and $age -ge -2 -and $age -le 35 -and ($null -eq $failure -or ($failure.state -ceq 'error' -and [DateTimeOffset]$failure.timestamp -lt [DateTimeOffset]$latest.timestamp))
    # Standard-user CIM exposes creation time, image name and session, but not a
    # SYSTEM executable's full path. Exact image path is qualified on elevated start.
    $process=@(Get-CimInstance Win32_Process -Filter ('ProcessId='+[long]$record.processId) -ErrorAction Stop)
    $ok=$ok -and $process.Count -eq 1 -and $process[0].Name -ceq 'PCDiagnostics.Collector.exe' -and $process[0].SessionId -eq 0 -and $null -ne $process[0].CreationDate -and [math]::Abs(([DateTimeOffset]$process[0].CreationDate-[DateTimeOffset]$record.startedAt).TotalMilliseconds) -le 2
    # Re-read both control records; never accept a pair straddling a transition.
    $again=Read-DeploymentState $Root $ReaderSid
    $runtimeAgain=Read-RuntimeRecord $Root $ReaderSid
    $ok=$ok -and $again.generation -eq $state.generation -and $again.active -ceq $state.active -and $runtimeAgain.phase -ceq 'running' -and $runtimeAgain.operation -ceq $record.operation -and $runtimeAgain.generation -eq $record.generation -and $runtimeAgain.digest -ceq $record.digest -and $runtimeAgain.processId -eq $record.processId -and $runtimeAgain.startedAt -ceq $record.startedAt -and (Get-ScheduledTask -TaskName (Get-QualificationTaskName $Root) -TaskPath '\').State -eq 'Running'
    [pscustomobject]@{fresh=[bool]$ok;state=if($ok){'running'}else{'stale_or_mismatched'};generation=$state.generation;digest=$state.active;processId=$record.processId;ageSeconds=[math]::Round($age,2);snapshot=if($ok){$latest}else{$null};status=if($ok){$status}else{$null};failure=if($ok){$failure}else{$null}}
}
