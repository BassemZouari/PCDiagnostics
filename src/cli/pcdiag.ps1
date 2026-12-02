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
    [ValidateSet('','hardware','os','gpu','storage','network','processes','events','history','limits','smart')][string]$Worker=''
)
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
$WarningPreference='SilentlyContinue'
$version='0.2.0'
$root='C:\Program Files\PCDiagnostics'
function ReadJson([string]$Path) {
    $stream=[IO.File]::Open($Path,[IO.FileMode]::Open,[IO.FileAccess]::Read,([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    try{$reader=[IO.StreamReader]::new($stream);try{return $reader.ReadToEnd()|ConvertFrom-Json -DateKind String}finally{$reader.Dispose()}}finally{$stream.Dispose()}
}
function ProviderHardware {
    $latest=ReadJson (Join-Path $root 'data\latest.json')
    $status=ReadJson (Join-Path $root 'data\status.json')
    for($i=0;$i -lt 3 -and ($latest.sequence -ne $status.sequence -or $latest.timestamp -ne $status.timestamp) -and $status.state -eq 'running';$i++){
        Start-Sleep -Milliseconds 50
        $latest=ReadJson (Join-Path $root 'data\latest.json')
        $status=ReadJson (Join-Path $root 'data\status.json')
    }
    $now=[DateTimeOffset]::UtcNow
    $age=($now-[DateTimeOffset]$latest.timestamp).TotalSeconds
    $storageAge=if($latest.storageUpdatedAt){($now-[DateTimeOffset]$latest.storageUpdatedAt).TotalSeconds}else{$null}
    $fresh=$age -ge -2 -and $age -le 35 -and $status.state -eq 'running' -and $latest.sequence -eq $status.sequence -and $latest.timestamp -eq $status.timestamp
    $storageFresh=$fresh -and $null -ne $storageAge -and $storageAge -ge -2 -and $storageAge -le 95
    $rows=@($latest.sensors)
    if($HardwareType){$rows=@($rows|Where-Object hardwareType -eq $HardwareType)}
    if($Mode -in 'status','diagnose'){
        $rows=@($rows|Where-Object {($_.hardwareType -eq 'Cpu' -and $_.name -in 'CPU Package','Core Max','Core Average','CPU Total') -or ($_.hardwareType -like 'Gpu*' -and ($_.type -in 'Temperature','Power' -or $_.name -eq 'GPU Core')) -or ($_.hardwareType -eq 'Storage' -and $_.name -in 'Life','Composite Temperature','Percentage Used','Available Spare') -or ($_.hardwareType -eq 'Battery' -and $_.type -in 'Level','Energy') -or ($_.hardwareType -eq 'Memory' -and $_.type -eq 'Load')})
    }elseif($Mode -in 'cpu','throttling'){$rows=@($rows|Where-Object hardwareType -eq 'Cpu')}
    elseif($Mode -eq 'gpu'){$rows=@($rows|Where-Object hardwareType -like 'Gpu*')}
    elseif($Mode -eq 'memory'){$rows=@($rows|Where-Object hardwareType -eq 'Memory')}
    elseif($Mode -in 'storage','smart'){$rows=@($rows|Where-Object hardwareType -eq 'Storage')}
    [pscustomobject]@{
        source='protected LibreHardwareMonitor/PawnIO collector';fresh=$fresh;ageSeconds=[math]::Round($age,2);timestamp=$latest.timestamp
        quality=$latest.quality;collectorState=$status.state;sequence=$latest.sequence;collectorPid=$latest.processId
        storageFresh=$storageFresh;storageUpdatedAt=$latest.storageUpdatedAt;storageAgeSeconds=$storageAge
        historyWritten=$status.historyWritten;collectorWorkingSetMiB=$latest.workingSetMiB
        availableSensors=@($rows|Where-Object status -eq 'reported').Count;count=$rows.Count;sensors=$rows
        explicitThrottleFlags='direct Intel hardware flags not qualified; see throttling mode for OS limits';fanSpeed='not qualified'
    }
}
function ProviderOs {
    $counters=[ordered]@{
        cpuPercent='\Processor(_Total)\% Processor Time'
        availableMiB='\Memory\Available MBytes'
        committedBytes='\Memory\Committed Bytes'
        commitLimitBytes='\Memory\Commit Limit'
        pagesInputPerSecond='\Memory\Pages Input/sec'
        pagesOutputPerSecond='\Memory\Pages Output/sec'
        diskBytesPerSecond='\PhysicalDisk(_Total)\Disk Bytes/sec'
    }
    $metrics=[ordered]@{}
    $errors=[Collections.Generic.List[object]]::new()
    foreach($key in $counters.Keys){$metrics[$key]=$null}
    try {
        $raw=Get-Counter -Counter @($counters.Values) -MaxSamples 1 -ErrorAction Stop
        foreach($key in $counters.Keys){
            $row=@($raw.CounterSamples|Where-Object {$_.Path.EndsWith($counters[$key],[StringComparison]::OrdinalIgnoreCase)}|Select-Object -First 1)
            if($row.Count -and $row[0].Status -in 0,1 -and [double]::IsFinite($row[0].CookedValue)){$metrics[$key]=[math]::Round($row[0].CookedValue,3)}
            else{$errors.Add("Counter unavailable: $key")}
        }
    }catch{$errors.Add('Performance counters: '+$_.Exception.Message)}
    $os=$null;$cpu=$null
    try{$os=Get-CimInstance Win32_OperatingSystem -OperationTimeoutSec 5 |Select-Object Caption,Version,TotalVisibleMemorySize,FreePhysicalMemory,LastBootUpTime}catch{$errors.Add('OS inventory: '+$_.Exception.Message)}
    try{$cpu=@(Get-CimInstance Win32_Processor -OperationTimeoutSec 5|Select-Object Name,NumberOfCores,NumberOfLogicalProcessors,MaxClockSpeed)}catch{$errors.Add('CPU inventory: '+$_.Exception.Message)}
    $totalMiB=if($os){[math]::Round($os.TotalVisibleMemorySize/1024,2)}else{$null}
    $usedPercent=if($totalMiB -gt 0 -and $null -ne $metrics.availableMiB){[math]::Round(100*(1-$metrics.availableMiB/$totalMiB),2)}else{$null}
    $commitPercent=if($metrics.commitLimitBytes -gt 0 -and $null -ne $metrics.committedBytes){[math]::Round(100*$metrics.committedBytes/$metrics.commitLimitBytes,2)}else{$null}
    [pscustomobject]@{source='Windows PDH and CIM';timestamp=[DateTimeOffset]::UtcNow.ToString('o');metrics=$metrics;totalVisibleMemoryMiB=$totalMiB;physicalMemoryUsedPercent=$usedPercent;commitUsedPercent=$commitPercent;os=$os;cpu=$cpu;errors=$errors.ToArray();complete=($errors.Count -eq 0)}
}
function NumberOrNull([string]$s) {
    $n=0.0
    if([double]::TryParse($s.Trim(),[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$n) -and [double]::IsFinite($n)){return $n}
    return $null
}
function ProviderGpu {
    $exe=Join-Path $env:SystemRoot 'System32\nvidia-smi.exe'
    if(-not (Test-Path -LiteralPath $exe -PathType Leaf)){throw 'NVIDIA SMI not present at verified path'}
    $output=@(& $exe '--query-gpu=index,name,driver_version,temperature.gpu,utilization.gpu,memory.used,memory.total,power.draw,clocks.current.graphics,clocks.current.memory' '--format=csv,noheader,nounits' 2>$null)
    if($LASTEXITCODE -ne 0){throw "NVIDIA SMI exit $LASTEXITCODE"}
    $names=@('index','name','driverVersion','temperatureC','utilizationPercent','vramUsedMiB','vramTotalMiB','powerWatts','graphicsClockMHz','memoryClockMHz')
    $rows=@($output|ConvertFrom-Csv -Header $names|ForEach-Object{
        if($null -eq (NumberOrNull $_.index) -or [string]::IsNullOrWhiteSpace($_.name) -or [string]::IsNullOrWhiteSpace($_.driverVersion)){throw 'Unexpected NVIDIA CSV row'}
        $r=[ordered]@{name=$_.name.Trim();driverVersion=$_.driverVersion.Trim()}
        foreach($key in $names|Where-Object {$_ -notin 'name','driverVersion'}){$r[$key]=NumberOrNull $_.$key}
        [pscustomobject]$r
    })
    if(-not $rows.Count){throw 'No GPU rows returned'}
    [pscustomobject]@{source='NVIDIA SMI';timestamp=[DateTimeOffset]::UtcNow.ToString('o');gpus=$rows;unsupportedValuesAreNull=$true;complete=$true}
}
function ProviderStorage {
    $errors=[Collections.Generic.List[object]]::new()
    $disks=@();$volumes=@();$reliability=@()
    try{$disks=@(Get-PhysicalDisk|Select-Object FriendlyName,MediaType,HealthStatus,OperationalStatus,Size)}catch{$errors.Add('Physical disks: '+$_.Exception.Message)}
    try{$volumes=@(Get-Volume|Where-Object DriveLetter|Select-Object DriveLetter,FileSystem,HealthStatus,Size,SizeRemaining)}catch{$errors.Add('Volumes: '+$_.Exception.Message)}
    try{$reliability=@(Get-PhysicalDisk|Get-StorageReliabilityCounter -ErrorAction Stop|Select-Object DeviceId,Temperature,Wear,PowerOnHours,ReadErrorsTotal,WriteErrorsTotal)}catch{$errors.Add('Native reliability counters: '+$_.Exception.Message)}
    [pscustomobject]@{source='Windows Storage CIM';timestamp=[DateTimeOffset]::UtcNow.ToString('o');disks=$disks;volumes=$volumes;nativeReliability=$reliability;errors=$errors.ToArray();complete=($errors.Count -eq 0);note='Collector NVMe health is separate; full SMART error logs not qualified. Disk/volume identifiers are not inferred from model names.'}
}
function ProviderNetwork {
    $errors=[Collections.Generic.List[object]]::new()
    $adapters=@();$statistics=@()
    try{$adapters=@(Get-NetAdapter|Select-Object Name,Status,LinkSpeed,InterfaceDescription,ifIndex)}catch{$errors.Add('Adapters: '+$_.Exception.Message)}
    try{$statistics=@(Get-NetAdapterStatistics|Select-Object Name,ReceivedBytes,SentBytes,ReceivedDiscardedPackets,OutboundDiscardedPackets,ReceivedPacketErrors,OutboundPacketErrors)}catch{$errors.Add('Adapter statistics: '+$_.Exception.Message)}
    [pscustomobject]@{source='Windows NetAdapter';timestamp=[DateTimeOffset]::UtcNow.ToString('o');adapters=$adapters;statistics=$statistics;errors=$errors.ToArray();complete=($errors.Count -eq 0);note='Byte and error counters are cumulative, not throughput rates; no remote endpoints or packet contents collected.'}
}
function ProcessSnapshot {
    $result=@{}
    foreach($p in Get-Process | Where-Object Id -ne 0){
        try{
            $start=$null;$cpu=$null
            try{$start=$p.StartTime.ToUniversalTime().Ticks;$cpu=$p.TotalProcessorTime.TotalMilliseconds}catch{}
            $result[[int]$p.Id]=[pscustomobject]@{id=$p.Id;name=$p.ProcessName;startTicks=$start;cpuMs=$cpu;workingSetMiB=[math]::Round($p.WorkingSet64/1MB,2);privateMiB=[math]::Round($p.PrivateMemorySize64/1MB,2)}
        }catch{}
        finally{$p.Dispose()}
    }
    return $result
}
function ProviderProcesses {
    $clock=[Diagnostics.Stopwatch]::StartNew()
    $first=ProcessSnapshot
    $t1=$clock.Elapsed.TotalMilliseconds
    Start-Sleep -Seconds $SampleSeconds
    $second=ProcessSnapshot
    $elapsed=$clock.Elapsed.TotalMilliseconds-$t1
    $logical=[Environment]::ProcessorCount
    $rows=@(foreach($row in $second.Values){
        $old=$first[$row.id]
        $pct=$null
        if($null -ne $old -and $null -ne $row.startTicks -and $row.startTicks -eq $old.startTicks -and $null -ne $row.cpuMs -and $null -ne $old.cpuMs -and $row.cpuMs -ge $old.cpuMs -and $elapsed -gt 0){$pct=[math]::Round(100*($row.cpuMs-$old.cpuMs)/($elapsed*$logical),3)}
        [pscustomobject]@{pid=$row.id;name=$row.name;cpuHostPercent=$pct;workingSetMiB=$row.workingSetMiB;privateMiB=$row.privateMiB}
    })
    $groups=@($rows|Group-Object name|ForEach-Object{
        $known=@($_.Group|Where-Object {$null -ne $_.cpuHostPercent})
        [pscustomobject]@{name=$_.Name;processCount=$_.Count;cpuKnownCount=$known.Count;cpuHostPercent=if($known.Count){[math]::Round(($known|Measure-Object cpuHostPercent -Sum).Sum,3)}else{$null};workingSetMiB=[math]::Round(($_.Group|Measure-Object workingSetMiB -Sum).Sum,2);privateMiB=[math]::Round(($_.Group|Measure-Object privateMiB -Sum).Sum,2)}
    })
    [pscustomobject]@{source='Windows process snapshots';timestamp=[DateTimeOffset]::UtcNow.ToString('o');sampleSeconds=[math]::Round($elapsed/1000,3);logicalProcessors=$logical;observedProcessCount=$rows.Count;cpuMeasuredCount=@($rows|Where-Object {$null -ne $_.cpuHostPercent}).Count;topCpu=@($rows|Where-Object {$null -ne $_.cpuHostPercent}|Sort-Object cpuHostPercent -Descending|Select-Object -First $Top);topMemory=@($rows|Sort-Object workingSetMiB -Descending|Select-Object -First $Top);groupsByMemory=@($groups|Sort-Object workingSetMiB -Descending|Select-Object -First $Top);groupsByCpu=@($groups|Where-Object {$null -ne $_.cpuHostPercent}|Sort-Object cpuHostPercent -Descending|Select-Object -First $Top);complete=$true;note='CPU normalized by logical processors; new/inaccessible processes have null CPU. Grouped working sets can double-count shared pages. Process names alone do not identify specific agent sessions or browser extensions.'}
}
function ProviderEvents {
    $cutoff=(Get-Date).AddHours(-$Hours)
    $errors=[Collections.Generic.List[object]]::new()
    $rows=@()
    foreach($log in 'System','Application'){
        try{
            $found=@(Get-WinEvent -FilterHashtable @{LogName=$log;StartTime=$cutoff;Level=1,2,3} -MaxEvents 201 -ErrorAction Stop)
            foreach($e in $found|Select-Object -First 200){$rows += [pscustomobject]@{log=$log;time=$e.TimeCreated;provider=$e.ProviderName;id=$e.Id;level=$e.Level}}
            if($found.Count -gt 200){$errors.Add("$log capped at 200 matching events")}
        }catch{if($_.FullyQualifiedErrorId -notmatch 'NoMatchingEventsFound'){$errors.Add($log+': '+$_.Exception.Message)}}
    }
    $groups=@($rows|Group-Object log,provider,id,level|ForEach-Object{
        $a=$_.Group[0];[pscustomobject]@{log=$a.log;provider=$a.provider;id=$a.id;level=$a.level;count=$_.Count;latest=($_.Group|Sort-Object time -Descending|Select-Object -First 1).time}
    }|Sort-Object count -Descending|Select-Object -First $Top)
    [pscustomobject]@{source='Windows Event Log';timestamp=[DateTimeOffset]::UtcNow.ToString('o');hours=$Hours;matchedWithinCap=$rows.Count;topGroups=$groups;recent=@($rows|Sort-Object time -Descending|Select-Object -First $Top);errors=$errors.ToArray();complete=($errors.Count -eq 0);note='Counts refer only to the bounded query; event IDs are not diagnoses. Messages and event payloads are omitted.'}
}
function ProviderHistory {
    $historyReader=Join-Path $root 'pcdiag.ps1'
    if([IO.Path]::GetFullPath($historyReader) -ieq [IO.Path]::GetFullPath($PSCommandPath)){throw 'Unified CLI must not replace protected reader'}
    $global:LASTEXITCODE=0
    $raw=& $historyReader -Mode history -Minutes $Minutes -MaxSamples $MaxSamples
    $code=$LASTEXITCODE
    $value=$raw|ConvertFrom-Json -DateKind String
    if(($null -ne $code -and $code -ne 0) -or $value.error -or $null -eq $value.returned -or $null -eq $value.invalidLines){throw 'Protected history reader failed'}
    [pscustomobject]@{source='protected collector history';timestamp=[DateTimeOffset]::UtcNow.ToString('o');complete=($value.invalidLines -eq 0 -and -not $value.truncated);history=$value;note='Selected hardware metrics only; gaps possible across sleep, shutdown or failures. No historic per-process/OS counters.'}
}
function ProviderSmart {
# Read-only Windows IOCTL_STORAGE_QUERY_PROPERTY, NVMe standard log pages only.
Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
public static class PcNvmeRead {
 [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
 static extern SafeFileHandle CreateFile(string name, uint access, uint share, IntPtr sec, uint disposition, uint flags, IntPtr template);
 [DllImport("kernel32.dll", SetLastError=true)]
 static extern bool DeviceIoControl(SafeFileHandle h,uint code,byte[] input,uint inSize,[Out] byte[] output,uint outSize,out uint returned,IntPtr overlapped);
 static void Put(byte[] b,int at,uint n){Array.Copy(BitConverter.GetBytes(n),0,b,at,4);}
 public static byte[] Read(int disk, uint page) {
  if(disk<0 || disk>1024 || (page!=1 && page!=2))throw new ArgumentOutOfRangeException();
  using(var h=CreateFile(@"\\.\PhysicalDrive"+disk,0,3,IntPtr.Zero,3,0,IntPtr.Zero)){
   if(h.IsInvalid)throw new Win32Exception(Marshal.GetLastWin32Error());
   var input=new byte[560]; var output=new byte[560];
   Put(input,0,50); Put(input,8,3); Put(input,12,2); Put(input,16,page);
   Put(input,24,40); Put(input,28,512);
   uint got;
   if(!DeviceIoControl(h,0x2d1400,input,(uint)input.Length,output,(uint)output.Length,out got,IntPtr.Zero))throw new Win32Exception(Marshal.GetLastWin32Error());
   if(got<48 || BitConverter.ToUInt32(output,0)!=48 || BitConverter.ToUInt32(output,4)!=48 || BitConverter.ToUInt32(output,8)!=3 || BitConverter.ToUInt32(output,12)!=2)throw new InvalidOperationException("Invalid protocol response header");
   uint off=BitConverter.ToUInt32(output,24),len=BitConverter.ToUInt32(output,28);
   if(off<40 || len<512 || 8UL+off+512UL>got || 8UL+off+512UL>(ulong)output.Length)throw new InvalidOperationException("Invalid protocol response bounds");
   var data=new byte[512];Array.Copy(output,8+(int)off,data,0,512);return data;
  }
 }
}
'@
function U128([byte[]]$bytes,[int]$offset){
    $x=[Numerics.BigInteger]::new([byte[]]$bytes[$offset..($offset+15)],$true,$false)
    $x.ToString([Globalization.CultureInfo]::InvariantCulture)
}
$rows=@(foreach($disk in Get-Disk | Where-Object BusType -eq 'NVMe'){
    $row=[ordered]@{disk=$disk.Number;model=$disk.FriendlyName;health=$null;errorLog=$null;errors=@()}
    try{
        $b=[PcNvmeRead]::Read($disk.Number,2)
        $kelvin=[BitConverter]::ToUInt16($b,1)
        $row.health=[ordered]@{criticalWarning=[int]$b[0];temperatureC=if($kelvin){[math]::Round($kelvin-273.15,2)}else{$null};availableSparePercent=[int]$b[3];spareThresholdPercent=[int]$b[4];percentageUsed=[int]$b[5];dataUnitsRead=(U128 $b 32);dataUnitsWritten=(U128 $b 48);powerCycles=(U128 $b 112);powerOnHours=(U128 $b 128);unsafeShutdowns=(U128 $b 144);mediaErrors=(U128 $b 160);errorLogEntryCount=(U128 $b 176);warningTemperatureMinutes=[BitConverter]::ToUInt32($b,192);criticalTemperatureMinutes=[BitConverter]::ToUInt32($b,196)}
    }catch{$row.errors+= 'health: '+$_.Exception.GetBaseException().Message}
    try{
        $e=[PcNvmeRead]::Read($disk.Number,1)
        $entries=@(for($i=0;$i -lt 8;$i++){
            $off=$i*64;$count=[BitConverter]::ToUInt64($e,$off)
            if($count -ne 0){[pscustomobject]@{errorCount=$count.ToString();submissionQueueId=[BitConverter]::ToUInt16($e,$off+8);commandId=[BitConverter]::ToUInt16($e,$off+10);statusField=[BitConverter]::ToUInt16($e,$off+12);namespaceId=[BitConverter]::ToUInt32($e,$off+24)}}
        })
        $row.errorLog=[ordered]@{entries=$entries;maxEntriesRequested=8;note='Bounded first 512 bytes, not a complete log; raw status field, not interpreted.';populatedEntries=$entries.Count;coverage=if($entries.Count -eq 0 -and $row.health -and $row.health.errorLogEntryCount -ne '0'){'empty_despite_lifetime_errors'}elseif($entries.Count -eq 0){'no_populated_entries_returned'}else{'bounded_entries_returned'}}
    }catch{$row.errors+= 'error log: '+$_.Exception.GetBaseException().Message}
    [pscustomobject]$row
})
[pscustomobject]@{timestamp=[DateTimeOffset]::UtcNow.ToString('o');source='Windows IOCTL_STORAGE_QUERY_PROPERTY';disks=$rows;complete=($rows.Count -gt 0 -and @($rows|Where-Object {$_.errors.Count -gt 0 -or $null -eq $_.health -or ($_.health.errorLogEntryCount -ne '0' -and $_.errorLog.entries.Count -eq 0)}).Count -eq 0);note='Read-only standard NVMe health and bounded error-log query. Lifetime error count is not media-error count. Empty log with nonzero lifetime count is unresolved, not evidence of no errors. 128-bit counters are decimal strings.'}

}
function ProviderLimits {
    $paths=[ordered]@{
        flags='Performance Limit Flags'
        limitPercent='% Performance Limit'
        actualFrequencyMHz='Actual Frequency'
        performancePercent='% Processor Performance'
        utilityPercent='% Processor Utility'
    }
    $errors=[Collections.Generic.List[string]]::new()
    $rows=@{}
    $counterSet=@($paths.Values|ForEach-Object {'\Processor Information(*)\'+$_})
    $data=Get-Counter -Counter $counterSet -MaxSamples 1 -ErrorAction Stop
    foreach($sample in $data.CounterSamples){
        $instance=$sample.InstanceName
        if($instance -notmatch '^\d+,\d+$'){continue}
        if(-not $rows.ContainsKey($instance)){
            $r=[ordered]@{logicalProcessor=$instance}
            foreach($key in $paths.Keys){$r[$key]=$null}
            $rows[$instance]=$r
        }
        foreach($key in $paths.Keys){
            if($sample.Path.EndsWith('\'+$paths[$key],[StringComparison]::OrdinalIgnoreCase)){
                $v=$sample.CookedValue
                if($sample.Status -in 0,1 -and [double]::IsFinite($v) -and $v -ge 0){
                    $rows[$instance][$key]=if($key -eq 'flags' -and $v -le [uint32]::MaxValue -and $v -eq [math]::Floor($v)){[uint32]$v}elseif($key -ne 'flags'){[math]::Round($v,3)}else{$null}
                }
            }
        }
    }
    $processors=@($rows.Values|ForEach-Object {[pscustomobject]$_}|Sort-Object logicalProcessor)
    $expected=[Environment]::ProcessorCount
    $valid=@($processors|Where-Object {$null -ne $_.flags -and $null -ne $_.limitPercent})
    $flagged=@($valid|Where-Object {$_.flags -ne 0})
    $reduced=@($valid|Where-Object {$_.limitPercent -lt 100})
    $incomplete=$processors.Count -ne $expected -or $valid.Count -ne $expected -or @($processors|Where-Object {$null -eq $_.actualFrequencyMHz -or $null -eq $_.performancePercent -or $null -eq $_.utilityPercent}).Count -gt 0
    if($incomplete){$errors.Add('Incomplete per-logical-processor counter coverage')}
    $events=@()
    try {
        $events=@(Get-WinEvent -FilterHashtable @{LogName='System';ProviderName='Microsoft-Windows-Kernel-Processor-Power';Id=37;StartTime=(Get-Date).AddHours(-$Hours)} -MaxEvents 201 -ErrorAction Stop|Select-Object TimeCreated,Id)
        if($events.Count -gt 200){$errors.Add('Firmware-limit event query capped');$events=@($events|Select-Object -First 200)}
    }catch{if($_.FullyQualifiedErrorId -notmatch 'NoMatchingEventsFound'){$errors.Add('Firmware-limit events: '+$_.Exception.Message)}}
    $assessment=if($flagged.Count -or $reduced.Count){'windows_limit_observed'}elseif($incomplete){'inconclusive'}else{'no_windows_limit_observed_in_sample'}
    [pscustomobject]@{
        source='Windows PDH Processor Information / Kernel-Processor-Power event 37'
        timestamp=([DateTimeOffset]$data.Timestamp).ToUniversalTime().ToString('o')
        logicalProcessorsExpected=$expected;logicalProcessorsObserved=$processors.Count;validLimitRows=$valid.Count
        nonzeroFlagCount=$flagged.Count;reducedLimitCount=$reduced.Count;assessment=$assessment
        processors=$processors;firmwareLimitEvents=@($events|Select-Object -First $Top);firmwareLimitEventCount=$events.Count;eventWindowHours=$Hours
        directIntelHardwareThrottleStatus='not qualified';errors=$errors.ToArray();complete=($errors.Count -eq 0)
        note='OS-reported performance constraints only. Flags are raw; no unverified bit decoding. Zero flags or 100% limit does not rule out hardware throttling, short events, or firmware limits. Actual frequency and performance percentages are separate quantities; no P/E-core mapping inferred.'
    }
}

function InvokeProvider([string]$name){
    switch($name){
        hardware {ProviderHardware}
        os {ProviderOs}
        gpu {ProviderGpu}
        storage {ProviderStorage}
        network {ProviderNetwork}
        processes {ProviderProcesses}
        events {ProviderEvents}
        history {ProviderHistory}
        limits {ProviderLimits}
        smart {ProviderSmart}
    }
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
function RunProvider([string]$name){
    $timer=[Diagnostics.Stopwatch]::StartNew()
    $p=[Diagnostics.Process]::new()
    try{
        $psi=[Diagnostics.ProcessStartInfo]::new()
        $psi.FileName=Join-Path $PSHOME 'pwsh.exe'
        $psi.UseShellExecute=$false;$psi.CreateNoWindow=$true
        $psi.RedirectStandardOutput=$true;$psi.RedirectStandardError=$true
        $psi.StandardOutputEncoding=[Text.Encoding]::UTF8;$psi.StandardErrorEncoding=[Text.Encoding]::UTF8
        foreach($arg in @('-NoProfile','-NonInteractive','-File',$PSCommandPath,'-Mode',$Mode,'-Worker',$name,'-Top',"$Top",'-Hours',"$Hours",'-Minutes',"$Minutes",'-MaxSamples',"$MaxSamples",'-SampleSeconds',"$SampleSeconds")){[void]$psi.ArgumentList.Add($arg)}
        if($HardwareType){[void]$psi.ArgumentList.Add('-HardwareType');[void]$psi.ArgumentList.Add($HardwareType)}
        $p.StartInfo=$psi
        if(-not $p.Start()){throw 'Provider launch failed'}
        $out=$p.StandardOutput.ReadToEndAsync();$err=$p.StandardError.ReadToEndAsync()
        $limit=if($name -eq 'history'){45}elseif($name -eq 'processes'){25}else{20}
        if(-not $p.WaitForExit($limit*1000)){
            try{$p.Kill($true);[void]$p.WaitForExit(3000)}catch{}
            return [pscustomobject]@{state='timeout';elapsedMs=$timer.ElapsedMilliseconds;error="Provider exceeded ${limit}s"}
        }
        if(-not [Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($out,$err),3000)){throw 'Provider output did not close'}
        $text=$out.Result
        if($text.Length -gt 20000000){throw 'Provider output exceeded limit'}
        $r=$text|ConvertFrom-Json -DateKind String
        if($p.ExitCode -ne 0 -or -not $r.ok){throw "Provider failed: $($r.error)"}
        $state=if($name -eq 'hardware' -and -not $r.data.fresh){'stale'}elseif($name -eq 'hardware' -and ($r.data.quality -ne 'cpu_available' -or ($Mode -in 'storage','smart' -and -not $r.data.storageFresh) -or $r.data.availableSensors -eq 0)){'partial'}elseif($r.data.PSObject.Properties.Name -contains 'complete' -and -not $r.data.complete){'partial'}else{'ok'}
        [pscustomobject]@{state=$state;elapsedMs=$timer.ElapsedMilliseconds;data=$r.data}
    }catch{[pscustomobject]@{state='error';elapsedMs=$timer.ElapsedMilliseconds;error=$_.Exception.Message}}
    finally{$p.Dispose()}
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
    [pscustomobject]@{schemaVersion=1;version=$version;modes=@('status','cpu','memory','gpu','storage','network','processes','events','sensors','history','diagnose','throttling','smart');examples=@('pcdiag.ps1 status','pcdiag.ps1 sensors -HardwareType Cpu','pcdiag.ps1 processes -Top 15 -SampleSeconds 3','pcdiag.ps1 history -Minutes 60 -MaxSamples 360');exitCodes=@{success=0;partialOrStale=2;noUsableProvider=1};readOnly=$true}|ConvertTo-Json -Depth 5 -Compress
    exit 0
}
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
[pscustomobject]@{schemaVersion=1;version=$version;mode=$Mode;startedAt=$started.ToString('o');completedAt=[DateTimeOffset]::UtcNow.ToString('o');state=if($exitCode -eq 0){'ok'}elseif($exitCode -eq 2){'partial'}else{'error'};readOnly=$true;sections=$sections;findings=$findings.ToArray();limitations=@('Measurements are not simultaneous. Windows performance-limit counters are not direct Intel thermal/power throttling status. Snapshot values alone cannot establish cause.','Provider timeouts or permission failures are reported per section; no elevation or corrective action attempted.')}|ConvertTo-Json -Depth 18 -Compress
exit $exitCode
