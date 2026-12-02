# Qualification-only protected periodic reconciliation. No production task routing.
# Requires release-contract, deployment-store, managed-runtime, managed-reader and managed-handoff.
function Get-RecoveryTaskName([string]$Root) {
    (Get-QualificationTaskName $Root).Replace('PCDiagnostics-Qualification-','PCDiagnostics-Recovery-')
}
function Assert-RecoveryEngine([string]$Engine) {
    $base=[Environment]::GetFolderPath('ProgramFiles')
    $prefix=[IO.Path]::Combine($base,'WindowsApps')+'\'
    if($Engine -cnotmatch ('^'+[regex]::Escape($prefix)+'Microsoft\.PowerShell_[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+_x64__8wekyb3d8bbwe\\pwsh\.exe$')){throw 'Unsupported recovery interpreter path'}
    $trusted=@('S-1-5-18','S-1-5-32-544','S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
    $writeMask=[long]0x000D0156
    foreach($path in $Engine,(Split-Path $Engine),(Split-Path (Split-Path $Engine)),$base){
        $item=Get-Item -LiteralPath $path -Force -ErrorAction Stop
        if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Recovery interpreter reparse point'}
        $acl=Get-Acl -LiteralPath $path
        if($acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin $trusted){throw 'Untrusted recovery interpreter owner'}
        foreach($ace in $acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])){
            if($ace.AccessControlType -eq 'Allow' -and ($ace.PropagationFlags -band [Security.AccessControl.PropagationFlags]::InheritOnly) -eq 0 -and $ace.IdentityReference.Value -notin $trusted -and ([long]$ace.FileSystemRights -band $writeMask)){throw 'Untrusted recovery interpreter write rights'}
        }
    }
    $sig=Get-AuthenticodeSignature -FilePath $Engine
    if($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch '^CN=Microsoft Corporation,'){throw 'Recovery interpreter signature invalid'}
}
function Find-RecoveryTask([string]$Root) {
    $name=Get-RecoveryTaskName $Root
    @(Get-ScheduledTask -TaskPath '\' -ErrorAction Stop|Where-Object TaskName -ceq $name)
}
function Assert-RecoveryTask([string]$Root,[string]$ReaderSid,[bool]$AllowDisabled=$false) {
    $config=Read-RecoveryConfiguration $Root $ReaderSid
    if(-not $config){throw 'Missing supervisor configuration'}
    $name=Get-RecoveryTaskName $Root
    $svc=New-Object -ComObject 'Schedule.Service';$svc.Connect()
    $registered=$svc.GetFolder('\').GetTask($name)
    $d=$registered.Definition;$settings=$d.Settings
    $expected='-NoLogo -NoProfile -NonInteractive -File "'+(Join-Path $Root 'supervisor.ps1')+'"'
    if($d.Actions.Count -ne 1 -or $d.Actions.Item(1).Type -ne 0 -or $d.Actions.Item(1).Path -cne $config.engine -or $d.Actions.Item(1).Arguments -cne $expected -or $d.Actions.Item(1).WorkingDirectory -cne $Root -or $d.Principal.UserId -notin 'SYSTEM','S-1-5-18','NT AUTHORITY\SYSTEM' -or $d.Principal.LogonType -ne 5 -or $d.Principal.RunLevel -ne 1 -or (-not $AllowDisabled -and -not $registered.Enabled) -or -not $settings.AllowDemandStart -or $settings.DisallowStartIfOnBatteries -or $settings.StopIfGoingOnBatteries -or $settings.RestartCount -ne 0 -or $settings.StartWhenAvailable -or $settings.ExecutionTimeLimit -ne 'PT3M' -or $settings.MultipleInstances -ne 2 -or $settings.RunOnlyIfIdle -or $settings.RunOnlyIfNetworkAvailable){throw 'Unexpected supervisor task settings'}
    if($d.Triggers.Count -ne 2){throw 'Unexpected supervisor trigger count'}
    $boot=$d.Triggers.Item(1);$period=$d.Triggers.Item(2)
    if($boot.Type -ne 8 -or -not $boot.Enabled -or $boot.Delay -ne 'PT20S' -or $boot.StartBoundary -or $boot.EndBoundary -or $boot.Repetition.Interval -or $period.Type -ne 1 -or -not $period.Enabled -or $period.StartBoundary -cne $config.startBoundary -or $period.EndBoundary -or $period.Repetition.Interval -ne 'PT1M' -or $period.Repetition.Duration -or $period.Repetition.StopAtDurationEnd -or $period.RandomDelay){throw 'Unexpected supervisor trigger settings'}
    $sd=[Security.AccessControl.RawSecurityDescriptor]::new($registered.GetSecurityDescriptor(7))
    if($sd.Owner.Value -ne 'S-1-5-32-544' -or -not ($sd.ControlFlags -band [Security.AccessControl.ControlFlags]::DiscretionaryAclProtected) -or $sd.DiscretionaryAcl.Count -ne 3){throw 'Unexpected supervisor task owner or ACL'}
    foreach($sid in 'S-1-5-32-544','S-1-5-18',$ReaderSid){
        $ace=@($sd.DiscretionaryAcl|Where-Object {$_.SecurityIdentifier.Value -eq $sid})
        $mask=if($sid -eq $ReaderSid){1179785}else{2032127}
        if($ace.Count -ne 1 -or $ace[0].AceType.ToString() -ne 'AccessAllowed' -or $ace[0].AceFlags.ToString() -ne 'None' -or $ace[0].AccessMask -ne $mask){throw 'Unexpected supervisor task rights'}
    }
    $registered
}
function Install-ProtectedRecoverySupervisor {
    param([string]$Root,[string]$ReaderSid,[long]$ExpectedGeneration,[string]$Engine,[string]$Bundle,[string]$BundleDigest)
    Assert-DeploymentAdministrator
    $Root=Assert-DeploymentRootName $Root
    Assert-ProtectedObject $Root $ReaderSid $true
    Assert-Digest $BundleDigest
    Assert-RecoveryEngine $Engine
    $lock=Join-Path $Root 'deployment.lock'
    Assert-ProtectedObject $lock $ReaderSid
    $lease=[IO.File]::Open($lock,'Open','ReadWrite','None')
    try{
        $state=Read-DeploymentState $Root $ReaderSid
        $record=Read-RuntimeRecord $Root $ReaderSid
        if($state.generation -ne $ExpectedGeneration -or -not $state.active -or ($record -and $record.phase -ne 'stopped')){throw 'Supervisor installation requires a quiescent installed generation'}
        $null=Get-ManagedCollectorVersion $Root $ReaderSid $state.active
        if(@(Find-QualificationTask $Root).Count -or @(Find-RecoveryTask $Root).Count){throw 'Existing qualification or supervisor task'}
        Assert-StoreWorkerAbsent $Root
        foreach($n in 'supervisor.ps1','supervisor.json'){if(Test-Path -LiteralPath (Join-Path $Root $n)){throw 'Existing supervisor files; reconcile manually'}}
        $s=[IO.File]::Open($Bundle,'Open','Read','Read')
        try{
            if($s.Length -lt 1 -or $s.Length -gt 512KB){throw 'Supervisor bundle size invalid'}
            $bytes=[byte[]]::new([int]$s.Length);$s.ReadExactly($bytes)
        }finally{$s.Dispose()}
        if([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) -cne $BundleDigest){throw 'Supervisor bundle digest mismatch'}
        Write-DeploymentFile (Join-Path $Root 'supervisor.ps1') $bytes
        Assert-ProtectedObject (Join-Path $Root 'supervisor.ps1') $ReaderSid
        $statusPath=Join-Path $Root 'supervisor-status.json'
        if(Test-Path -LiteralPath $statusPath){
            Assert-ProtectedObject $statusPath $ReaderSid
            if((Get-Item -LiteralPath $statusPath).Length -gt 4096){throw 'Retained supervisor status too large'}
            $prior=Read-ManagedJson $statusPath
            if($prior.schemaVersion -ne 1 -or $prior.installationId -cnotmatch '^[0-9a-f]{32}$'){throw 'Unrecognized retained supervisor status'}
        }
        $config=[ordered]@{schemaVersion=1;engine=$Engine;bundleSha256=$BundleDigest;installationId=[guid]::NewGuid().ToString('N');startBoundary=(Get-Date).AddSeconds(30).ToString('s')}
        Write-DeploymentFile (Join-Path $Root 'supervisor.json') ([Text.UTF8Encoding]::new($false).GetBytes(($config|ConvertTo-Json -Compress)))
        $null=Read-RecoveryConfiguration $Root $ReaderSid
        $svc=New-Object -ComObject 'Schedule.Service';$svc.Connect()
        $d=$svc.NewTask(0)
        $d.RegistrationInfo.Description='PCDiagnostics isolated periodic recovery qualification'
        $d.Principal.UserId='SYSTEM';$d.Principal.LogonType=5;$d.Principal.RunLevel=1
        $d.Settings.Enabled=$false;$d.Settings.AllowDemandStart=$true
        $d.Settings.DisallowStartIfOnBatteries=$false;$d.Settings.StopIfGoingOnBatteries=$false
        $d.Settings.ExecutionTimeLimit='PT3M';$d.Settings.MultipleInstances=2;$d.Settings.StartWhenAvailable=$false
        $d.Settings.RunOnlyIfIdle=$false;$d.Settings.RunOnlyIfNetworkAvailable=$false
        $boot=$d.Triggers.Create(8);$boot.Enabled=$true;$boot.Delay='PT20S'
        $period=$d.Triggers.Create(1);$period.Enabled=$true
        $period.StartBoundary=$config.startBoundary
        $period.Repetition.Interval='PT1M'
        $action=$d.Actions.Create(0);$action.Path=$Engine
        $action.Arguments='-NoLogo -NoProfile -NonInteractive -File "'+(Join-Path $Root 'supervisor.ps1')+'"'
        $action.WorkingDirectory=$Root
        $sddl="O:BAG:BAD:PAI(A;;FA;;;SY)(A;;FA;;;BA)(A;;FR;;;$ReaderSid)"
        $null=$svc.GetFolder('\').RegisterTaskDefinition((Get-RecoveryTaskName $Root),$d,0x12,'SYSTEM',$null,5,$sddl)
        $registered=Assert-RecoveryTask $Root $ReaderSid $true
        $registered.Enabled=$true
        $null=Assert-RecoveryTask $Root $ReaderSid
    }finally{$lease.Dispose()}
}
function Suspend-RecoveryTaskUnderLease([string]$Root,[string]$ReaderSid) {
    $task=Assert-RecoveryTask $Root $ReaderSid $true
    $task.Enabled=$false
    if($task.GetInstances(0).Count){$task.Stop(0)}
    $clock=[Diagnostics.Stopwatch]::StartNew()
    do{Start-Sleep -Milliseconds 250;$task=Assert-RecoveryTask $Root $ReaderSid $true}while($task.GetInstances(0).Count -and $clock.Elapsed.TotalSeconds -lt 10)
    if($task.GetInstances(0).Count -or $task.Enabled){throw 'Supervisor quiescence unconfirmed'}
}
function Remove-ProtectedRecoverySupervisor([string]$Root,[string]$ReaderSid) {
    # Caller must stop the worker first. No config removal while a worker is alive.
    Assert-DeploymentAdministrator
    $Root=Assert-DeploymentRootName $Root
    Assert-ProtectedObject $Root $ReaderSid $true
    $lock=Join-Path $Root 'deployment.lock';Assert-ProtectedObject $lock $ReaderSid
    $lease=[IO.File]::Open($lock,'Open','ReadWrite','None')
    try{
        $record=Read-RuntimeRecord $Root $ReaderSid
        if(($record -and $record.phase -ne 'stopped') -or @(Find-QualificationTask $Root).Count){throw 'Stop managed worker before removing supervisor'}
        Assert-StoreWorkerAbsent $Root
        $tasks=@(Find-RecoveryTask $Root)
        if($tasks.Count -ne 1){throw 'Expected one verified supervisor task'}
        Suspend-RecoveryTaskUnderLease $Root $ReaderSid
        $svc=New-Object -ComObject 'Schedule.Service';$svc.Connect()
        $svc.GetFolder('\').DeleteTask((Get-RecoveryTaskName $Root),0)
        if(@(Find-RecoveryTask $Root).Count){throw 'Supervisor removal unconfirmed'}
        foreach($n in 'supervisor.json','supervisor.ps1'){
            $path=Join-Path $Root $n;Assert-ProtectedObject $path $ReaderSid
            [IO.File]::Delete($path)
        }
    }finally{$lease.Dispose()}
}
function Invoke-RecoveryTick([string]$Root,[string]$ReaderSid) {
    $ErrorActionPreference='Stop'
    $Root=Assert-DeploymentRootName $Root
    Assert-ProtectedObject $Root $ReaderSid $true
    if([Security.Principal.WindowsIdentity]::GetCurrent().User.Value -ne 'S-1-5-18'){throw 'Supervisor requires SYSTEM'}
    $config=Read-RecoveryConfiguration $Root $ReaderSid
    if(-not $config -or (Join-Path $PSHOME 'pwsh.exe') -cne $config.engine){throw 'Supervisor interpreter mismatch'}
    $null=Assert-RecoveryTask $Root $ReaderSid
    $exitCode=1;$outcome='error';$generation=$null;$pidValue=$null;$errorType=$null
    try{
        $state=Read-DeploymentState $Root $ReaderSid;$generation=$state.generation
        $result=Invoke-ManagedHandoff -Root $Root -ReaderSid $ReaderSid -Action Reconcile -ExpectedGeneration $generation
        $pidValue=$result.processId
        $record=Read-RuntimeRecord $Root $ReaderSid
        if($result.fresh){$exitCode=0;$outcome='fresh'}
        elseif(-not $record -or $record.phase -eq 'stopped'){$exitCode=0;$outcome='inactive'}
        else{$exitCode=2;$outcome='not_fresh'}
    }catch{$errorType=$_.Exception.GetBaseException().GetType().Name}
    $status=[ordered]@{schemaVersion=1;installationId=$config.installationId;bundleSha256=$config.bundleSha256;timestamp=[DateTimeOffset]::UtcNow.ToString('o');generation=$generation;outcome=$outcome;processId=$pidValue;supervisorPid=$PID;exitCode=$exitCode;errorType=$errorType}
    $path=Join-Path $Root 'supervisor-status.json'
    if(Test-Path -LiteralPath $path){Assert-ProtectedObject $path $ReaderSid}
    $temp=Join-Path $Root ('supervisor-status-'+[guid]::NewGuid().ToString('N')+'.tmp')
    Write-DeploymentFile $temp ([Text.UTF8Encoding]::new($false).GetBytes(($status|ConvertTo-Json -Compress)))
    Assert-ProtectedObject $temp $ReaderSid
    [IO.File]::Move($temp,$path,$true)
    $exitCode
}
