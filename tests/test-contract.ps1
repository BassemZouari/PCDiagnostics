# Synthetic provider faults exercise exact orchestration code, not privileged telemetry files.
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
$schema=Join-Path $root 'schemas/diagnostic-v1.schema.json'
$source=Join-Path $root 'artifacts/cli/pcdiag.ps1'
$base=Join-Path $root 'artifacts/unified-cli-contract-tests'
if(Test-Path $base){throw 'Existing fixture; reconcile'}
New-Item -ItemType Directory $base|Out-Null
$code=[IO.File]::ReadAllText($source)
$marker='if($Worker){'
if(([regex]::Matches($code,[regex]::Escape($marker))).Count -ne 1){throw 'Fixture injection point changed'}
$fixtureBody=@'
if($Worker){
    [Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
    if($Worker -eq 'hardware'){
        $valid='{"ok":true,"data":{"source":"Synthetic","timestamp":"2026-01-01T00:00:00Z","fresh":true,"storageFresh":true,"quality":"cpu_available","ageSeconds":0,"availableSensors":1,"count":1,"sensors":[{"hardware":"Synthetic","hardwareType":"Cpu","id":"/fixture/0","name":"CPU Package","type":"Temperature","value":42,"status":"reported"}]}}'
        switch($env:PCDIAG_FIXTURE_CASE){
            'stale' {'{"ok":true,"data":{"source":"Synthetic","timestamp":"2026-01-01T00:00:00Z","fresh":false,"storageFresh":true,"quality":"cpu_available","ageSeconds":0,"availableSensors":1,"count":1,"sensors":[{"hardware":"Synthetic","hardwareType":"Cpu","id":"/fixture/0","name":"CPU Package","type":"Temperature","value":42,"status":"reported"}]}}';exit 0}
            'partial' {'{"ok":true,"data":{"source":"Synthetic","timestamp":"2026-01-01T00:00:00Z","fresh":true,"storageFresh":true,"quality":"partial","ageSeconds":0,"availableSensors":1,"count":1,"sensors":[{"hardware":"Synthetic","hardwareType":"Cpu","id":"/fixture/0","name":"CPU Package","type":"Temperature","value":42,"status":"reported"}]}}';exit 0}
            'timeout' {Start-Sleep -Seconds 30;exit 0}
            'malformed' {'not-json';exit 0}
            'bad_envelope' {'{"ok":true}';exit 0}
            'bad_contract' {'{"ok":true,"data":{"source":"Synthetic","timestamp":"2026-01-01T00:00:00Z","fresh":"true","storageFresh":true,"quality":"cpu_available","ageSeconds":0,"availableSensors":1,"count":1,"sensors":[{"hardware":"Synthetic","hardwareType":"Cpu","id":"/fixture/0","name":"CPU Package","type":"Temperature","value":42,"status":"reported"}]}}';exit 0}
            'bad_count' {'{"ok":true,"data":{"source":"Synthetic","timestamp":"2026-01-01T00:00:00Z","fresh":true,"storageFresh":true,"quality":"cpu_available","ageSeconds":0,"availableSensors":1,"count":2,"sensors":[{"hardware":"Synthetic","hardwareType":"Cpu","id":"/fixture/0","name":"CPU Package","type":"Temperature","value":42,"status":"reported"}]}}';exit 0}
            'array_envelope' {'[{"ok":true,"data":{"source":"Synthetic","timestamp":"2026-01-01T00:00:00Z","fresh":true,"storageFresh":true,"quality":"cpu_available","ageSeconds":0,"availableSensors":1,"count":1,"sensors":[{"hardware":"Synthetic","hardwareType":"Cpu","id":"/fixture/0","name":"CPU Package","type":"Temperature","value":42,"status":"reported"}]}}]';exit 0}
            'workererror' {'{"ok":false,"error":"synthetic"}';exit 1}
            'stdout_overflow' {[Console]::Out.Write('x'*32768);Start-Sleep -Seconds 30;exit 0}
            'stderr_overflow' {[Console]::Error.Write('x'*32768);Start-Sleep -Seconds 30;exit 0}
            'exact_stdout' {[Console]::Out.Write($valid.PadRight(8192));exit 0}
            'exact_stderr' {[Console]::Error.Write('x'*8192);$valid;exit 0}
            'unicode' {'{"ok":true,"data":{"source":"Prüfung","timestamp":"2026-01-01T00:00:00Z","fresh":true,"storageFresh":true,"quality":"cpu_available","ageSeconds":0,"availableSensors":1,"count":1,"sensors":[{"hardware":"Synthetic","hardwareType":"Cpu","id":"/fixture/0","name":"CPU Package","type":"Temperature","value":42,"status":"reported"}]}}';exit 0}
            'root_exit' {
                $child=Start-Process -FilePath (Join-Path $PSHOME 'pwsh.exe') -ArgumentList '-NoProfile','-NonInteractive','-Command','Start-Sleep -Seconds 30' -PassThru -WindowStyle Hidden -RedirectStandardOutput ($env:PCDIAG_FIXTURE_IDENTITIES+'.stdout') -RedirectStandardError ($env:PCDIAG_FIXTURE_IDENTITIES+'.stderr')
                $self=Get-Process -Id $PID
                @(@{pid=$PID;ticks=$self.StartTime.ToUniversalTime().Ticks},@{pid=$child.Id;ticks=$child.StartTime.ToUniversalTime().Ticks})|ConvertTo-Json -Compress|Set-Content -LiteralPath $env:PCDIAG_FIXTURE_IDENTITIES
                [Console]::Out.Write($valid);[Console]::Out.Flush();[Environment]::Exit(0)
            }
            'tree_timeout' {
                $child=Start-Process -FilePath (Join-Path $PSHOME 'pwsh.exe') -ArgumentList '-NoProfile','-NonInteractive','-Command','Start-Sleep -Seconds 30' -PassThru -WindowStyle Hidden
                $self=Get-Process -Id $PID
                @(@{pid=$PID;ticks=$self.StartTime.ToUniversalTime().Ticks},@{pid=$child.Id;ticks=$child.StartTime.ToUniversalTime().Ticks})|ConvertTo-Json -Compress|Set-Content -LiteralPath $env:PCDIAG_FIXTURE_IDENTITIES
                Start-Sleep -Seconds 30
                exit 0
            }
        }
        $valid;exit 0
    }
    '{"ok":true,"data":{"source":"Synthetic","timestamp":"2026-01-01T00:00:00Z","complete":true,"metrics":{"cpuPercent":null,"availableMiB":null,"committedBytes":null,"commitLimitBytes":null,"pagesInputPerSecond":null,"pagesOutputPerSecond":null,"diskBytesPerSecond":null},"totalVisibleMemoryMiB":null,"physicalMemoryUsedPercent":null,"commitUsedPercent":null,"errors":[]}}';exit 0
'@
$fixtureCode=$code.Replace($marker,$fixtureBody)
$oldLimit="if(`$name -eq 'history'){45}elseif(`$name -eq 'processes'){25}else{20}"
if(-not $fixtureCode.Contains($oldLimit) -or -not $fixtureCode.Contains('$stdoutLimit=20000000') -or -not $fixtureCode.Contains('$stderrLimit=65536')){throw 'Capture fixture point changed'}
$fixtureCode=$fixtureCode.Replace($oldLimit,'3').Replace('$stdoutLimit=20000000','$stdoutLimit=8192').Replace('$stderrLimit=65536','$stderrLimit=8192')
$fixture=Join-Path $base 'pcdiag-fixture.ps1'
[IO.File]::WriteAllText($fixture,$fixtureCode)
$cases=@(
    @{name='stale';mode='sensors';state='stale';exit=2},
    @{name='partial';mode='sensors';state='partial';exit=2},
    @{name='timeout';mode='status';state='timeout';exit=2},
    @{name='malformed';mode='sensors';state='error';exit=1},
    @{name='bad_envelope';mode='sensors';state='error';exit=1},
    @{name='bad_contract';mode='sensors';state='error';exit=1},
    @{name='bad_count';mode='sensors';state='error';exit=1},
    @{name='array_envelope';mode='sensors';state='error';exit=1},
    @{name='workererror';mode='status';state='error';exit=2},
    @{name='stdout_overflow';mode='status';state='error';exit=2;error='Provider stdout exceeded capture limit'},
    @{name='stderr_overflow';mode='status';state='error';exit=2;error='Provider stderr exceeded capture limit'},
    @{name='exact_stdout';mode='sensors';state='ok';exit=0},
    @{name='exact_stderr';mode='sensors';state='ok';exit=0},
    @{name='unicode';mode='sensors';state='ok';exit=0},
    @{name='tree_timeout';mode='status';state='timeout';exit=2},
    @{name='root_exit';mode='status';state='error';exit=2;error='Provider exited with active job members'}
)
$identityPath=Join-Path $base 'owned-processes.json'
$env:PCDIAG_FIXTURE_IDENTITIES=$identityPath
try{
    $results=@(foreach($c in $cases){
        if(Test-Path $identityPath){Remove-Item -LiteralPath $identityPath}
        $env:PCDIAG_FIXTURE_CASE=$c.name
        $clock=[Diagnostics.Stopwatch]::StartNew()
        $raw=& $fixture $c.mode
        $exit=$LASTEXITCODE
        $schemaOk=[bool]($raw|Test-Json -SchemaFile $schema -ErrorAction Stop)
        $j=$raw|ConvertFrom-Json
        $ok=$schemaOk -and $j.sections.hardware.state -eq $c.state -and $exit -eq $c.exit
        if($c.mode -eq 'status'){$ok=$ok -and $j.sections.os.state -eq 'ok'}
        if($c.error){$ok=$ok -and $j.sections.hardware.error -ceq $c.error}
        if($c.name -in 'timeout','stdout_overflow','stderr_overflow','tree_timeout'){$ok=$ok -and $clock.Elapsed.TotalSeconds -lt 12}
        if($c.name -eq 'unicode'){$ok=$ok -and $j.sections.hardware.data.source -ceq 'Prüfung'}
        if($c.name -in 'tree_timeout','root_exit'){
            $identities=@(Get-Content -LiteralPath $identityPath -Raw|ConvertFrom-Json)
            if($identities.Count -ne 2){throw 'Expected two owned process identities'}
            $stillRunning=@(foreach($identity in $identities){
                $proc=Get-Process -Id $identity.pid -ErrorAction SilentlyContinue
                if($proc -and $proc.StartTime.ToUniversalTime().Ticks -eq $identity.ticks){$proc}
            })
            $ok=$ok -and $stillRunning.Count -eq 0
            # Cleanup only the recorded fixture identities if the test failed.
            foreach($proc in $stillRunning){$proc.Kill($true);[void]$proc.WaitForExit(3000)}
        }
        [pscustomobject]@{test=$c.name;pass=[bool]$ok;state=$j.sections.hardware.state;exit=$exit;elapsedMs=$clock.ElapsedMilliseconds;error=$j.sections.hardware.error}
    })
}finally{
    Remove-Item Env:PCDIAG_FIXTURE_CASE -ErrorAction SilentlyContinue
    Remove-Item Env:PCDIAG_FIXTURE_IDENTITIES -ErrorAction SilentlyContinue
}
$bad=& (Join-Path $PSHOME 'pwsh.exe') -NoProfile -NonInteractive -File $source -Mode invalid 2>&1
$results+= [pscustomobject]@{test='invalid_arguments';pass=($LASTEXITCODE -ne 0);exit=$LASTEXITCODE}
$results|ConvertTo-Json -Depth 4|Set-Content (Join-Path $base 'results.json') -Encoding utf8
$results|ConvertTo-Json -Compress
if(@($results|Where-Object {-not $_.pass}).Count){exit 1}
exit 0
