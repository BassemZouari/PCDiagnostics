# Ordinary-user synthetic lifecycle contracts. No elevation, real scheduled tasks,
# or hardware process manipulation. Real verified archives and fixture file I/O.
param([Parameter(Mandatory)][string]$Archive1,[Parameter(Mandatory)][string]$Digest1,
      [Parameter(Mandatory)][string]$Archive2,[Parameter(Mandatory)][string]$Digest2)
$ErrorActionPreference='Stop'
$repo=Split-Path $PSScriptRoot
foreach($file in 'release-contract.ps1','deployment-store.ps1','managed-runtime.ps1','managed-reader.ps1','managed-handoff.ps1','retire-payload.ps1'){
    . (Join-Path $repo ('scripts/'+$file))
}
if(([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){throw 'Synthetic contracts require ordinary user'}
$base=Join-Path $repo ('artifacts/lifecycle-contract-'+[guid]::NewGuid().ToString('N'))
$script:fixtureRoot=Join-Path $base 'PCDiagnostics-Deployment-Qualification-0123456789ab'
$Root=$script:fixtureRoot
$ReaderSid='fixture-only'
$script:mockTask=$null
$script:mockProcesses=@()
$script:startCount=0
$script:removeCount=0
# Override external privilege, task and hardware dependencies ONLY inside this
# ordinary-user test process. Reject every root/path outside our new fixture.
function Assert-DeploymentRootName([string]$Root){
    if([IO.Path]::GetFullPath($Root) -cne $script:fixtureRoot){throw 'Not a synthetic fixture root'}
    $script:fixtureRoot
}
function Assert-DeploymentAdministrator {
    if(([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){throw 'Unexpected elevated test'}
}
function Assert-ProtectedObject([string]$Path,[string]$ReaderSid,[bool]$RootObject=$false){
    $full=[IO.Path]::GetFullPath($Path)
    if($full -cne $script:fixtureRoot -and -not $full.StartsWith($script:fixtureRoot+'\',[StringComparison]::Ordinal)){throw 'Outside synthetic fixture'}
    $item=Get-Item -LiteralPath $full -Force -ErrorAction Stop
    if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Reparse point rejected'}
    if(-not $item.PSIsContainer -and $item.LinkType -eq 'HardLink'){throw 'Hard-linked file rejected'}
    # ACL/owner assertions are deliberately mocked; this does not qualify them.
}
function Get-ScheduledTask {
    [CmdletBinding()]param([string]$TaskPath,[string]$TaskName)
    if($TaskPath -ne '\'){throw 'Unexpected synthetic task path'}
    if($script:mockTask -and (-not $TaskName -or $TaskName -ceq $script:mockTask.TaskName)){$script:mockTask}
}
function Get-CimInstance {
    [CmdletBinding()]param([string]$ClassName,[string]$Filter)
    if($ClassName -ne 'Win32_Process'){throw 'Unexpected synthetic CIM class'}
    if($Filter -ceq "Name='PCDiagnostics.Collector.exe'"){$script:mockProcesses;return}
    if($Filter -cmatch '^ProcessId=([0-9]+)$'){
        $id=[long]$Matches[1];$script:mockProcesses|Where-Object ProcessId -eq $id;return
    }
    throw 'Unexpected synthetic CIM filter'
}
function Assert-QualificationTask([string]$Root,[string]$Digest,[string]$ReaderSid){
    $null=Assert-DeploymentRootName $Root
    if(-not $script:mockTask -or $script:mockTask.Actions.Execute -cne (Get-ManagedCollectorPath $Root $Digest)){throw 'Unexpected synthetic task identity'}
    $script:mockTask
}
function Start-ManagedWorker([string]$Root,[string]$ReaderSid,[string]$Digest){
    $null=Assert-DeploymentRootName $Root
    $null=Get-ManagedCollectorVersion $Root $ReaderSid $Digest
    if($script:mockTask -or $script:mockProcesses.Count){throw 'Synthetic worker not quiescent'}
    $script:startCount++
    $id=100000+$script:startCount
    $time=[DateTimeOffset]::UtcNow
    $stamp=$time.ToString('o')
    $exe=Get-ManagedCollectorPath $Root $Digest
    $script:mockTask=[pscustomobject]@{TaskName=(Get-QualificationTaskName $Root);Actions=[pscustomobject]@{Execute=$exe};State='Running'}
    $script:mockProcesses=@([pscustomobject]@{Name='PCDiagnostics.Collector.exe';ExecutablePath=$exe;ProcessId=$id;SessionId=0;CreationDate=$time})
    $latest=[ordered]@{schemaVersion=1;deploymentDigest=$Digest;processId=$id;startedAt=$stamp;timestamp=$stamp;sequence=1;quality='cpu_available';sensors=@()}
    $status=[ordered]@{deploymentDigest=$Digest;processId=$id;timestamp=$stamp;sequence=1;state='running'}
    $data=Join-Path $Root 'data'
    [IO.Directory]::CreateDirectory((Join-Path $data 'history'))|Out-Null
    [IO.File]::WriteAllText((Join-Path $data 'latest.json'),($latest|ConvertTo-Json -Compress))
    [IO.File]::WriteAllText((Join-Path $data 'status.json'),($status|ConvertTo-Json -Compress))
    [IO.File]::AppendAllText((Join-Path $data 'history/fixture.jsonl'),(($latest|ConvertTo-Json -Compress)+[char]10))
    [pscustomobject]$latest
}
function Remove-ManagedWorker([string]$Root,[string]$ReaderSid,[string]$Digest){
    $null=Assert-DeploymentRootName $Root
    if($script:mockTask){$null=Assert-QualificationTask $Root $Digest $ReaderSid}
    $exe=Get-ManagedCollectorPath $Root $Digest
    if(@($script:mockProcesses|Where-Object {$_.ExecutablePath -cne $exe}).Count){throw 'Unexpected synthetic process'}
    $script:mockTask=$null;$script:mockProcesses=@();$script:removeCount++
}
$checks=[Collections.Generic.List[object]]::new()
function Check([string]$Name,[bool]$Pass){
    $checks.Add([pscustomobject]@{test=$Name;pass=$Pass})
    if(-not $Pass){throw ('Acceptance failed: '+$Name)}
}
function Reject([string]$Name,[scriptblock]$Operation,[string]$Reason){
    try{$null=& $Operation}catch{Check $Name ($_.Exception.Message -like ('*'+$Reason+'*'));return}
    Check $Name $false
}
function Tx([string]$Action,[long]$Gen){Invoke-ManagedHandoff -Root $Root -ReaderSid $ReaderSid -Action $Action -ExpectedGeneration $Gen}
function Retire([long]$Gen,[switch]$Interrupt){Remove-VerifiedInactivePayload -Root $Root -ReaderSid $ReaderSid -ExpectedGeneration $Gen -Archive $Archive2 -Digest $Digest2 -SimulateInterruptionAfterMove:$Interrupt}
function Preserved {
    $paths=@((Join-Path $Root 'state.json'),(Join-Path $Root 'runtime.json'))+@(Get-ChildItem (Join-Path $Root 'data') -File -Recurse|ForEach-Object FullName)
    @($paths|Sort-Object|ForEach-Object {"$_="+(Get-FileHash -LiteralPath $_).Hash})
}
[IO.Directory]::CreateDirectory((Join-Path $Root 'payloads'))|Out-Null
Write-DeploymentFile (Join-Path $Root 'deployment.lock') ([byte[]]::new(0))
Write-DeploymentFile (Join-Path $Root 'state.json') ([Text.Encoding]::UTF8.GetBytes('{"schemaVersion":1,"generation":0,"active":null,"previous":null}'))
try{
    $null=Invoke-DeploymentTransaction -Root $Root -ReaderSid $ReaderSid -Action Install -ExpectedGeneration 0 -Archive $Archive1 -Digest $Digest1
    $state=Invoke-DeploymentTransaction -Root $Root -ReaderSid $ReaderSid -Action Install -ExpectedGeneration 1 -Archive $Archive2 -Digest $Digest2
    Check 'two_payloads_verified' ($state.generation -eq 2 -and $state.active -ceq $Digest2)
    Check 'offline_reconcile_no_start' (-not (Tx Reconcile 2).fresh -and $script:startCount -eq 0)
    # Model the staged stable store with an enabled legacy collector outside it.
    & {
        function Assert-ProductionStartAllowed {param($Root,$ReaderSid) throw 'Legacy collector task must be disabled'}
        $script:mockProcesses=@([pscustomobject]@{ExecutablePath='C:\Program Files\PCDiagnostics\PCDiagnostics.Collector.exe'})
        Check 'offline_with_legacy_worker_reconciles_without_start' (-not (Tx Reconcile 2).fresh -and $script:startCount -eq 0)
        Set-ManagedPhase $Root $ReaderSid 'stopped' 2 $Digest2 $null 'stopped'
        $before=Get-FileHash (Join-Path $Root 'runtime.json')
        Check 'stopped_with_legacy_worker_reconciles_without_start' (-not (Tx Reconcile 2).fresh -and $script:startCount -eq 0)
        Reject 'legacy_guard_blocks_explicit_start' {Tx Start 2} 'Legacy collector task must be disabled'
        Check 'rejected_start_preserves_stopped_record' ((Get-FileHash (Join-Path $Root 'runtime.json')).Hash -ceq $before.Hash)
        $script:mockProcesses=@()
    }
    $script:mockProcesses=@([pscustomobject]@{ExecutablePath=(Get-ManagedCollectorPath $Root $Digest2)})
    Reject 'offline_orphan_rejected' {Tx Reconcile 2} 'Collector process absence not established'
    $script:mockProcesses=@([pscustomobject]@{ExecutablePath=$null})
    Reject 'unknown_path_not_absence' {Tx Reconcile 2} 'Collector process path unavailable'
    $script:mockProcesses=@()
    $first=Tx Start 2
    Check 'first_worker_fresh' ($first.fresh -and $script:startCount -eq 1)
    Check 'healthy_reconcile_noop' ((Tx Reconcile 2).processId -eq $first.processId -and $script:startCount -eq 1)
    Reject 'active_retirement_refused' {Retire 2} 'fully inactive store'
    $latestPath=Join-Path $Root 'data/latest.json';$statusPath=Join-Path $Root 'data/status.json'
    $originalLatest=[IO.File]::ReadAllBytes($latestPath);$originalStatus=[IO.File]::ReadAllBytes($statusPath)
    try{
        $latest=Read-ManagedJson $latestPath;$status=Read-ManagedJson $statusPath
        $latest.timestamp=[DateTimeOffset]::UtcNow.AddMinutes(-2).ToString('o');$status.timestamp=$latest.timestamp
        [IO.File]::WriteAllText($latestPath,($latest|ConvertTo-Json -Compress));[IO.File]::WriteAllText($statusPath,($status|ConvertTo-Json -Compress))
        Check 'stale_live_worker_not_replaced' (-not (Tx Reconcile 2).fresh -and $script:startCount -eq 1 -and $script:removeCount -eq 0)
    }finally{[IO.File]::WriteAllBytes($latestPath,$originalLatest);[IO.File]::WriteAllBytes($statusPath,$originalStatus)}
    $script:mockProcesses=@()
    Check 'running_task_absent_process_not_replaced' (-not (Tx Reconcile 2).fresh -and $script:startCount -eq 1)
    $script:mockTask.State='Ready'
    $restored=Tx Reconcile 2
    Check 'ready_task_absent_worker_recovered' ($restored.fresh -and $restored.processId -ne $first.processId -and $script:startCount -eq 2)
    Check 'recovery_preserves_generation' ((Read-DeploymentState $Root $ReaderSid).generation -eq 2)
    $runtimePath=Join-Path $Root 'runtime.json';$oldRuntime=[IO.File]::ReadAllBytes($runtimePath)
    try{
        $bad=Read-RuntimeRecord $Root $ReaderSid;$bad.phase='transitioning';$bad.intent='invalid'
        [IO.File]::WriteAllText($runtimePath,($bad|ConvertTo-Json -Compress))
        Reject 'invalid_runtime_intent_rejected' {Tx Reconcile 2} 'Invalid runtime record'
        Check 'invalid_intent_never_starts' ($script:startCount -eq 2)
    }finally{[IO.File]::WriteAllBytes($runtimePath,$oldRuntime)}
    Set-ManagedPhase $Root $ReaderSid 'transitioning' 2 $Digest2 $null 'stopped'
    Check 'interrupted_stop_intent_preserved' (-not (Tx Reconcile 2).fresh -and -not $script:mockTask -and $script:startCount -eq 2)
    $script:mockProcesses=@([pscustomobject]@{ExecutablePath=(Get-ManagedCollectorPath $Root $Digest2)})
    Reject 'stopped_orphan_rejected' {Tx Reconcile 2} 'Collector process absence not established'
    $script:mockProcesses=@()
    Check 'stopped_noop' (-not (Tx Reconcile 2).fresh -and $script:startCount -eq 2)
    $state=Invoke-DeploymentTransaction -Root $Root -ReaderSid $ReaderSid -Action Uninstall -ExpectedGeneration 2
    Check 'inactive_noop' ($state.generation -eq 3 -and -not (Tx Reconcile 3).fresh -and $script:startCount -eq 2)
    $before=Preserved
    Reject 'generation_conflict' {Retire 2} 'Deployment generation conflict'
    Reject 'noncanonical_digest' {Remove-VerifiedInactivePayload -Root $Root -ReaderSid $ReaderSid -ExpectedGeneration 3 -Archive $Archive2 -Digest $Digest2.ToLowerInvariant()} 'Invalid generation digest'
    Reject 'interrupted_move' {Retire 3 -Interrupt} 'Injected interruption'
    $source=Join-Path $Root ('payloads/'+$Digest2);$retired=Join-Path $Root ('payloads/.retired-'+$Digest2)
    Check 'retired_path_isolated' (-not (Test-Path -LiteralPath $source) -and (Test-Path -LiteralPath $retired))
    Reject 'install_during_retirement_refused' {Invoke-DeploymentTransaction -Root $Root -ReaderSid $ReaderSid -Action Install -ExpectedGeneration 3 -Archive $Archive2 -Digest $Digest2} 'Incomplete retirement'
    $sentinel=Join-Path $retired 'unknown.txt'
    try{Write-DeploymentFile $sentinel ([byte[]]@(1));Reject 'unknown_file_refused' {Retire 3} 'Unexpected retired content';Check 'unknown_and_known_files_untouched' ((Test-Path -LiteralPath $sentinel) -and (Test-Path -LiteralPath (Join-Path $retired 'collector/PCDiagnostics.Collector.exe')))}
    finally{[IO.File]::Delete($sentinel)}
    $probe=Join-Path $retired 'cli/pcdiag.ps1';$saved=[IO.File]::ReadAllBytes($probe)
    try{[IO.File]::WriteAllBytes($probe,[byte[]]@(1));Reject 'tampered_file_refused' {Retire 3} 'Retired content integrity mismatch';Check 'tamper_preserves_other_files' (Test-Path -LiteralPath (Join-Path $retired 'collector/PCDiagnostics.Collector.exe'))}
    finally{[IO.File]::WriteAllBytes($probe,$saved)}
    $link=Join-Path $retired 'unexpected-junction'
    New-Item -ItemType Junction -Path $link -Target (Join-Path $Root 'data')|Out-Null
    try{Reject 'junction_refused' {Retire 3} 'Reparse point rejected';Check 'junction_target_untouched' (@(Compare-Object $before (Preserved) -CaseSensitive).Count -eq 0)}
    finally{[IO.Directory]::Delete($link,$false)}
    [IO.File]::Delete($probe)
    $result=Retire 3
    Check 'partial_removal_resumed' ($result.removed -and -not $result.alreadyAbsent -and -not (Test-Path -LiteralPath $retired) -and -not (Test-Path -LiteralPath $source))
    Check 'retirement_idempotent' ((Retire 3).alreadyAbsent)
    $null=Assert-InstalledPayload $Root $ReaderSid $Digest1
    Check 'other_payload_preserved' $true
    Check 'all_telemetry_and_control_bytes_preserved' (@(Compare-Object $before (Preserved) -CaseSensitive).Count -eq 0)
    $checks.ToArray()|ConvertTo-Json -Depth 4|Set-Content (Join-Path $base 'results.json') -Encoding utf8
    $checks.ToArray()|ConvertTo-Json -Compress
}catch{
    $checks.ToArray()|ConvertTo-Json -Depth 4|Set-Content (Join-Path $base 'results.json') -Encoding utf8
    throw
}
