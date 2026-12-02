# Synthetic provider faults exercise exact orchestration code, not privileged telemetry files.
$ErrorActionPreference='Stop'
$schema=Join-Path (Split-Path $PSScriptRoot) 'schemas/diagnostic-v1.schema.json'
$source=Join-Path (Split-Path $PSScriptRoot) 'artifacts\cli\pcdiag.ps1'
$base=Join-Path (Split-Path $PSScriptRoot) 'artifacts\unified-cli-contract-tests'
if(Test-Path $base){throw 'Existing fixture; reconcile'}
New-Item -ItemType Directory $base|Out-Null
$code=[IO.File]::ReadAllText($source)
$marker='if($Worker){'
if(([regex]::Matches($code,[regex]::Escape($marker))).Count -ne 1){throw 'Fixture injection point changed'}
$fixtureBody=@'
if($Worker){
    switch($env:PCDIAG_FIXTURE_CASE){
        'stale' {
            if($Worker -eq 'hardware'){ '{"ok":true,"data":{"fresh":false,"quality":"cpu_available","availableSensors":1,"sensors":[]}}';exit 0 }
        }
        'partial' {
            if($Worker -eq 'hardware'){ '{"ok":true,"data":{"fresh":true,"quality":"partial","availableSensors":1,"sensors":[]}}';exit 0 }
        }
        'timeout' {if($Worker -eq 'hardware'){Start-Sleep -Seconds 30;exit 0}}
        'malformed' {if($Worker -eq 'hardware'){'not-json';exit 0}}
        'bad_envelope' {if($Worker -eq 'hardware'){'{"ok":true}';exit 0}}
        'bad_contract' {if($Worker -eq 'hardware'){'{"ok":true,"data":{"fresh":"true","quality":"cpu_available","availableSensors":1}}';exit 0}}
        'workererror' {if($Worker -eq 'hardware'){'{"ok":false,"error":"synthetic"}';exit 1}}
    }
    '{"ok":true,"data":{"complete":true,"metrics":{}}}';exit 0
'@
$fixtureCode=$code.Replace($marker,$fixtureBody)
$oldLimit="if(`$name -eq 'history'){45}elseif(`$name -eq 'processes'){25}else{20}"
if(-not $fixtureCode.Contains($oldLimit)){throw 'Timeout fixture point changed'}
$fixtureCode=$fixtureCode.Replace($oldLimit,'2')
$fixture=Join-Path $base 'pcdiag-fixture.ps1'
[IO.File]::WriteAllText($fixture,$fixtureCode)
$cases=@(
    @{name='stale';mode='sensors';state='stale';exit=2},
    @{name='partial';mode='sensors';state='partial';exit=2},
    @{name='timeout';mode='status';state='timeout';exit=2},
    @{name='malformed';mode='sensors';state='error';exit=1},
    @{name='bad_envelope';mode='sensors';state='error';exit=1},
    @{name='bad_contract';mode='sensors';state='error';exit=1},
    @{name='workererror';mode='status';state='error';exit=2}
)
$results=@(foreach($c in $cases){
    $env:PCDIAG_FIXTURE_CASE=$c.name
    $clock=[Diagnostics.Stopwatch]::StartNew()
    $raw=& $fixture $c.mode
    $exit=$LASTEXITCODE
    $schemaOk=[bool]($raw|Test-Json -SchemaFile $schema -ErrorAction Stop)
    $j=$raw|ConvertFrom-Json
    $ok=$schemaOk -and $j.sections.hardware.state -eq $c.state -and $exit -eq $c.exit
    if($c.mode -eq 'status'){$ok=$ok -and $j.sections.os.state -eq 'ok'}
    if($c.name -eq 'timeout'){$ok=$ok -and $clock.Elapsed.TotalSeconds -lt 12}
    [pscustomobject]@{test=$c.name;pass=[bool]$ok;state=$j.sections.hardware.state;exit=$exit;elapsedMs=$clock.ElapsedMilliseconds}
})
Remove-Item Env:PCDIAG_FIXTURE_CASE -ErrorAction SilentlyContinue
$bad=& (Join-Path $PSHOME 'pwsh.exe') -NoProfile -NonInteractive -File $source -Mode invalid 2>&1
$results+= [pscustomobject]@{test='invalid_arguments';pass=($LASTEXITCODE -ne 0);exit=$LASTEXITCODE}
$results|ConvertTo-Json -Depth 4|Set-Content (Join-Path $base 'results.json') -Encoding utf8
$results|ConvertTo-Json -Compress
if(@($results|Where-Object {-not $_.pass}).Count){exit 1}
exit 0
