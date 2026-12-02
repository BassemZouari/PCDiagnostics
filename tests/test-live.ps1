$ErrorActionPreference='Stop'
$schema=Join-Path (Split-Path $PSScriptRoot) 'schemas/diagnostic-v1.schema.json'
$src=Join-Path (Split-Path $PSScriptRoot) 'artifacts\cli\pcdiag.ps1'
$outDir=Join-Path (Split-Path $PSScriptRoot) 'artifacts\unified-cli-live-tests'
if(Test-Path $outDir){throw 'Existing test evidence; reconcile'}
New-Item -ItemType Directory $outDir|Out-Null
$cases=@(
    @{mode='status';expected=@('hardware','os')},
    @{mode='cpu';expected=@('hardware','os','limits')},
    @{mode='memory';expected=@('os','hardware','processes')},
    @{mode='gpu';expected=@('gpu','hardware')},
    @{mode='storage';expected=@('storage','hardware','smart')},
    @{mode='network';expected=@('network')},
    @{mode='processes';expected=@('processes')},
    @{mode='events';expected=@('events')},
    @{mode='sensors';expected=@('hardware')},
    @{mode='history';expected=@('history')},
    @{mode='throttling';expected=@('limits','hardware')},@{mode='smart';expected=@('smart','hardware')},@{mode='diagnose';expected=@('hardware','os','processes','gpu','storage','network','events','limits','smart')}
)
$results=@(foreach($c in $cases){
    $mode=$c.mode;$clock=[Diagnostics.Stopwatch]::StartNew()
    $raw=& $src $mode -Top 5 -Hours 1 -Minutes 10 -MaxSamples 100 -SampleSeconds 1
    $code=$LASTEXITCODE
    $schemaOk=[bool]($raw|Test-Json -SchemaFile $schema -ErrorAction Stop)
    $json=$raw|ConvertFrom-Json -DateKind String
    # Retain only concise qualification evidence, not detailed process names or logs.
    $actual=@($json.sections.PSObject.Properties.Name)
    $stateRows=@($json.sections.PSObject.Properties|ForEach-Object {[pscustomobject]@{name=$_.Name;state=$_.Value.state;ms=$_.Value.elapsedMs;error=$_.Value.error;providerErrors=$_.Value.data.errors}})
    $basic=($schemaOk -and $json.schemaVersion -eq 1 -and $json.mode -eq $mode -and $json.readOnly -eq $true -and @($actual|Where-Object {$_ -notin $c.expected}).Count -eq 0 -and $actual.Count -eq $c.expected.Count -and $code -in 0,2 -and @($stateRows|Where-Object state -in 'error','timeout','stale').Count -eq 0)
    $specific=$true
    if($actual -contains 'hardware'){$specific=$specific -and $json.sections.hardware.data.fresh -and $json.sections.hardware.data.count -gt 0}
    if($actual -contains 'os'){$specific=$specific -and $null -ne $json.sections.os.data.metrics.cpuPercent -and $json.sections.os.data.metrics.commitLimitBytes -gt 0}
    if($actual -contains 'processes'){$x=$json.sections.processes.data;$specific=$specific -and $x.observedProcessCount -gt 0 -and $x.cpuMeasuredCount -gt 0 -and $x.topCpu.Count -le 5 -and $x.topMemory.Count -le 5 -and @($x.topCpu|Where-Object pid -eq 0).Count -eq 0}
    if($actual -contains 'gpu'){$specific=$specific -and $json.sections.gpu.data.gpus.Count -gt 0 -and $json.sections.gpu.data.gpus[0].vramTotalMiB -gt 0}
    if($actual -contains 'storage'){$specific=$specific -and $json.sections.storage.data.disks.Count -gt 0 -and $json.sections.hardware.data.storageFresh}
    if($actual -contains 'network'){$specific=$specific -and $json.sections.network.data.adapters.Count -gt 0}
    if($actual -contains 'events'){$specific=$specific -and $json.sections.events.data.matchedWithinCap -ge 0}
    if($actual -contains 'history'){$specific=$specific -and $json.sections.history.data.history.returned -gt 0 -and $json.sections.history.data.history.returned -le 100 -and $json.sections.history.data.history.invalidLines -eq 0}
    if($actual -contains 'limits'){$l=$json.sections.limits.data;$specific=$specific -and $l.validLimitRows -eq $l.logicalProcessorsExpected -and $l.logicalProcessorsExpected -eq 20 -and $l.assessment -in 'windows_limit_observed','no_windows_limit_observed_in_sample'}
    if($actual -contains 'smart'){
        $v=$json.sections.smart.data;$specific=$specific -and $v.disks.Count -eq 2
        foreach($disk in $v.disks){
            $h=$disk.health;$sensor=@($json.sections.hardware.data.sensors|Where-Object {$_.hardware -eq $disk.model -and $_.name -eq 'Percentage Used' -and $_.status -eq 'reported'})
            $specific=$specific -and $null -ne $h -and $sensor.Count -eq 1 -and $sensor[0].value -eq $h.percentageUsed -and $h.mediaErrors -match '^\d+$' -and $h.errorLogEntryCount -match '^\d+$' -and $h.criticalWarning -ge 0 -and $disk.errors.Count -eq 0
            if($h.errorLogEntryCount -ne '0' -and $disk.errorLog.entries.Count -eq 0){$specific=$specific -and $json.sections.smart.state -eq 'partial' -and $disk.errorLog.coverage -eq 'empty_despite_lifetime_errors'}
        }
    }
    $r=[pscustomobject]@{mode=$mode;pass=[bool]($basic -and $specific);exitCode=$code;elapsedMs=$clock.ElapsedMilliseconds;providers=$stateRows}
    Write-Host ($r|ConvertTo-Json -Depth 8 -Compress)
    $r
})
$results|ConvertTo-Json -Depth 8|Set-Content (Join-Path $outDir 'results.json') -Encoding utf8
[pscustomobject]@{passed=@($results|Where-Object pass).Count;total=$results.Count}|ConvertTo-Json -Compress
if(@($results|Where-Object {-not $_.pass}).Count){exit 1}
exit 0
