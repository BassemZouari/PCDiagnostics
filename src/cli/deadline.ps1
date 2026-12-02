# The outer process never parses provider JSON. The entire report engine runs in a job.
function Invoke-ReportWithDeadline([string[]]$providers){
    $started=[DateTimeOffset]::UtcNow
    $clock=[Diagnostics.Stopwatch]::StartNew()
    $limit=$DeadlineSeconds
    if($limit -eq 0){
        $limit=10
        foreach($provider in $providers){
            $limit+=3+$(if($provider -eq 'history'){45}elseif($provider -eq 'processes'){25}else{20})
        }
    }
    $p=$null;$capture=$null;$failure=$null;$exitCode=1
    try{
        Initialize-JobProcess
        if($clock.ElapsedMilliseconds -ge ($limit*1000)){throw [TimeoutException]::new('Report deadline expired before launch')}
        $argsList=@('-NoProfile','-NonInteractive','-File',$script:CliEntryPath,'-Mode',$Mode,'-Supervised','-Top',"$Top",'-Hours',"$Hours",'-Minutes',"$Minutes",'-MaxSamples',"$MaxSamples",'-SampleSeconds',"$SampleSeconds")
        if($HardwareType){$argsList+=@('-HardwareType',$HardwareType)}
        if($ManagedRoot){$argsList+=@('-ManagedRoot',$ManagedRoot)}
        $p=[PcDiag.JobProcess]::Start((Join-Path $PSHOME 'pwsh.exe'),[string[]]$argsList)
        $capture=Read-ProviderOutput $p $clock $limit 25000000 65536
        if($capture.state -eq 'ok' -and $clock.ElapsedMilliseconds -ge ($limit*1000)){$capture=@{state='timeout';error='Report completion exceeded deadline'}}
        if($capture.state -ne 'ok'){
            $failure=@{state=$capture.state;error='Report execution: '+$capture.error}
        }elseif($p.ExitCode -notin 0,1,2 -or [string]::IsNullOrWhiteSpace($capture.text)){
            $failure=@{state='error';error='Report engine failed without a usable result'}
        }else{
            $exitCode=$p.ExitCode
            $prefix='PCDIAG-REPORT-V1:'
            $suffix=':PCDIAG-END-V1:'+$exitCode
            $framed=$capture.text.TrimEnd([char]13,[char]10)
            if(-not $framed.StartsWith($prefix,[StringComparison]::Ordinal) -or -not $framed.EndsWith($suffix,[StringComparison]::Ordinal) -or $framed.Length -le ($prefix.Length+$suffix.Length)){
                $failure=@{state='error';error='Report engine did not emit a completed report frame'}
            }else{
                $report=$framed.Substring($prefix.Length,$framed.Length-$prefix.Length-$suffix.Length)
            }
        }
    }catch{
        $failure=@{state=if($_.Exception -is [TimeoutException]){'timeout'}else{'error'};error='Report engine launch or capture failed'}
    }finally{
        if($null -ne $p){
            try{
                $active=$p.ActiveProcesses
                if(-not $p.StopAndVerify(3000)){throw 'Report job still has active members'}
                if($active -gt 0 -and -not $failure){$failure=@{state='error';error='Report engine exited with active job members'}}
            }catch{
                if($failure){$failure.error+='; report job cleanup could not be confirmed'}
                else{$failure=@{state='error';error='Report job cleanup could not be confirmed'}}
            }
            finally{$p.Dispose()}
        }
    }
    if(-not $failure){
        # A trusted copy of this script generated the final JSON. Do not reparse it here.
        $report
        exit $exitCode
    }
    $sections=[ordered]@{}
    foreach($name in $providers){
        $sections[$name]=[ordered]@{state=$failure.state;elapsedMs=$clock.ElapsedMilliseconds;error=$failure.error}
    }
    [pscustomobject]@{
        schemaVersion=1;version=$version;mode=$Mode;startedAt=$started.ToString('o');completedAt=[DateTimeOffset]::UtcNow.ToString('o')
        state='error';readOnly=$true;sections=$sections;findings=@()
        limitations=@('Report engine did not complete; no partial report is asserted.','Deadline covers contained report execution including provider validation and serialization; native startup, teardown and final output are not hard real-time bounded.')
    }|ConvertTo-Json -Depth 8 -Compress -EscapeHandling EscapeNonAscii
    exit 1
}
