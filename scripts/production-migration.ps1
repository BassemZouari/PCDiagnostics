# Local production cutover prerequisites. No mutations at load time.
# Source release-contract, deployment-store, managed-runtime, managed-reader,
# managed-handoff and recovery-supervisor before calling.
function Get-ProductionRoot {
    Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'PCDiagnostics-Managed'
}
function Get-LegacyTaskIdentity([string]$ReaderSid) {
    $root=Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'PCDiagnostics'
    $exe=Join-Path $root 'PCDiagnostics.Collector.exe'
    $svc=New-Object -ComObject 'Schedule.Service';$svc.Connect()
    $task=$svc.GetFolder('\').GetTask('PCDiagnostics-Collector')
    $d=$task.Definition
    if($d.Actions.Count -ne 1 -or $d.Actions.Item(1).Type -ne 0 -or $d.Actions.Item(1).Path -cne $exe -or $d.Actions.Item(1).Arguments -or $d.Actions.Item(1).WorkingDirectory -cne $root -or $d.Principal.UserId -notin 'SYSTEM','S-1-5-18','NT AUTHORITY\SYSTEM' -or $d.Principal.LogonType -ne 5 -or $d.Principal.RunLevel -ne 1 -or $d.Settings.ExecutionTimeLimit -ne 'PT0S' -or $d.Settings.MultipleInstances -ne 2){throw 'Unexpected legacy task identity'}
    if($d.Triggers.Count -ne 2){throw 'Unexpected legacy trigger count'}
    $period=@(foreach($i in 1..$d.Triggers.Count){if($d.Triggers.Item($i).Type -eq 1){$d.Triggers.Item($i)}})
    $boot=@(foreach($i in 1..$d.Triggers.Count){if($d.Triggers.Item($i).Type -eq 8){$d.Triggers.Item($i)}})
    if($period.Count -ne 1 -or $boot.Count -ne 1 -or -not $period[0].Enabled -or $period[0].Repetition.Interval -ne 'PT1M' -or $period[0].Repetition.Duration -or -not $boot[0].Enabled -or $boot[0].Delay -ne 'PT20S'){throw 'Unexpected legacy recovery schedule'}
    $sddl=$task.GetSecurityDescriptor(7)
    $expected="O:BAG:BAD:PAI(A;;FA;;;SY)(A;;FA;;;BA)(A;;FR;;;$ReaderSid)"
    # Compare canonical binary descriptors, not incidental textual formatting.
    $actualSd=[Security.AccessControl.RawSecurityDescriptor]::new($sddl)
    $expectedSd=[Security.AccessControl.RawSecurityDescriptor]::new($expected)
    $a=[byte[]]::new($actualSd.BinaryLength);$b=[byte[]]::new($expectedSd.BinaryLength)
    $actualSd.GetBinaryForm($a,0);$expectedSd.GetBinaryForm($b,0)
    if([Convert]::ToHexString($a) -cne [Convert]::ToHexString($b)){throw 'Unexpected legacy task ACL'}
    $xml=[xml]$task.Xml
    $ns=[Xml.XmlNamespaceManager]::new($xml.NameTable)
    $ns.AddNamespace('t',$xml.DocumentElement.NamespaceURI)
    $settings=$xml.SelectSingleNode('/t:Task/t:Settings',$ns)
    if(-not $settings){throw 'Legacy task settings absent'}
    # Enabled=true is the XML default and may be omitted by Task Scheduler.
    $enabled=$settings.SelectSingleNode('t:Enabled',$ns)
    if($enabled){$null=$settings.RemoveChild($enabled)}
    $fingerprint=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($xml.OuterXml)))
    [pscustomobject]@{task=$task;enabled=[bool]$task.Enabled;state=[int]$task.State;xml=$task.Xml;sddl=$sddl;fingerprint=$fingerprint;exe=$exe;root=$root}
}
function Assert-LegacyPayload([string]$ReaderSid,[string]$ManifestPath,[string]$ManifestSha256) {
    Assert-Digest $ManifestSha256
    $stream=[IO.File]::Open($ManifestPath,'Open','Read','Read')
    try{
        if($stream.Length -lt 1 -or $stream.Length -gt 64KB){throw 'Legacy manifest size invalid'}
        $bytes=[byte[]]::new([int]$stream.Length);$stream.ReadExactly($bytes)
    }finally{$stream.Dispose()}
    if([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) -cne $ManifestSha256){throw 'Legacy manifest identity mismatch'}
    $manifest=[Text.UTF8Encoding]::new($false,$true).GetString($bytes)|ConvertFrom-Json
    if($manifest.version -cne '0.1.0' -or $manifest.readerSid -cne $ReaderSid){throw 'Unexpected legacy manifest identity'}
    $root=Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'PCDiagnostics'
    Assert-ProtectedObject $root $ReaderSid $true
    $expected=@($script:ReleaseFiles|Where-Object {$_ -clike 'collector/*'}|ForEach-Object {$_.Substring(10)})
    if(@($manifest.files).Count -ne $expected.Count -or @(Compare-Object $expected @($manifest.files.name) -CaseSensitive).Count){throw 'Unexpected legacy payload list'}
    foreach($f in $manifest.files){
        Assert-Digest $f.sha256
        $path=Join-Path $root $f.name
        Assert-ProtectedObject $path $ReaderSid
        if((Get-Item -LiteralPath $path).Length -ne $f.length -or (Get-FileHash -LiteralPath $path).Hash -cne $f.sha256){throw 'Legacy payload hash mismatch'}
    }
    $data=Join-Path $root 'data';Assert-ProtectedObject $data $ReaderSid
    Assert-ProtectedObject (Join-Path $data 'history') $ReaderSid
    [pscustomobject]@{root=$root;files=$expected.Count;manifestSha256=$ManifestSha256}
}
function Get-LegacyFreshSample([string]$ReaderSid,[datetimeoffset]$NotBefore,[int]$Seconds=45) {
    $root=Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'PCDiagnostics'
    $exe=Join-Path $root 'PCDiagnostics.Collector.exe'
    $clock=[Diagnostics.Stopwatch]::StartNew()
    do{
        try{
            $task=Get-LegacyTaskIdentity $ReaderSid
            $processes=@(Get-ManagedProcesses $exe)
            $latest=Read-ManagedJson (Join-Path $root 'data/latest.json')
            $status=Read-ManagedJson (Join-Path $root 'data/status.json')
            $stamp=[DateTimeOffset]$latest.timestamp;$age=([DateTimeOffset]::UtcNow-$stamp).TotalSeconds
            if($task.enabled -and $task.state -eq 4 -and $processes.Count -eq 1 -and $processes[0].SessionId -eq 0 -and $latest.processId -eq $processes[0].ProcessId -and ($null -eq $status.processId -or $status.processId -eq $latest.processId) -and $status.state -eq 'running' -and $latest.sequence -eq $status.sequence -and $latest.timestamp -eq $status.timestamp -and $stamp -ge $NotBefore -and $age -ge -2 -and $age -le 25 -and $latest.quality -eq 'cpu_available' -and $latest.collectorVersion -ceq '0.1.0' -and $latest.schemaVersion -eq 1 -and $latest.startedAt -and $processes[0].CreationDate -and [math]::Abs(([DateTimeOffset]$processes[0].CreationDate-[DateTimeOffset]$latest.startedAt).TotalMilliseconds) -le 2 -and @($latest.sensors|Where-Object {$_.hardwareType -eq 'Cpu' -and $_.name -eq 'CPU Package' -and $_.type -eq 'Temperature' -and $_.status -eq 'reported' -and $null -ne $_.value -and $_.value -is [ValueType] -and [double]::IsFinite([double]$_.value)}).Count -gt 0){
                $owner=Invoke-CimMethod -InputObject $processes[0] -MethodName GetOwnerSid
                if($owner.ReturnValue -eq 0 -and $owner.Sid -eq 'S-1-5-18'){return $latest}
            }
        }catch{}
        Start-Sleep -Milliseconds 500
    }while($clock.Elapsed.TotalSeconds -lt $Seconds)
    throw 'Legacy identity-qualified fresh CPU telemetry not observed'
}
function Disable-VerifiedLegacyCollector([string]$ReaderSid,[string]$Fingerprint) {
    Assert-DeploymentAdministrator
    $legacy=Get-LegacyTaskIdentity $ReaderSid
    if($legacy.fingerprint -cne $Fingerprint -or -not $legacy.enabled){throw 'Legacy task changed before disable'}
    $legacy.task.Enabled=$false
    # Disabled task State alone is not proof of process absence.
    if($legacy.task.GetInstances(0).Count){$legacy.task.Stop(0)}
    Wait-VerifiedLegacyQuiescence $ReaderSid $Fingerprint
}
function Wait-VerifiedLegacyQuiescence([string]$ReaderSid,[string]$Fingerprint,[ValidateRange(1,30)][int]$Seconds=15) {
    $clock=[Diagnostics.Stopwatch]::StartNew()
    do{
        $now=Get-LegacyTaskIdentity $ReaderSid
        if($now.fingerprint -cne $Fingerprint -or $now.enabled){throw 'Legacy task changed during stop'}
        if(-not $now.task.GetInstances(0).Count){
            $absent=$false
            try{$absent=@(Get-CollectorProcesses).Count -eq 0}
            catch{if($_.Exception.Message -cne 'Collector process path unavailable; absence not established'){throw}}
            # A terminating process can temporarily lack an executable path.
            # Retry observation only; never infer absence from an unreadable path.
            if($absent){return}
        }
        Start-Sleep -Milliseconds 250
    }while($clock.Elapsed.TotalSeconds -lt $Seconds)
    throw 'Legacy collector quiescence not confirmed'
}
function Restore-VerifiedLegacyCollector([string]$ReaderSid,[string]$Fingerprint) {
    Assert-DeploymentAdministrator
    $root=Get-ProductionRoot
    Assert-ProtectedObject $root $ReaderSid $true
    # The supervisor must be absent or disabled and quiescent before legacy restart.
    $recovery=@(Find-RecoveryTask $root)
    if($recovery.Count -gt 1){throw 'Ambiguous managed supervisor'}
    if($recovery.Count -eq 1){
        $task=Assert-RecoveryTask $root $ReaderSid $true
        if($task.Enabled -or $task.GetInstances(0).Count){throw 'Managed supervisor still enabled or running'}
    }
    if(@(Find-QualificationTask $root).Count){throw 'Managed collector task still present'}
    $record=Read-RuntimeRecord $root $ReaderSid
    if($record -and $record.phase -ne 'stopped'){throw 'Managed running intent remains; restore refused'}
    Assert-StoreWorkerAbsent $root
    $legacy=Get-LegacyTaskIdentity $ReaderSid
    if($legacy.fingerprint -cne $Fingerprint){throw 'Legacy task changed; restore manually'}
    Assert-NoOtherCollectorLaunchers -AllowLegacy
    $workers=@(Get-CollectorProcesses)
    if(@($workers|Where-Object {$_.ExecutablePath -ine $legacy.exe}).Count -or $workers.Count -gt 1 -or (-not $legacy.enabled -and $workers.Count)){throw 'Other collector process exists; legacy restore refused'}
    $before=[DateTimeOffset]::UtcNow
    if(-not $legacy.enabled){$legacy.task.Enabled=$true}
    if($legacy.task.GetInstances(0).Count -eq 0){Start-ScheduledTask -TaskName 'PCDiagnostics-Collector' -TaskPath '\' -ErrorAction Stop}
    $sample=Get-LegacyFreshSample $ReaderSid $before
    if(@(Get-CollectorProcesses).Count -ne 1){throw 'Restored legacy is not the sole collector'}
    $sample
}

function Stop-ManagedProductionForRollback([string]$ReaderSid,[long]$Generation,[string]$Digest) {
    Assert-DeploymentAdministrator
    $root=Get-ProductionRoot
    Assert-ProtectedObject $root $ReaderSid $true
    $lock=Join-Path $root 'deployment.lock';Assert-ProtectedObject $lock $ReaderSid
    $lease=[IO.File]::Open($lock,'Open','ReadWrite','None')
    try{
        $state=Read-DeploymentState $root $ReaderSid
        if($state.generation -ne $Generation -or $state.active -cne $Digest){throw 'Managed rollback generation mismatch'}
        $null=Get-ManagedCollectorVersion $root $ReaderSid $Digest
        $recovery=@(Find-RecoveryTask $root)
        if($recovery.Count -gt 1){throw 'Ambiguous managed supervisor'}
        $record=Read-RuntimeRecord $root $ReaderSid
        if($record -and ($record.generation -ne $Generation -or ($record.digest -and $record.digest -cne $Digest))){throw 'Managed rollback record mismatch'}
        $tasks=@(Find-QualificationTask $root)
        if($tasks.Count -gt 1){throw 'Ambiguous managed collector task'}
        if($tasks.Count -eq 1){$null=Assert-QualificationTask $root $Digest $ReaderSid}
        if($recovery.Count -eq 1){Suspend-RecoveryTaskUnderLease $root $ReaderSid}
        Set-ManagedPhase $root $ReaderSid 'transitioning' $Generation $Digest $null 'stopped'
        if($tasks.Count -eq 1){Remove-ManagedWorker $root $ReaderSid $Digest}
        Assert-StoreWorkerAbsent $root
        Set-ManagedPhase $root $ReaderSid 'stopped' $Generation $Digest $null 'stopped'
    }finally{$lease.Dispose()}
}
