# Protected managed worker lifecycle, with production startup exclusion.
# Requires release-contract.ps1 and deployment-store.ps1.
function Get-ManagedCollectorPath([string]$Root,[string]$Digest) {
    Assert-Digest $Digest
    Join-Path (Assert-DeploymentRootName $Root) ('payloads/'+$Digest+'/collector/PCDiagnostics.Collector.exe')
}
function Read-RecoveryConfiguration([string]$Root,[string]$ReaderSid) {
    $path=Join-Path $Root 'supervisor.json'
    if(-not (Test-Path -LiteralPath $path)){return $null}
    Assert-ProtectedObject $path $ReaderSid
    if((Get-Item -LiteralPath $path).Length -gt 4096){throw 'Supervisor configuration too large'}
    $v=[IO.File]::ReadAllText($path)|ConvertFrom-Json -AsHashtable -DateKind String
    if($v.Count -ne 5 -or $v.schemaVersion -ne 1 -or $v.engine -isnot [string] -or -not $v.engine -or $v.installationId -cnotmatch '^[0-9a-f]{32}$' -or $v.startBoundary -cnotmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}$'){throw 'Invalid supervisor configuration'}
    Assert-Digest $v.bundleSha256
    $bundle=Join-Path $Root 'supervisor.ps1'
    Assert-ProtectedObject $bundle $ReaderSid
    $size=(Get-Item -LiteralPath $bundle).Length
    if($size -lt 1 -or $size -gt 512KB -or (Get-FileHash -LiteralPath $bundle).Hash -cne $v.bundleSha256){throw 'Supervisor bundle identity mismatch'}
    $v
}
function Get-QualificationWorkerLimit([string]$Root,[string]$ReaderSid) {
    if(Read-RecoveryConfiguration $Root $ReaderSid){'PT0S'}else{'PT2M'}
}
function Assert-NoOtherCollectorLaunchers([switch]$AllowLegacy) {
    foreach($task in Get-ScheduledTask -ErrorAction Stop){
        if(-not $task.Settings.Enabled){continue}
        if($AllowLegacy -and $task.TaskPath -ceq '\' -and $task.TaskName -ceq 'PCDiagnostics-Collector'){continue}
        foreach($action in $task.Actions){
            if($action.Execute -and [IO.Path]::GetFileName($action.Execute.Trim('"')) -ieq 'PCDiagnostics.Collector.exe'){throw 'Another enabled collector launcher exists'}
        }
    }
}
function Assert-ProductionStartAllowed([string]$Root,[string]$ReaderSid) {
    if(-not (Test-ProductionRoot $Root)){return}
    # The legacy registration is preserved as the rollback path, but must be disabled.
    $legacy=@(Get-ScheduledTask -TaskPath '\' -ErrorAction Stop|Where-Object TaskName -ceq 'PCDiagnostics-Collector')
    if($legacy.Count -gt 1 -or ($legacy.Count -eq 1 -and ($legacy[0].Settings.Enabled -or $legacy[0].State -eq 'Running'))){throw 'Legacy collector task must be disabled before managed production startup'}
    Assert-NoOtherCollectorLaunchers
    if(@(Get-CollectorProcesses).Count){throw 'Another collector process is present; managed production startup refused'}
    if(-not (Read-RecoveryConfiguration $Root $ReaderSid)){throw 'Production recovery supervisor configuration required'}
    $null=Assert-RecoveryTask $Root $ReaderSid
}
function Register-ProtectedQualificationTask([string]$Root,[string]$Digest,[string]$ReaderSid) {
    Assert-DeploymentAdministrator
    Assert-ProductionStartAllowed $Root $ReaderSid
    $name=Get-QualificationTaskName $Root
    $exe=Get-ManagedCollectorPath $Root $Digest
    $sid=[Security.Principal.SecurityIdentifier]::new($ReaderSid)
    if($sid.Value -notmatch '^S-1-5-21-(?:\d+-){3}\d+$'){throw 'Expected ordinary account SID'}
    $svc=New-Object -ComObject 'Schedule.Service';$svc.Connect()
    $definition=$svc.NewTask(0)
    $definition.RegistrationInfo.Description='Protected PCDiagnostics managed collector'
    $definition.Principal.UserId='SYSTEM';$definition.Principal.LogonType=5;$definition.Principal.RunLevel=1
    $definition.Settings.AllowDemandStart=$true;$definition.Settings.Enabled=$true
    $definition.Settings.DisallowStartIfOnBatteries=$false;$definition.Settings.StopIfGoingOnBatteries=$false
    $definition.Settings.ExecutionTimeLimit=(Get-QualificationWorkerLimit $Root $ReaderSid);$definition.Settings.MultipleInstances=2
    $definition.Settings.StartWhenAvailable=$false
    $action=$definition.Actions.Create(0);$action.Path=$exe;$action.Arguments='--managed';$action.WorkingDirectory=Split-Path $exe
    $sddl="O:BAG:BAD:PAI(A;;FA;;;SY)(A;;FA;;;BA)(A;;FR;;;$ReaderSid)"
    # TASK_CREATE | TASK_DONT_ADD_PRINCIPAL_ACE. No existing task is overwritten.
    $null=$svc.GetFolder('\').RegisterTaskDefinition($name,$definition,0x12,'SYSTEM',$null,5,$sddl)
}
function Assert-QualificationTask([string]$Root,[string]$Digest,[string]$ReaderSid) {
    $name=Get-QualificationTaskName $Root
    $exe=Get-ManagedCollectorPath $Root $Digest
    $t=Get-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction Stop
    if(@($t.Actions).Count -ne 1 -or $t.Actions.Execute -cne $exe -or $t.Actions.Arguments -cne '--managed' -or $t.Actions.WorkingDirectory -cne (Split-Path $exe) -or $t.Principal.UserId -notin 'SYSTEM','S-1-5-18','NT AUTHORITY\SYSTEM' -or $t.Principal.LogonType.ToString() -ne 'ServiceAccount' -or [int]$t.Principal.RunLevel -ne 1 -or -not $t.Settings.AllowDemandStart -or $t.Settings.DisallowStartIfOnBatteries -or $t.Settings.StopIfGoingOnBatteries -or $t.Settings.RestartCount -ne 0 -or $t.Settings.StartWhenAvailable -or @($t.Triggers|Where-Object {$_}).Count -ne 0 -or $t.Settings.ExecutionTimeLimit -ne (Get-QualificationWorkerLimit $Root $ReaderSid) -or $t.Settings.MultipleInstances.ToString() -ne 'IgnoreNew'){throw 'Unexpected qualification task configuration'}
    $svc=New-Object -ComObject 'Schedule.Service'
    $svc.Connect()
    $registered=$svc.GetFolder('\').GetTask($name)
    $d=[Security.AccessControl.RawSecurityDescriptor]::new($registered.GetSecurityDescriptor(7))
    if($d.Owner.Value -ne 'S-1-5-32-544' -or -not ($d.ControlFlags -band [Security.AccessControl.ControlFlags]::DiscretionaryAclProtected) -or $d.DiscretionaryAcl.Count -ne 3){throw 'Unexpected task owner or ACL'}
    foreach($sid in 'S-1-5-32-544','S-1-5-18',$ReaderSid){
        $ace=@($d.DiscretionaryAcl|Where-Object {$_.SecurityIdentifier.Value -eq $sid})
        $mask=if($sid -eq $ReaderSid){1179785}else{2032127}
        if($ace.Count -ne 1 -or $ace[0].AceType.ToString() -ne 'AccessAllowed' -or $ace[0].AceFlags.ToString() -ne 'None' -or $ace[0].AccessMask -ne $mask){throw 'Unexpected task rights'}
    }
    $t
}
function Get-CollectorProcesses {
    # Elevated lifecycle callers must not treat inaccessible process paths as absence.
    $workers=@(Get-CimInstance Win32_Process -Filter "Name='PCDiagnostics.Collector.exe'" -ErrorAction Stop)
    if(@($workers|Where-Object {-not $_.ExecutablePath}).Count){throw 'Collector process path unavailable; absence not established'}
    $workers
}
function Get-ManagedProcesses([string]$Exe) {
    @(Get-CollectorProcesses|Where-Object {$_.ExecutablePath -ieq $Exe})
}
function Assert-StoreWorkerAbsent([string]$Root) {
    $Root=Assert-DeploymentRootName $Root
    $prefix=$Root.TrimEnd('\')+'\'
    if(@(Get-CollectorProcesses|Where-Object {$_.ExecutablePath.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)}).Count){throw 'Collector process absence not established'}
}
function Read-ManagedJson([string]$Path) {
    $s=[IO.File]::Open($Path,[IO.FileMode]::Open,[IO.FileAccess]::Read,([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    try{
        $length=$s.Length
        if($length -lt 1 -or $length -gt 2MB){throw 'Managed telemetry file size outside limit'}
        $bytes=[byte[]]::new([int]$length);$s.ReadExactly($bytes)
        if($s.ReadByte() -ne -1){throw 'Managed telemetry grew during read'}
        [Text.UTF8Encoding]::new($false,$true).GetString($bytes)|ConvertFrom-Json -DateKind String
    }finally{$s.Dispose()}
}
function Wait-ManagedSample([string]$Root,[string]$Digest,[datetimeoffset]$NotBefore,[int]$PreviousPid=0,[long]$MinSequence=1,[string]$ExpectedVersion='0.2.0-dev.3') {
    $exe=Get-ManagedCollectorPath $Root $Digest
    $name=Get-QualificationTaskName $Root
    $clock=[Diagnostics.Stopwatch]::StartNew()
    $lastError=$null
    do{
        try{
            $procs=@(Get-ManagedProcesses $exe)
            $latest=Read-ManagedJson (Join-Path $Root 'data/latest.json')
            $status=Read-ManagedJson (Join-Path $Root 'data/status.json')
            $failurePath=Join-Path $Root 'data/failure.json'
            $failure=$null
            try{$failure=Read-ManagedJson $failurePath}catch{if($_.Exception.GetBaseException() -isnot [IO.FileNotFoundException]){throw}}
            $stamp=[DateTimeOffset]$latest.timestamp
            $age=([DateTimeOffset]::UtcNow-$stamp).TotalSeconds
            if($procs.Count -eq 1 -and $procs[0].SessionId -eq 0 -and $procs[0].ProcessId -eq $latest.processId -and $latest.processId -ne $PreviousPid -and $status.processId -eq $latest.processId -and $latest.deploymentDigest -ceq $Digest -and $status.deploymentDigest -ceq $Digest -and $latest.sequence -eq $status.sequence -and $latest.sequence -ge $MinSequence -and $latest.timestamp -eq $status.timestamp -and $status.state -eq 'running' -and $stamp -ge $NotBefore -and $age -ge -2 -and $age -le 25 -and ($null -eq $failure -or ($failure.state -eq 'error' -and [DateTimeOffset]$failure.timestamp -lt $stamp)) -and $latest.collectorVersion -ceq $ExpectedVersion -and $latest.quality -eq 'cpu_available' -and @($latest.sensors|Where-Object {$_.hardwareType -eq 'Cpu' -and $_.name -eq 'CPU Package' -and $_.status -eq 'reported' -and $_.type -eq 'Temperature' -and $null -ne $_.value -and $_.value -is [ValueType] -and [double]::IsFinite([double]$_.value)}).Count -ge 1 -and (Get-ScheduledTask -TaskName $name -TaskPath '\').State -eq 'Running'){
                $owner=Invoke-CimMethod -InputObject $procs[0] -MethodName GetOwnerSid
                if($owner.ReturnValue -eq 0 -and $owner.Sid -eq 'S-1-5-18'){return $latest}
            }
        }catch{$lastError=$_.Exception.GetBaseException().GetType().Name}
        Start-Sleep -Milliseconds 500
    }while($clock.Elapsed.TotalSeconds -lt 35)
    throw ('Managed collector did not produce identity-qualified CPU telemetry within deadline; last read error: '+$lastError)
}
function Stop-QualificationTask([string]$Root,[string]$Digest,[string]$ReaderSid) {
    $null=Assert-QualificationTask $Root $Digest $ReaderSid
    $name=Get-QualificationTaskName $Root
    $exe=Get-ManagedCollectorPath $Root $Digest
    if((Get-ScheduledTask -TaskName $name -TaskPath '\').State -eq 'Running'){Stop-ScheduledTask -TaskName $name -TaskPath '\'}
    $clock=[Diagnostics.Stopwatch]::StartNew()
    do{
        if((Get-ScheduledTask -TaskName $name -TaskPath '\').State -ne 'Running' -and @(Get-ManagedProcesses $exe).Count -eq 0){return}
        Start-Sleep -Milliseconds 250
    }while($clock.Elapsed.TotalSeconds -lt 10)
    throw 'Managed collector stop not confirmed; task retained for reconciliation'
}
function Invoke-ManagedQualification([string]$Root,[string]$ReaderSid,[long]$ExpectedGeneration) {
    Assert-DeploymentAdministrator
    $Root=Assert-DeploymentRootName $Root
    Assert-ProtectedObject $Root $ReaderSid $true
    Assert-ProtectedObject (Join-Path $Root 'payloads') $ReaderSid
    $lock=Join-Path $Root 'deployment.lock'
    Assert-ProtectedObject $lock $ReaderSid
    $lease=[IO.File]::Open($lock,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    try{
        $state=Read-DeploymentState $Root $ReaderSid
        if($state.generation -ne $ExpectedGeneration -or -not $state.active){throw 'Active deployment generation mismatch'}
        $digest=$state.active
        $m=Assert-InstalledPayload $Root $ReaderSid $digest
        if($m.packageVersion -ne '0.3.0-rc.3'){throw 'Managed qualification requires RC3'}
        $exe=Get-ManagedCollectorPath $Root $digest
        $name=Get-QualificationTaskName $Root
        if(Get-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction SilentlyContinue){throw 'Existing qualification task; reconcile'}
        if(@(Get-ManagedProcesses $exe).Count){throw 'Existing managed collector; reconcile'}
        $data=Join-Path $Root 'data'
        if(-not (Test-Path -LiteralPath $data)){[IO.Directory]::CreateDirectory($data)|Out-Null}
        Assert-ProtectedObject $data $ReaderSid
        foreach($item in Get-ChildItem -LiteralPath $data -Force -Recurse){Assert-ProtectedObject $item.FullName $ReaderSid}
        $registered=$false;$secured=$false
        $checks=[Collections.Generic.List[object]]::new()
        function Record([string]$test,[bool]$pass){$checks.Add([pscustomobject]@{test=$test;pass=$pass});if(-not $pass){throw ('Managed qualification failed: '+$test)}}
        try{
            Register-ProtectedQualificationTask $Root $digest $ReaderSid
            $registered=$true
            $null=Assert-QualificationTask $Root $digest $ReaderSid
            $secured=$true
            Record 'fixed_demand_task_and_acl' $true
            $started=[DateTimeOffset]::UtcNow
            Start-ScheduledTask -TaskName $name -TaskPath '\'
            $first=Wait-ManagedSample $Root $digest $started
            Record 'system_start_exact_payload_and_cpu' $true
            $second=Wait-ManagedSample $Root $digest $started 0 ($first.sequence+1)
            Record 'sequence_advances_same_worker' ($second.processId -eq $first.processId)
            Stop-QualificationTask $Root $digest $ReaderSid
            Record 'stop_confirmed' $true
            $historyDir=Join-Path $data 'history'
            $before=@{}
            foreach($file in Get-ChildItem -LiteralPath $historyDir -File -Filter '*.jsonl'){
                Assert-ProtectedObject $file.FullName $ReaderSid
                if($file.Length -gt 24MB){throw 'History exceeds daily limit'}
                $before[$file.Name]=[IO.File]::ReadAllBytes($file.FullName)
            }
            $beforeBytes=0L;foreach($prior in $before.Values){$beforeBytes+=$prior.Length}
            if(-not $before.Count -or $beforeBytes -eq 0){throw 'Expected committed history before restart'}
            $started=[DateTimeOffset]::UtcNow
            Start-ScheduledTask -TaskName $name -TaskPath '\'
            $next=Wait-ManagedSample $Root $digest $started $first.processId
            Record 'restart_fresh_worker_same_payload' ($next.processId -ne $first.processId)
            Stop-QualificationTask $Root $digest $ReaderSid
            Record 'restart_stop_confirmed' $true
            $afterBytes=0L;$preserved=$true;$seen=@{}
            foreach($file in Get-ChildItem -LiteralPath $historyDir -File -Filter '*.jsonl'){
                Assert-ProtectedObject $file.FullName $ReaderSid
                if($file.Length -gt 24MB){throw 'History exceeds daily limit'}
                $afterBytes+=$file.Length;$seen[$file.Name]=$true
                if($before.ContainsKey($file.Name)){
                    $prior=$before[$file.Name]
                    if($file.Length -lt $prior.Length){$preserved=$false;continue}
                    if($prior.Length -gt 0){
                        $stream=[IO.File]::OpenRead($file.FullName)
                        try{$prefix=[byte[]]::new($prior.Length);$stream.ReadExactly($prefix)}finally{$stream.Dispose()}
                        if([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($prefix)) -cne [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($prior))){$preserved=$false}
                    }
                }
            }
            foreach($file in $before.Keys){if(-not $seen.ContainsKey($file)){$preserved=$false}}
            Record 'history_preserved_across_restart' ($preserved -and $afterBytes -gt $beforeBytes)
            $null=Assert-InstalledPayload $Root $ReaderSid $digest
            Record 'immutable_payload_unchanged' $true
            foreach($item in Get-ChildItem -LiteralPath $data -Recurse -Force){Assert-ProtectedObject $item.FullName $ReaderSid}
            Record 'telemetry_acl_and_owner' $true
        }finally{
            if($registered){
                # Before first start, failed ACL setup is safe to unregister; after start, require confirmed stop.
                if($secured){Stop-QualificationTask $Root $digest $ReaderSid}
                else{throw 'Task validation failed; retained for reconciliation'}
                Unregister-ScheduledTask -TaskName $name -TaskPath '\' -Confirm:$false
            }
        }
        Record 'qualification_task_removed' (-not (Get-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction SilentlyContinue))
        Record 'managed_state_unchanged' ((Read-DeploymentState $Root $ReaderSid).generation -eq $ExpectedGeneration)
        $checks.ToArray()
    }finally{$lease.Dispose()}
}
