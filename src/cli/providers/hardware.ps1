function ReadJson([string]$Path) {
    $stream=[IO.File]::Open($Path,[IO.FileMode]::Open,[IO.FileAccess]::Read,([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    try{$reader=[IO.StreamReader]::new($stream);try{return $reader.ReadToEnd()|ConvertFrom-Json -DateKind String}finally{$reader.Dispose()}}finally{$stream.Dispose()}
}

function ProviderHardware {
    $managed=$null
    if($ManagedRoot){
        $sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $managed=Get-ManagedRead $ManagedRoot $sid
        if(-not $managed.fresh -or -not $managed.snapshot -or -not $managed.status){throw ('Managed telemetry unavailable: '+$managed.state)}
        $latest=$managed.snapshot;$status=$managed.status;$failure=$managed.failure
    }else{
        $latest=ReadJson (Join-Path $root 'data\latest.json')
        $status=ReadJson (Join-Path $root 'data\status.json')
        for($i=0;$i -lt 3 -and ($latest.sequence -ne $status.sequence -or $latest.timestamp -ne $status.timestamp) -and $status.state -eq 'running';$i++){
            Start-Sleep -Milliseconds 50
            $latest=ReadJson (Join-Path $root 'data\latest.json')
            $status=ReadJson (Join-Path $root 'data\status.json')
        }
        $failure=$null
        try{$failure=ReadJson (Join-Path $root 'data\failure.json')}catch{if($_.Exception.GetBaseException() -isnot [IO.FileNotFoundException]){throw}}
    }
    $failureBlocks=$false
    if($null -ne $failure){
        if($failure.state -ne 'error' -or -not $failure.timestamp){throw 'Invalid collector failure marker'}
        $failureBlocks=([DateTimeOffset]$failure.timestamp -ge [DateTimeOffset]$latest.timestamp)
    }
    $now=[DateTimeOffset]::UtcNow
    $age=($now-[DateTimeOffset]$latest.timestamp).TotalSeconds
    $storageAge=if($latest.storageUpdatedAt){($now-[DateTimeOffset]$latest.storageUpdatedAt).TotalSeconds}else{$null}
    $fresh=$age -ge -2 -and $age -le 35 -and $status.state -eq 'running' -and -not $failureBlocks -and (-not $status.processId -or $status.processId -eq $latest.processId) -and $latest.sequence -eq $status.sequence -and $latest.timestamp -eq $status.timestamp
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
        source=if($managed){'protected managed LibreHardwareMonitor/PawnIO collector'}else{'protected LibreHardwareMonitor/PawnIO collector'};fresh=$fresh;ageSeconds=[math]::Round($age,2);timestamp=$latest.timestamp
        deploymentDigest=$latest.deploymentDigest;deploymentGeneration=if($managed){$managed.generation}else{$null};quality=$latest.quality;collectorState=$status.state;sequence=$latest.sequence;collectorPid=$latest.processId
        storageFresh=$storageFresh;storageUpdatedAt=$latest.storageUpdatedAt;storageAgeSeconds=$storageAge
        historyWritten=$status.historyWritten;collectorWorkingSetMiB=$latest.workingSetMiB
        deviceFailureCount=$latest.deviceFailureCount;deviceFailures=@($latest.deviceFailures | Where-Object { $null -ne $_ });failureMarker=$failure;failureMarkerBlocksFreshness=$failureBlocks
        availableSensors=@($rows|Where-Object status -eq 'reported').Count;count=$rows.Count;sensors=$rows
        explicitThrottleFlags='direct Intel hardware flags not qualified; see throttling mode for OS limits';fanSpeed='not qualified'
    }
}

function Read-ManagedHistory([string]$Root,[string]$ReaderSid) {
    $Root=Assert-DeploymentRootName $Root
    Assert-ProtectedObject $Root $ReaderSid $true
    $null=Read-DeploymentState $Root $ReaderSid
    $data=Join-Path $Root 'data';Assert-ProtectedObject $data $ReaderSid
    $dir=Join-Path $data 'history';Assert-ProtectedObject $dir $ReaderSid
    $observedAt=[DateTimeOffset]::UtcNow
    $cutoff=$observedAt.AddMinutes(-$Minutes)
    $firstDay=$cutoff.UtcDateTime.ToString('yyyyMMdd')
    $files=@(Get-ChildItem -LiteralPath $dir -File -Filter '*.jsonl' -ErrorAction Stop|Where-Object {$_.BaseName -cmatch '^\d{8}$' -and $_.BaseName -ge $firstDay}|Sort-Object Name)
    if($files.Count -gt 8){throw 'Managed history file count exceeds read budget'}
    $read={
        param($file)
        Assert-ProtectedObject $file.FullName $ReaderSid
        $stream=[IO.File]::Open($file.FullName,'Open','Read',([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        try{
            $length=$stream.Length
            if($length -gt 24MB){throw 'Managed history file exceeds read budget'}
            $bytes=[byte[]]::new([int]$length);$stream.ReadExactly($bytes)
        }finally{$stream.Dispose()}
        ,$bytes
    }
    $value=Select-ManagedHistory $files $read $observedAt $cutoff $MaxSamples
    $samples=$value.samples
    [pscustomobject]@{mode='history';cutoff=$cutoff.ToString('o');matched=$value.matched;returned=$samples.Count;invalidLines=$value.invalid;truncated=($value.matched -gt $samples.Count);samples=$samples}
}

# Validate committed history day files in name order and return the last $MaxSamples matching rows.
# Pure apart from $ReadBytes, so it is tested without a protected store. Per-line validation is the
# 0.3.0 contract, except that 0.3.1 requires an object root, string timestamp and digest, and integer
# processId and sequence, as the collector writes them. $Days: objects with a BaseName (yyyyMMdd). $ReadBytes: returns that day's bytes.
# $ChunkChars bounds how much text is split into lines at once; tests use small values.
function Select-ManagedHistory([object[]]$Days,[scriptblock]$ReadBytes,[DateTimeOffset]$ObservedAt,[DateTimeOffset]$Cutoff,[int]$MaxSamples,[ValidateRange(1,16777216)][int]$ChunkChars=1048576) {
    $queue=[Collections.Generic.Queue[object]]::new();$invalid=0;$matched=0
    $separators=[string[]]@("`r`n","`r","`n");$breaks=[char[]]@([char]13,[char]10)
    foreach($day in $Days){
        $bytes=& $ReadBytes $day
        if($bytes.Length -eq 0){continue}
        $last=[Array]::LastIndexOf($bytes,[byte]10)
        if($last -ne $bytes.Length-1){$invalid++}
        if($last -lt 0){continue}
        $text=[Text.UTF8Encoding]::new($false,$true).GetString($bytes,0,$last+1)
        $bytes=$null
        # The same lines as StringReader.ReadLine (CRLF, CR or LF), which cost about 1.5 s per 13 MiB day
        # file in a PowerShell loop. Split one chunk at a time so that memory follows the chunk size, not
        # the number of lines: one split of a 24 MiB file of empty lines allocated about 900 MB.
        # Each chunk ends just after a line break (never between CR and LF); the text ends with LF. A line longer
        # than the chunk is counted as invalid without being copied.
        $at=0
        while($at -lt $text.Length){
            $end=[Math]::Min($at+$ChunkChars,$text.Length)
            if($end -lt $text.Length){
                $cut=$text.LastIndexOfAny($breaks,$end-1,$end-$at)
                $long=$cut -lt 0
                if($long){$cut=$text.IndexOfAny($breaks,$end)}
                if($text[$cut] -eq [char]13 -and $text[$cut+1] -eq [char]10){$cut++}
                if($long -and $ChunkChars -gt 65536){
                    # One line of at least ChunkChars characters: over the record limit, so count it without
                    # copying it.
                    $invalid++;$at=$cut+1;continue
                }
                $end=$cut+1
            }
            $lines=$text.Substring($at,$end-$at).Split($separators,[StringSplitOptions]::None)
            # The chunk ends with a line break, so the last element is empty.
            [Array]::Resize([ref]$lines,$lines.Length-1)
            $at=$end
            foreach($line in $lines){
                try{
                    if($line.Length -gt 65536){throw 'History record exceeds limit'}
                    $row=ConvertFrom-Json -InputObject $line -DateKind String -NoEnumerate
                    if($row -isnot [Management.Automation.PSCustomObject] -or $row.timestamp -isnot [string] -or -not $row.timestamp -or ($row.processId -isnot [long] -and $row.processId -isnot [int]) -or $row.processId -le 0 -or ($row.sequence -isnot [long] -and $row.sequence -isnot [int]) -or $row.sequence -le 0 -or $row.deploymentDigest -isnot [string]){throw 'Invalid managed history identity'}
                    Assert-Digest $row.deploymentDigest
                    $stamp=[DateTimeOffset]$row.timestamp
                    if($stamp.UtcDateTime.ToString('yyyyMMdd') -cne $day.BaseName -or $stamp -gt $ObservedAt.AddSeconds(2)){throw 'History timestamp outside committed day or observation'}
                }catch{$invalid++;continue}
                if($stamp -ge $Cutoff){$matched++;$queue.Enqueue($row);if($queue.Count -gt $MaxSamples){[void]$queue.Dequeue()}}
            }
        }
        $text=$null
    }
    [pscustomobject]@{invalid=$invalid;matched=$matched;samples=$queue.ToArray()}
}

function ProviderHistory {
    if($ManagedRoot){
        $sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $value=Read-ManagedHistory $ManagedRoot $sid
        return [pscustomobject]@{source='protected managed collector history';timestamp=[DateTimeOffset]::UtcNow.ToString('o');complete=($value.invalidLines -eq 0 -and -not $value.truncated);history=$value;note='Committed managed history across generations; historical digests do not imply a currently running worker.'}
    }
    $historyReader=Join-Path $root 'pcdiag.ps1'
    if([IO.Path]::GetFullPath($historyReader) -ieq [IO.Path]::GetFullPath($script:CliEntryPath)){throw 'Unified CLI must not replace protected reader'}
    $global:LASTEXITCODE=0
    $raw=& $historyReader -Mode history -Minutes $Minutes -MaxSamples $MaxSamples
    $code=$LASTEXITCODE
    $value=$raw|ConvertFrom-Json -DateKind String
    if(($null -ne $code -and $code -ne 0) -or $value.error -or $null -eq $value.returned -or $null -eq $value.invalidLines){throw 'Protected history reader failed'}
    [pscustomobject]@{source='protected collector history';timestamp=[DateTimeOffset]::UtcNow.ToString('o');complete=($value.invalidLines -eq 0 -and -not $value.truncated);history=$value;note='Selected hardware metrics only; gaps possible across sleep, shutdown or failures. No historic per-process/OS counters.'}
}
