#Requires -Version 7.5
# PCDiagnostics unified CLI. Standard user only; no privileged actions or network requests.
[CmdletBinding()]
param(
    [Parameter(Position=0)][ValidateSet('help','status','cpu','memory','gpu','storage','network','processes','events','sensors','history','diagnose','throttling','smart')][string]$Mode='status',
    [ValidateRange(1,10080)][int]$Minutes=60,
    [ValidateRange(1,2000)][int]$MaxSamples=360,
    [ValidateRange(1,100)][int]$Top=10,
    [ValidateRange(1,168)][int]$Hours=24,
    [ValidateSet('','Cpu','GpuNvidia','GpuIntel','GpuAmd','Memory','Storage','Battery')][string]$HardwareType='',
    [ValidateRange(1,10)][int]$SampleSeconds=2,
    [ValidateSet('','hardware','os','gpu','storage','network','processes','events','history','limits','smart')][string]$Worker='',
    [ValidateRange(0,300)][int]$DeadlineSeconds=0,
    [ValidateScript({-not [string]::IsNullOrWhiteSpace($_)})][string]$ManagedRoot='',
    [switch]$Supervised
)
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
$WarningPreference='SilentlyContinue'
$version='0.3.1'
$root='C:\Program Files\PCDiagnostics'
$script:CliEntryPath=$PSCommandPath
# BEGIN MODULES
. (Join-Path $PSScriptRoot 'providers/hardware.ps1')
. (Join-Path $PSScriptRoot 'providers/windows.ps1')
. (Join-Path $PSScriptRoot 'providers/gpu.ps1')
. (Join-Path $PSScriptRoot 'providers/processes.ps1')
. (Join-Path $PSScriptRoot 'providers/nvme.ps1')
. (Join-Path $PSScriptRoot 'job-process.ps1')
. (Join-Path $PSScriptRoot 'runtime.ps1')
. (Join-Path $PSScriptRoot 'deadline.ps1')
# END MODULES
if($ManagedRoot){
    # BEGIN MANAGED CONTRACT
    $repositoryRoot=Split-Path (Split-Path $PSScriptRoot)
    . (Join-Path $repositoryRoot 'scripts/managed-read-definitions.ps1')
    . ([scriptblock]::Create((Get-ManagedReadDefinitions $repositoryRoot)))
    # END MANAGED CONTRACT
}
if($Worker){
    [Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
    try{
        $result=InvokeProvider $Worker
        if($null -eq $result){throw 'Provider returned no result'}
        [pscustomobject]@{ok=$true;data=$result}|ConvertTo-Json -Depth 16 -Compress -EscapeHandling EscapeNonAscii
        exit 0
    }catch{
        [pscustomobject]@{ok=$false;error=$_.Exception.Message}|ConvertTo-Json -Compress
        exit 1
    }
}


$plan=switch($Mode){
    help {@()}
    status {@('hardware','os')}
    cpu {@('hardware','os','limits')}
    throttling {@('limits','hardware')}
    smart {@('smart','hardware')}
    memory {@('os','hardware','processes')}
    gpu {@('gpu','hardware')}
    storage {@('storage','hardware','smart')}
    network {@('network')}
    processes {@('processes')}
    events {@('events')}
    sensors {@('hardware')}
    history {@('history')}
    diagnose {@('hardware','os','processes','gpu','storage','network','events','limits','smart')}
}
if($Mode -eq 'help'){
    [pscustomobject]@{schemaVersion=1;version=$version;modes=@('status','cpu','memory','gpu','storage','network','processes','events','sensors','history','diagnose','throttling','smart');examples=@('pcdiag.ps1 status','pcdiag.ps1 sensors -HardwareType Cpu','pcdiag.ps1 processes -Top 15 -SampleSeconds 3','pcdiag.ps1 history -Minutes 60 -MaxSamples 360','pcdiag.ps1 status -ManagedRoot <protected managed root>');exitCodes=@{success=0;partialOrStale=2;noUsableProvider=1};readOnly=$true}|ConvertTo-Json -Depth 5 -Compress
    exit 0
}
if(-not $Supervised){Invoke-ReportWithDeadline -providers @($plan)}
$started=[DateTimeOffset]::UtcNow
$sections=[ordered]@{}
foreach($name in $plan){$sections[$name]=RunProvider $name}
$findings=[Collections.Generic.List[object]]::new()
if($sections.Contains('hardware') -and $sections.hardware.data -and -not $sections.hardware.data.fresh){$findings.Add([pscustomobject]@{code='stale_hardware';severity='warning';message='Hardware snapshot is stale; do not use it as live evidence.'})}
if($sections.Contains('os') -and $sections.os.data){
    $os=$sections.os.data
    if($null -ne $os.commitUsedPercent -and $os.commitUsedPercent -ge 90){$findings.Add([pscustomobject]@{code='high_commit';severity='warning';message='Commit usage >=90% of limit; inspect paging and process allocations.'})}
    if($null -ne $os.physicalMemoryUsedPercent -and $os.physicalMemoryUsedPercent -ge 90){$findings.Add([pscustomobject]@{code='low_available_ram';severity='warning';message='Available physical memory <=10%; inspect memory pressure and paging.'})}
}
if($sections.Contains('hardware') -and $sections.hardware.data.fresh){
    $cpu=@($sections.hardware.data.sensors|Where-Object {$_.hardwareType -eq 'Cpu' -and $_.name -eq 'CPU Package' -and $_.type -eq 'Temperature' -and $_.status -eq 'reported'})
    if($cpu.Count -and $cpu[0].value -ge 90){$findings.Add([pscustomobject]@{code='high_cpu_temperature';severity='warning';message='CPU package >=90 C at last sample. High temperature is not proof of thermal throttling.'})}
}
if($sections.Contains('limits') -and $sections.limits.data.assessment -eq 'windows_limit_observed'){$findings.Add([pscustomobject]@{code='windows_cpu_limit_observed';severity='warning';message='Windows reports a processor performance constraint; raw flags do not identify a verified hardware cause.'})}
if($sections.Contains('smart') -and $sections.smart.data){foreach($disk in $sections.smart.data.disks){if($disk.health -and ($disk.health.criticalWarning -ne 0 -or $disk.health.mediaErrors -ne '0')){$findings.Add([pscustomobject]@{code='nvme_health_warning';severity='warning';message='NVMe critical warning or lifetime unrecovered media errors reported; inspect SMART section.'})};if($disk.errorLog.coverage -eq 'empty_despite_lifetime_errors'){$findings.Add([pscustomobject]@{code='nvme_error_log_unresolved';severity='info';message='Nonzero lifetime NVMe error-log count but no populated entries in bounded response; cause unresolved.'})}}}
$states=@($sections.Values|ForEach-Object state)
$exitCode=if(@($states|Where-Object {$_ -in 'ok','partial','stale'}).Count -eq 0){1}elseif(@($states|Where-Object {$_ -ne 'ok'}).Count){2}else{0}
$reportJson=[pscustomobject]@{schemaVersion=1;version=$version;mode=$Mode;startedAt=$started.ToString('o');completedAt=[DateTimeOffset]::UtcNow.ToString('o');state=if($exitCode -eq 0){'ok'}elseif($exitCode -eq 2){'partial'}else{'error'};readOnly=$true;sections=$sections;findings=$findings.ToArray();limitations=@('Measurements are not simultaneous. Windows performance-limit counters are not direct Intel thermal/power throttling status. Snapshot values alone cannot establish cause.','Provider timeouts or permission failures are reported per section; no elevation or corrective action attempted.')}|ConvertTo-Json -Depth 18 -Compress -EscapeHandling EscapeNonAscii
'PCDIAG-REPORT-V1:' + $reportJson + ':PCDIAG-END-V1:' + $exitCode
exit $exitCode
