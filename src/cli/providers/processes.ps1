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
