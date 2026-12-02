# Opt-in ordinary-user integration: copied collector, no production data or elevation.
$ErrorActionPreference='Stop'
$repo=Split-Path $PSScriptRoot
$base=Join-Path $repo 'artifacts/collector-safety-integration'
if(Test-Path $base){throw 'Existing integration fixture; reconcile'}
New-Item -ItemType Directory $base|Out-Null
$results=[Collections.Generic.List[object]]::new()
function Check([string]$name,[bool]$pass){$results.Add([pscustomobject]@{test=$name;pass=$pass});if(-not $pass){Write-Host "FAIL $name"}}
function Fixture([string]$name){
    $path=Join-Path $base $name
    New-Item -ItemType Directory $path|Out-Null
    Get-ChildItem (Join-Path $repo 'artifacts/collector') -File|Copy-Item -Destination $path
    $path
}
function RunCollector([string]$path){
    $proc=Start-Process -FilePath (Join-Path $path 'PCDiagnostics.Collector.exe') -ArgumentList '--once' -WorkingDirectory $path -PassThru
    try{
        if(-not $proc.WaitForExit(20000)){$proc.Kill($true);[void]$proc.WaitForExit(3000);throw 'Isolated collector timed out'}
        $proc.ExitCode
    }finally{$proc.Dispose()}
}
$good=Fixture 'fresh'
$code=RunCollector $good
$snapshot=Get-Content (Join-Path $good 'data/latest.json') -Raw|ConvertFrom-Json -DateKind String
$status=Get-Content (Join-Path $good 'data/status.json') -Raw|ConvertFrom-Json -DateKind String
Check 'fresh_tree_and_lock_created' ($code -eq 0 -and (Test-Path (Join-Path $good 'data/collector.lock')) -and $snapshot.collectorVersion -eq '0.2.0-dev.3' -and $status.state -eq 'running' -and $status.processId -eq $snapshot.processId -and $null -ne $snapshot.deviceFailureCount)
$historyFile=Join-Path $good ('data/history/'+[DateTime]::UtcNow.ToString('yyyyMMdd')+'.jsonl')
$before=@(Get-Content $historyFile)
$tail='{"partial":'
[IO.File]::AppendAllText($historyFile,$tail,[Text.UTF8Encoding]::new($false))
$code=RunCollector $good
$after=@(Get-Content $historyFile)
$repaired=Get-Content (Join-Path $good 'data/status.json') -Raw|ConvertFrom-Json
Check 'isolated_collector_history_repair' ($code -eq 0 -and $repaired.historyWritten -and $repaired.historyTailDiscardedBytes -eq $tail.Length -and $after.Count -eq $before.Count+1 -and $after[0] -ceq $before[0] -and ($after[-1]|ConvertFrom-Json).sequence -eq 1)
$snapshot=Get-Content (Join-Path $good 'data/latest.json') -Raw|ConvertFrom-Json -DateKind String
$status=Get-Content (Join-Path $good 'data/status.json') -Raw|ConvertFrom-Json -DateKind String
$outside=Join-Path $base 'sentinel-target'
New-Item -ItemType Directory $outside|Out-Null
Set-Content (Join-Path $outside 'sentinel.txt') 'untouched' -NoNewline
$bad=Fixture 'data-junction'
$link=Join-Path $bad 'data'
New-Item -ItemType Junction -Path $link -Target $outside|Out-Null
try{
    $code=RunCollector $bad
    Check 'data_junction_rejected_before_creation' ($code -eq 1 -and @(Get-ChildItem $outside -Force).Count -eq 1 -and (Get-Content (Join-Path $outside 'sentinel.txt') -Raw) -eq 'untouched')
}finally{[IO.Directory]::Delete($link)}
$bad=Fixture 'history-junction'
New-Item -ItemType Directory (Join-Path $bad 'data')|Out-Null
$link=Join-Path $bad 'data/history'
New-Item -ItemType Junction -Path $link -Target $outside|Out-Null
try{
    $code=RunCollector $bad
    Check 'history_junction_rejected_before_lease' ($code -eq 1 -and -not (Test-Path (Join-Path $bad 'data/collector.lock')) -and @(Get-ChildItem $outside -Force).Count -eq 1)
}finally{[IO.Directory]::Delete($link)}
$bad=Fixture 'lock-hardlink'
New-Item -ItemType Directory (Join-Path $bad 'data')|Out-Null
$link=Join-Path $bad 'data/collector.lock'
New-Item -ItemType HardLink -Path $link -Target (Join-Path $outside 'sentinel.txt')|Out-Null
try{
    $code=RunCollector $bad
    Check 'lease_hardlink_rejected_without_target_mutation' ($code -eq 1 -and (Get-Content (Join-Path $outside 'sentinel.txt') -Raw) -eq 'untouched' -and -not (Test-Path (Join-Path $bad 'data/latest.json')))
}finally{[IO.File]::Delete($link)}
$bad=Fixture 'status-write-failure'
New-Item -ItemType Directory (Join-Path $bad 'data/status.json') -Force|Out-Null
$code=RunCollector $bad
$marker=Get-Content (Join-Path $bad 'data/failure.json') -Raw|ConvertFrom-Json
Check 'status_failure_publishes_separate_marker' ($code -eq 1 -and $marker.state -eq 'error' -and $marker.stage -eq 'status' -and (Test-Path (Join-Path $bad 'data/status.json') -PathType Container))
$bad=Fixture 'both_failure_writes_blocked'
New-Item -ItemType Directory (Join-Path $bad 'data/status.json'),(Join-Path $bad 'data/failure.json') -Force|Out-Null
$code=RunCollector $bad
Check 'both_failure_writes_blocked_nonzero_exit' ($code -eq 1 -and (Test-Path (Join-Path $bad 'data/status.json') -PathType Container) -and (Test-Path (Join-Path $bad 'data/failure.json') -PathType Container))
# Exercise both actual reader implementations against isolated snapshot/status fixtures.
$root=$good;$Mode='sensors';$HardwareType=''
. (Join-Path $repo 'src/cli/providers/hardware.ps1')
$reader=Join-Path $good 'fixture-reader.ps1'
$readerCode=[IO.File]::ReadAllText((Join-Path $repo 'src/collector/pcdiag.ps1'))
$needle='$root=Join-Path $env:ProgramFiles ''PCDiagnostics\data'''
if(-not $readerCode.Contains($needle)){throw 'Protected reader fixture path mismatch'}
[IO.File]::WriteAllText($reader,$readerCode.Replace($needle,'$root=Join-Path $PSScriptRoot ''data'''))
function SetPair([int]$sequence){
    $snapshot.timestamp=[DateTimeOffset]::UtcNow.ToString('o')
    $snapshot.sequence=$sequence
    $status.timestamp=$snapshot.timestamp;$status.sequence=$sequence;$status.state='running';$status.processId=$snapshot.processId
    $snapshot|ConvertTo-Json -Depth 20 -Compress|Set-Content (Join-Path $good 'data/latest.json') -Encoding utf8
    $status|ConvertTo-Json -Depth 10 -Compress|Set-Content (Join-Path $good 'data/status.json') -Encoding utf8
}
function ProtectedRead {
    $raw=& (Join-Path $PSHOME 'pwsh.exe') -NoProfile -File $reader -Mode sensors
    $code=$LASTEXITCODE
    [pscustomobject]@{exit=$code;data=($raw|ConvertFrom-Json)}
}
SetPair 1
$a=ProviderHardware;$b=ProtectedRead
Check 'both_readers_accept_matching_pair_without_marker' ($a.fresh -and $b.exit -eq 0 -and $b.data.fresh)
$failurePath=Join-Path $good 'data/failure.json'
[pscustomobject]@{timestamp=[DateTimeOffset]::UtcNow.ToString('o');state='error';stage='status';processId=$snapshot.processId;sequence=2;errorType='IOException';consecutiveFailures=1}|ConvertTo-Json -Compress|Set-Content $failurePath -Encoding utf8
$a=ProviderHardware;$b=ProtectedRead
Check 'both_readers_reject_newer_failure_marker' (-not $a.fresh -and $a.failureMarkerBlocksFreshness -and $b.exit -eq 2 -and -not $b.data.fresh)
Start-Sleep -Milliseconds 50
SetPair 3
$a=ProviderHardware;$b=ProtectedRead
Check 'both_readers_accept_new_success_after_failure' ($a.fresh -and -not $a.failureMarkerBlocksFreshness -and $b.exit -eq 0 -and $b.data.fresh)
$status.processId=$snapshot.processId+1
$status|ConvertTo-Json -Depth 10 -Compress|Set-Content (Join-Path $good 'data/status.json') -Encoding utf8
$a=ProviderHardware;$b=ProtectedRead
Check 'both_readers_reject_process_identity_mismatch' (-not $a.fresh -and $b.exit -eq 2 -and -not $b.data.fresh)
SetPair 4
Set-Content $failurePath 'not-json'
$threw=$false;try{$null=ProviderHardware}catch{$threw=$true}
$b=ProtectedRead
Check 'both_readers_fail_closed_on_invalid_marker' ($threw -and $b.exit -eq 1 -and -not $b.data.fresh)
$results.ToArray()|ConvertTo-Json -Depth 4|Set-Content (Join-Path $base 'results.json') -Encoding utf8
$results.ToArray()|ConvertTo-Json -Compress
if(@($results|Where-Object {-not $_.pass}).Count){exit 1}
exit 0
