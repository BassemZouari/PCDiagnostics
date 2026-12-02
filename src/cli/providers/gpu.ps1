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
