# Ordinary-user integration fixtures; all terminations use owned process handles or exact identities.
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
$base=Join-Path $root 'artifacts/job-lifecycle-tests'
if(Test-Path $base){throw 'Existing fixture; reconcile'}
New-Item -ItemType Directory $base|Out-Null
. (Join-Path $root 'src/cli/job-process.ps1')
Initialize-JobProcess
$pwsh=Join-Path $PSHOME 'pwsh.exe'
$fixture=Join-Path $root 'artifacts/unified-cli-contract-tests/pcdiag-fixture.ps1'
if(-not (Test-Path $fixture)){throw 'Run contract fixture first'}
$code=[IO.File]::ReadAllText($fixture)
if(-not $code.Contains('$limit=3')){throw 'Expected test deadline'}
$parentFixture=Join-Path $base 'parent fixture.ps1'
[IO.File]::WriteAllText($parentFixture,$code.Replace('$limit=3','$limit=30'))
$identityPath=Join-Path $base 'worker-identities.json'
$results=[Collections.Generic.List[object]]::new()
function Check([string]$name,[bool]$pass){$results.Add([pscustomobject]@{test=$name;pass=$pass})}
function Alive($identity){
    $p=Get-Process -Id $identity.pid -ErrorAction SilentlyContinue
    if(-not $p){return $false}
    try{return (-not $p.HasExited -and $p.StartTime.ToUniversalTime().Ticks -eq $identity.ticks)}catch{return $false}finally{$p.Dispose()}
}
function StartOwned([string[]]$arguments){
    $psi=[Diagnostics.ProcessStartInfo]::new()
    $psi.FileName=$pwsh;$psi.UseShellExecute=$false;$psi.CreateNoWindow=$true
    foreach($arg in $arguments){[void]$psi.ArgumentList.Add($arg)}
    [Diagnostics.Process]::Start($psi)
}
$parent=$null;$sibling=$null;$identities=@()
try{
    $env:PCDIAG_FIXTURE_CASE='tree_timeout'
    $env:PCDIAG_FIXTURE_IDENTITIES=$identityPath
    $sibling=StartOwned @('-NoProfile','-NonInteractive','-Command','Start-Sleep -Seconds 30')
    $parent=StartOwned @('-NoProfile','-NonInteractive','-File',$parentFixture,'sensors')
    $clock=[Diagnostics.Stopwatch]::StartNew()
    while($clock.Elapsed.TotalSeconds -lt 12){
        if($parent.HasExited){throw 'Fixture parent exited before failure injection'}
        if(Test-Path $identityPath){
            try{$identities=@(Get-Content $identityPath -Raw|ConvertFrom-Json);if($identities.Count -eq 2){break}}catch{}
        }
        Start-Sleep -Milliseconds 100
    }
    if($identities.Count -ne 2){throw 'Worker and child identities unavailable'}
    $bothAlive=@($identities|Where-Object {Alive $_}).Count -eq 2
    Check 'worker_and_descendant_live_before_parent_death' $bothAlive
    if(-not $bothAlive){throw 'Fixture did not establish live process tree'}
    $parent.Kill($false)
    if(-not $parent.WaitForExit(3000)){throw 'Fixture parent termination failed'}
    $clock.Restart()
    do{
        $survivors=@($identities|Where-Object {Alive $_})
        if(-not $survivors.Count){break}
        Start-Sleep -Milliseconds 50
    }while($clock.ElapsedMilliseconds -lt 5000)
    Check 'abrupt_parent_death_kills_worker_and_descendant' ($survivors.Count -eq 0)
    Check 'unrelated_sibling_survives' (-not $sibling.HasExited)
}finally{
    # No tree kill of parent: the acceptance criterion is kernel job close, not test cleanup.
    if($parent){if(-not $parent.HasExited){$parent.Kill($false);[void]$parent.WaitForExit(3000)};$parent.Dispose()}
    foreach($identity in $identities){
        if(Alive $identity){
            $proc=Get-Process -Id $identity.pid -ErrorAction SilentlyContinue
            if($proc -and $proc.StartTime.ToUniversalTime().Ticks -eq $identity.ticks){$proc.Kill($false);[void]$proc.WaitForExit(3000);$proc.Dispose()}
        }
    }
    if($sibling){if(-not $sibling.HasExited){$sibling.Kill($false);[void]$sibling.WaitForExit(3000)};$sibling.Dispose()}
    Remove-Item Env:PCDIAG_FIXTURE_CASE -ErrorAction SilentlyContinue
    Remove-Item Env:PCDIAG_FIXTURE_IDENTITIES -ErrorAction SilentlyContinue
}
# Nested job: the outer job owns an actual CLI parent, which creates its own provider job.
$nested=$null
try{
    $env:PCDIAG_FIXTURE_CASE='unicode'
    $nested=[PcDiag.JobProcess]::Start($pwsh,[string[]]@('-NoProfile','-NonInteractive','-File',$parentFixture,'sensors'))
    $outTask=$nested.StandardOutput.ReadToEndAsync()
    $errTask=$nested.StandardError.ReadToEndAsync()
    $clock=[Diagnostics.Stopwatch]::StartNew()
    while(-not $nested.HasExited -and $clock.ElapsedMilliseconds -lt 15000){Start-Sleep -Milliseconds 50}
    if(-not $nested.HasExited){throw 'Nested job fixture deadline exceeded'}
    if(-not [Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($outTask,$errTask),3000)){throw 'Nested fixture streams did not close'}
    $j=$outTask.Result|ConvertFrom-Json
    Check 'nested_job_execution' ($nested.ExitCode -eq 0 -and $j.sections.hardware.state -eq 'ok' -and $nested.ActiveProcesses -eq 0)
}finally{
    if($nested){try{[void]$nested.StopAndVerify(3000)}finally{$nested.Dispose()}}
    Remove-Item Env:PCDIAG_FIXTURE_CASE -ErrorAction SilentlyContinue
}
$failed=$false;$unexpected=$null
try{$unexpected=[PcDiag.JobProcess]::Start((Join-Path $base 'absent.exe'),[string[]]@())}catch{$failed=$true}
finally{if($unexpected){try{[void]$unexpected.StopAndVerify(3000)}finally{$unexpected.Dispose()}}}
Check 'native_launch_failure_fails_closed' $failed
$results.ToArray()|ConvertTo-Json -Depth 4|Set-Content (Join-Path $base 'results.json') -Encoding utf8
$results.ToArray()|ConvertTo-Json -Compress
if(@($results|Where-Object {-not $_.pass}).Count){exit 1}
exit 0
