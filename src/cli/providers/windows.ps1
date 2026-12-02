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
