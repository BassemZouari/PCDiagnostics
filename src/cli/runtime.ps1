# Source and standalone bundle use the same schema; build-cli embeds the JSON.
function Get-ProviderSchema([string]$name){
    if(-not $script:ProviderContracts){
        # BEGIN PROVIDER SCHEMA
        $schemaPath=Join-Path (Split-Path (Split-Path (Split-Path $script:CliEntryPath))) 'schemas/provider-v1.schema.json'
        $script:ProviderContracts=[IO.File]::ReadAllText($schemaPath)|ConvertFrom-Json -AsHashtable -Depth 100
        # END PROVIDER SCHEMA
    }
    if(-not $script:ProviderContracts['$defs'].Contains($name)){throw 'Unknown provider contract'}
    $script:ProviderContracts['$ref']='#/$defs/'+$name
    $script:ProviderContracts|ConvertTo-Json -Depth 100 -Compress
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
function Read-ProviderOutput($p,$timer,[int]$limit,[int]$stdoutLimit,[int]$stderrLimit){
    # Drain both pipes concurrently in fixed-size chunks. Never retain stderr.
    $outBuffer=[char[]]::new(4096)
    $errBuffer=[char[]]::new(4096)
    $stdout=[Text.StringBuilder]::new()
    $stderrChars=0
    $outTask=$p.StandardOutput.ReadAsync($outBuffer,0,$outBuffer.Length)
    $errTask=$p.StandardError.ReadAsync($errBuffer,0,$errBuffer.Length)
    while($null -ne $outTask -or $null -ne $errTask -or -not $p.HasExited){
        if($timer.ElapsedMilliseconds -ge ($limit*1000)){
            return [pscustomobject]@{state='timeout';error="Provider exceeded ${limit}s"}
        }
        $progress=$false
        if($null -ne $outTask -and $outTask.IsCompleted){
            $n=$outTask.GetAwaiter().GetResult()
            if($n -eq 0){$outTask=$null}
            else{
                if($n -gt ($stdoutLimit-$stdout.Length)){return [pscustomobject]@{state='error';error='Provider stdout exceeded capture limit'}}
                [void]$stdout.Append($outBuffer,0,$n)
                $outTask=$p.StandardOutput.ReadAsync($outBuffer,0,$outBuffer.Length)
            }
            $progress=$true
        }
        if($null -ne $errTask -and $errTask.IsCompleted){
            $n=$errTask.GetAwaiter().GetResult()
            if($n -eq 0){$errTask=$null}
            else{
                if($n -gt ($stderrLimit-$stderrChars)){return [pscustomobject]@{state='error';error='Provider stderr exceeded capture limit'}}
                $stderrChars+=$n
                $errTask=$p.StandardError.ReadAsync($errBuffer,0,$errBuffer.Length)
            }
            $progress=$true
        }
        if(-not $progress){Start-Sleep -Milliseconds 5}
    }
    [pscustomobject]@{state='ok';text=$stdout.ToString()}
}
function RunProvider([string]$name){
    $timer=[Diagnostics.Stopwatch]::StartNew()
    $p=[Diagnostics.Process]::new()
    $launched=$false
    $result=$null
    try{
        $psi=[Diagnostics.ProcessStartInfo]::new()
        $psi.FileName=Join-Path $PSHOME 'pwsh.exe'
        $psi.UseShellExecute=$false;$psi.CreateNoWindow=$true
        $psi.RedirectStandardOutput=$true;$psi.RedirectStandardError=$true
        $psi.StandardOutputEncoding=[Text.Encoding]::UTF8;$psi.StandardErrorEncoding=[Text.Encoding]::UTF8
        foreach($arg in @('-NoProfile','-NonInteractive','-File',$script:CliEntryPath,'-Mode',$Mode,'-Worker',$name,'-Top',"$Top",'-Hours',"$Hours",'-Minutes',"$Minutes",'-MaxSamples',"$MaxSamples",'-SampleSeconds',"$SampleSeconds")){[void]$psi.ArgumentList.Add($arg)}
        if($HardwareType){[void]$psi.ArgumentList.Add('-HardwareType');[void]$psi.ArgumentList.Add($HardwareType)}
        $p.StartInfo=$psi
        if(-not $p.Start()){throw 'Provider launch failed'}
        $launched=$true
        $limit=if($name -eq 'history'){45}elseif($name -eq 'processes'){25}else{20}
        $stdoutLimit=20000000
        $stderrLimit=65536
        $capture=Read-ProviderOutput $p $timer $limit $stdoutLimit $stderrLimit
        if($capture.state -ne 'ok'){
            $result=[pscustomobject]@{state=$capture.state;error=$capture.error}
        }else{
            $r=$capture.text|ConvertFrom-Json -DateKind String -NoEnumerate
            if($p.ExitCode -ne 0 -or -not $r.ok){throw 'Provider returned failure'}
            if($r -isnot [pscustomobject] -or $r.ok -isnot [bool] -or $r.ok -ne $true -or $r.data -isnot [pscustomobject]){throw 'Invalid worker response envelope'}
            $schema=Get-ProviderSchema $name
            if(-not ($capture.text|Test-Json -Schema $schema -ErrorAction SilentlyContinue -WarningAction SilentlyContinue)){throw "Invalid $name provider response contract"}
            if($name -eq 'hardware' -and ($r.data.availableSensors -gt $r.data.count -or $r.data.count -ne $r.data.sensors.Count)){throw 'Inconsistent hardware sensor counts'}
            $state=if($name -eq 'hardware' -and -not $r.data.fresh){'stale'}elseif($name -eq 'hardware' -and ($r.data.quality -ne 'cpu_available' -or ($Mode -in 'storage','smart' -and -not $r.data.storageFresh) -or $r.data.availableSensors -eq 0)){'partial'}elseif($r.data.PSObject.Properties.Name -contains 'complete' -and -not $r.data.complete){'partial'}else{'ok'}
            $result=[pscustomobject]@{state=$state;data=$r.data}
        }
    }catch{
        $message=$_.Exception.Message
        if($message.Length -gt 1024){$message=$message.Substring(0,1024)}
        $result=[pscustomobject]@{state='error';error=$message}
    }finally{
        # Kill only our worker's process tree on unsuccessful completion.
        if($launched){
            try{
                if(-not $p.HasExited){
                    $p.Kill($true)
                    if(-not $p.WaitForExit(3000)){throw 'Worker did not terminate'}
                }
            }catch{
                $result=[pscustomobject]@{state='error';error='Provider cleanup could not be confirmed'}
            }
        }
        $p.Dispose()
    }
    $result|Add-Member -NotePropertyName elapsedMs -NotePropertyValue $timer.ElapsedMilliseconds
    $result
}
