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
function RunProvider([string]$name){
    $timer=[Diagnostics.Stopwatch]::StartNew()
    $p=[Diagnostics.Process]::new()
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
        $out=$p.StandardOutput.ReadToEndAsync();$err=$p.StandardError.ReadToEndAsync()
        $limit=if($name -eq 'history'){45}elseif($name -eq 'processes'){25}else{20}
        if(-not $p.WaitForExit($limit*1000)){
            try{$p.Kill($true);[void]$p.WaitForExit(3000)}catch{}
            return [pscustomobject]@{state='timeout';elapsedMs=$timer.ElapsedMilliseconds;error="Provider exceeded ${limit}s"}
        }
        if(-not [Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($out,$err),3000)){throw 'Provider output did not close'}
        $text=$out.Result
        if($text.Length -gt 20000000){throw 'Provider output exceeded limit'}
        $r=$text|ConvertFrom-Json -DateKind String -NoEnumerate
        if($p.ExitCode -ne 0 -or -not $r.ok){throw "Provider failed: $($r.error)"}
        if($r -isnot [pscustomobject] -or $r.ok -isnot [bool] -or $r.ok -ne $true -or $r.data -isnot [pscustomobject]){throw 'Invalid worker response envelope'}
        if($name -eq 'hardware'){
            if($r.data.fresh -isnot [bool] -or $r.data.quality -notin 'cpu_available','partial' -or ($r.data.availableSensors -isnot [int] -and $r.data.availableSensors -isnot [long]) -or $r.data.availableSensors -lt 0){throw 'Invalid hardware response contract'}
            if($Mode -in 'storage','smart' -and $r.data.storageFresh -isnot [bool]){throw 'Missing storage freshness contract'}
        }elseif($r.data.complete -isnot [bool]){throw 'Missing provider completion contract'}
        $state=if($name -eq 'hardware' -and -not $r.data.fresh){'stale'}elseif($name -eq 'hardware' -and ($r.data.quality -ne 'cpu_available' -or ($Mode -in 'storage','smart' -and -not $r.data.storageFresh) -or $r.data.availableSensors -eq 0)){'partial'}elseif($r.data.PSObject.Properties.Name -contains 'complete' -and -not $r.data.complete){'partial'}else{'ok'}
        [pscustomobject]@{state=$state;elapsedMs=$timer.ElapsedMilliseconds;data=$r.data}
    }catch{[pscustomobject]@{state='error';elapsedMs=$timer.ElapsedMilliseconds;error=$_.Exception.Message}}
    finally{$p.Dispose()}
}
