$ErrorActionPreference='Stop'
$schema=Join-Path (Split-Path $PSScriptRoot) 'schemas/diagnostic-v1.schema.json'
$source=Join-Path (Split-Path $PSScriptRoot) 'artifacts/cli/pcdiag.ps1'
$base=Join-Path (Split-Path $PSScriptRoot) 'artifacts/unified-cli-extended-tests'
if(Test-Path $base){throw 'Existing fixture; reconcile'}
New-Item -ItemType Directory $base|Out-Null
$code=[IO.File]::ReadAllText($source)
$marker='if($Worker){'
if(([regex]::Matches($code,[regex]::Escape($marker))).Count -ne 1){throw 'Fixture injection point changed'}
$body=@'
if($Worker){
    switch($Worker){
        'hardware' { '{"ok":true,"data":{"source":"Synthetic","timestamp":"2026-01-01T00:00:00Z","fresh":true,"storageFresh":true,"quality":"cpu_available","ageSeconds":0,"availableSensors":1,"count":1,"sensors":[{"hardware":"Synthetic","hardwareType":"Cpu","id":"/fixture/0","name":"CPU Package","type":"Temperature","value":42,"status":"reported"}]}}';exit 0 }
        'limits' {
            if($env:PCDIAG_EXTENDED_CASE -eq 'limit_observed'){'{"ok":true,"data":{"source":"Synthetic","timestamp":"2026-01-01T00:00:00Z","complete":true,"logicalProcessorsExpected":1,"logicalProcessorsObserved":1,"validLimitRows":1,"nonzeroFlagCount":1,"reducedLimitCount":1,"assessment":"windows_limit_observed","processors":[{"logicalProcessor":"0,0","flags":1,"limitPercent":80,"actualFrequencyMHz":2000,"performancePercent":80,"utilityPercent":100}],"firmwareLimitEvents":[],"firmwareLimitEventCount":0,"eventWindowHours":24,"errors":[]}}';exit 0}
            '{"ok":true,"data":{"source":"Synthetic","timestamp":"2026-01-01T00:00:00Z","complete":false,"logicalProcessorsExpected":1,"logicalProcessorsObserved":0,"validLimitRows":0,"nonzeroFlagCount":0,"reducedLimitCount":0,"assessment":"inconclusive","processors":[],"firmwareLimitEvents":[],"firmwareLimitEventCount":0,"eventWindowHours":24,"errors":["Synthetic missing limits"]}}';exit 0
        }
        'smart' {
            if($env:PCDIAG_EXTENDED_CASE -eq 'smart_unresolved'){'{"ok":true,"data":{"source":"Synthetic","timestamp":"2026-01-01T00:00:00Z","complete":false,"disks":[{"disk":0,"model":"Synthetic","health":{"criticalWarning":0,"temperatureC":40,"availableSparePercent":100,"spareThresholdPercent":10,"percentageUsed":5,"mediaErrors":"0","errorLogEntryCount":"42","powerOnHours":"100","unsafeShutdowns":"0"},"errorLog":{"coverage":"empty_despite_lifetime_errors","entries":[],"maxEntriesRequested":8,"populatedEntries":0},"errors":[]}]}}';exit 0}
            '{"ok":true,"data":{"source":"Synthetic","timestamp":"2026-01-01T00:00:00Z","complete":true,"disks":[{"disk":0,"model":"Synthetic","health":{"criticalWarning":1,"temperatureC":40,"availableSparePercent":100,"spareThresholdPercent":10,"percentageUsed":5,"mediaErrors":"2","errorLogEntryCount":"2","powerOnHours":"100","unsafeShutdowns":"0"},"errorLog":{"coverage":"bounded_entries_returned","entries":[{}],"maxEntriesRequested":8,"populatedEntries":1},"errors":[]}]}}';exit 0
        }
    }
'@
$fixture=Join-Path $base 'pcdiag-fixture.ps1'
[IO.File]::WriteAllText($fixture,$code.Replace($marker,$body))
$cases=@(
    @{name='limit_observed';mode='throttling';provider='limits';state='ok';exit=0;finding='windows_cpu_limit_observed'},
    @{name='limit_inconclusive';mode='throttling';provider='limits';state='partial';exit=2;finding=$null},
    @{name='smart_unresolved';mode='smart';provider='smart';state='partial';exit=2;finding='nvme_error_log_unresolved'},
    @{name='smart_warning';mode='smart';provider='smart';state='ok';exit=0;finding='nvme_health_warning'}
)
try{
    $results=@(foreach($c in $cases){
        $env:PCDIAG_EXTENDED_CASE=$c.name
        $raw=& $fixture $c.mode;$exit=$LASTEXITCODE;$schemaOk=[bool]($raw|Test-Json -SchemaFile $schema -ErrorAction Stop);$r=$raw|ConvertFrom-Json
        $state=$r.sections.($c.provider).state
        $findings=@($r.findings|ForEach-Object code)
        $found=if($c.finding){$findings -contains $c.finding}else{$findings.Count -eq 0}
        [pscustomobject]@{test=$c.name;pass=[bool]($schemaOk -and $exit -eq $c.exit -and $state -eq $c.state -and $found);state=$state;exit=$exit;findings=$findings}
    })
}finally{Remove-Item Env:PCDIAG_EXTENDED_CASE -ErrorAction SilentlyContinue}
# Check the actual unsigned 128-bit decoder against zero, 2^64 and 2^128-1.
$tokens=$null;$errors=$null
$ast=[System.Management.Automation.Language.Parser]::ParseFile($source,[ref]$tokens,[ref]$errors)
$fn=$ast.Find({param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'U128'},$true)
if($null -eq $fn){throw 'Decoder missing'}
. ([scriptblock]::Create($fn.Extent.Text))
$zero=[byte[]]::new(16);$high=[byte[]]::new(16);$high[8]=1;$max=[byte[]](0..15|ForEach-Object {255})
$results+= [pscustomobject]@{test='unsigned_128_bit';pass=((U128 $zero 0) -ceq '0' -and (U128 $high 0) -ceq '18446744073709551616' -and (U128 $max 0) -ceq '340282366920938463463374607431768211455')}
$results|ConvertTo-Json -Depth 5|Set-Content (Join-Path $base 'results.json') -Encoding utf8
$results|ConvertTo-Json -Depth 5 -Compress
if(@($results|Where-Object {-not $_.pass}).Count){exit 1}
exit 0
