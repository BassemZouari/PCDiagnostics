param(
    [ValidateSet('status','sensors','history')][string]$Mode='status',
    [ValidateRange(1,10080)][int]$Minutes=60,
    [ValidateRange(1,2000)][int]$MaxSamples=360,
    [string]$HardwareType=''
)
$ErrorActionPreference='Stop'
$root=Join-Path $env:ProgramFiles 'PCDiagnostics\data'
function Read-Json([string]$path){
    $stream=[IO.File]::Open($path,[IO.FileMode]::Open,[IO.FileAccess]::Read,([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    try{$reader=[IO.StreamReader]::new($stream); try{$reader.ReadToEnd() | ConvertFrom-Json}finally{$reader.Dispose()}}finally{$stream.Dispose()}
}
try{
    if($Mode -eq 'history'){
        $cutoff=[DateTimeOffset]::UtcNow.AddMinutes(-$Minutes)
        $queue=[Collections.Generic.Queue[object]]::new()
        $invalid=0; $matched=0
        foreach($file in Get-ChildItem (Join-Path $root 'history') -File -Filter '*.jsonl' | Where-Object BaseName -match '^\d{8}$' | Sort-Object Name){
            if($file.BaseName -lt $cutoff.UtcDateTime.ToString('yyyyMMdd')){continue}
            $stream=[IO.File]::Open($file.FullName,[IO.FileMode]::Open,[IO.FileAccess]::Read,([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
            try{$reader=[IO.StreamReader]::new($stream); try{
                while($null -ne ($line=$reader.ReadLine())){
                    try{$row=$line | ConvertFrom-Json; if($null -eq $row.timestamp){throw 'Missing timestamp'}; $date=[DateTimeOffset]$row.timestamp}catch{$invalid++;continue}
                    if($date -ge $cutoff){
                        $matched++
                        $queue.Enqueue($row)
                        if($queue.Count -gt $MaxSamples){[void]$queue.Dequeue()}
                    }
                }
            }finally{$reader.Dispose()}}finally{$stream.Dispose()}
        }
        [pscustomobject]@{mode='history';cutoff=$cutoff;matched=$matched;returned=$queue.Count;invalidLines=$invalid;truncated=($matched -gt $queue.Count);samples=$queue.ToArray()} | ConvertTo-Json -Depth 10 -Compress
    }else{
        $snapshot=Read-Json (Join-Path $root 'latest.json')
        $status=Read-Json (Join-Path $root 'status.json')
        $age=([DateTimeOffset]::UtcNow-[DateTimeOffset]$snapshot.timestamp).TotalSeconds
        $failure=$null
        try{$failure=Read-Json (Join-Path $root 'failure.json')}catch{if($_.Exception.GetBaseException() -isnot [IO.FileNotFoundException]){throw}}
        $failureBlocks=$false
        if($null -ne $failure){
            if($failure.state -ne 'error' -or -not $failure.timestamp){throw 'Invalid collector failure marker'}
            $failureBlocks=([DateTimeOffset]$failure.timestamp -ge [DateTimeOffset]$snapshot.timestamp)
        }
        $fresh=$age -ge -2 -and $age -le 35 -and $status.state -eq 'running' -and -not $failureBlocks -and (-not $status.processId -or $status.processId -eq $snapshot.processId) -and $status.sequence -eq $snapshot.sequence -and ([DateTimeOffset]$status.timestamp -eq [DateTimeOffset]$snapshot.timestamp)
        $rows=@($snapshot.sensors)
        if($HardwareType){$rows=@($rows | Where-Object hardwareType -eq $HardwareType)}
        if($Mode -eq 'status'){
            $rows=@($rows | Where-Object {($_.hardwareType -eq 'Cpu' -and $_.name -in 'CPU Package','Core Max','Core Average','CPU Total') -or ($_.hardwareType -like 'Gpu*' -and ($_.type -eq 'Temperature' -or $_.name -eq 'GPU Core')) -or ($_.hardwareType -eq 'Storage' -and $_.name -in 'Life','Composite Temperature','Percentage Used') -or ($_.hardwareType -eq 'Battery' -and $_.type -eq 'Level') -or ($_.hardwareType -eq 'Memory' -and $_.type -eq 'Load')})
        }
        [pscustomobject]@{mode=$Mode;fresh=$fresh;ageSeconds=[math]::Round($age,2);status=$status;failureMarker=$failure;failureMarkerBlocksFreshness=$failureBlocks;deviceFailureCount=$snapshot.deviceFailureCount;deviceFailures=@($snapshot.deviceFailures | Where-Object { $null -ne $_ });schemaVersion=$snapshot.schemaVersion;collectorVersion=$snapshot.collectorVersion;timestamp=$snapshot.timestamp;processId=$snapshot.processId;sequence=$snapshot.sequence;quality=$snapshot.quality;workingSetMiB=$snapshot.workingSetMiB;totalCpuMilliseconds=$snapshot.totalCpuMilliseconds;sampleDurationMilliseconds=$snapshot.sampleDurationMilliseconds;count=$rows.Count;sensors=$rows} | ConvertTo-Json -Depth 10 -Compress
        if(-not $fresh){exit 2}
    }
}catch{
    [pscustomobject]@{mode=$Mode;fresh=$false;error=$_.Exception.Message} | ConvertTo-Json -Compress
    exit 1
}
