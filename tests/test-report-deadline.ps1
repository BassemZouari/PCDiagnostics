# Inject slow validation and final-report assembly into a disposable copy.
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
$base=Join-Path $root 'artifacts/report-deadline-tests'
New-Item -ItemType Directory $base|Out-Null
$schema=Join-Path $root 'schemas/diagnostic-v1.schema.json'
$code=[IO.File]::ReadAllText((Join-Path $root 'artifacts/unified-cli-contract-tests/pcdiag-fixture.ps1'))
$marker='            $schema=Get-ProviderSchema $name'
$assembly='$states=@($sections.Values|ForEach-Object state)'
if(-not $code.Contains($marker) -or -not $code.Contains($assembly)){throw 'Missing fixture injection point'}
$stall=@'
if($env:PCDIAG_DEADLINE_CASE -eq 'validation'){
    [IO.File]::WriteAllText($env:PCDIAG_DEADLINE_MARKER,([string]$PID+','+(Get-Process -Id $PID).StartTime.ToUniversalTime().Ticks))
    Start-Sleep -Seconds 30
}
'@
$code=$code.Replace($marker,$stall+[char]10+$marker)
$stall=$stall.Replace("'validation'","'assembly'")
$extra=@'
if($env:PCDIAG_DEADLINE_CASE -eq 'unframed'){
    [Console]::Out.Write('unexpected stdout');[Console]::Out.Flush();[Environment]::Exit(1)
}
if($env:PCDIAG_DEADLINE_CASE -eq 'truncated'){
    [Console]::Out.Write('PCDIAG-REPORT-V1:{');[Console]::Out.Flush();[Environment]::Exit(0)
}
if($env:PCDIAG_DEADLINE_CASE -eq 'overflow'){
    [Console]::Out.Write('x'*32768);[Console]::Out.Flush();Start-Sleep -Seconds 30
}
'@
$code=$code.Replace($assembly,$stall+[char]10+$extra+[char]10+$assembly)
$code=$code.Replace('25000000 65536','8192 65536')
$file=Join-Path $base 'deadline fixture.ps1'
[IO.File]::WriteAllText($file,$code)
$markerFile=Join-Path $base 'entered.txt'
$env:PCDIAG_DEADLINE_MARKER=$markerFile
$env:PCDIAG_FIXTURE_CASE='unicode'
$results=@()
try{
    $raw=& $file sensors -DeadlineSeconds 15
    $exit=$LASTEXITCODE
    $j=$raw|ConvertFrom-Json
    $results+= [pscustomobject]@{test='normal_pipeline_report';pass=($exit -eq 0 -and $j.sections.hardware.state -eq 'ok' -and ($raw|Test-Json -SchemaFile $schema))}
    foreach($case in 'validation','assembly'){
        $env:PCDIAG_DEADLINE_CASE=$case
        if(Test-Path $markerFile){Remove-Item -LiteralPath $markerFile}
        $clock=[Diagnostics.Stopwatch]::StartNew()
        $raw=& $file sensors -DeadlineSeconds 6
        $exit=$LASTEXITCODE
        $elapsed=$clock.Elapsed.TotalSeconds
        $j=$raw|ConvertFrom-Json
        $entered=Test-Path $markerFile
        $gone=$false
        if($entered){
            $parts=([IO.File]::ReadAllText($markerFile)).Split(',')
            $proc=Get-Process -Id ([int]$parts[0]) -ErrorAction SilentlyContinue
            $gone=-not $proc -or $proc.HasExited -or $proc.StartTime.ToUniversalTime().Ticks -ne [long]$parts[1]
        }
        $results+= [pscustomobject]@{test=$case;pass=($entered -and $gone -and $exit -eq 1 -and $j.state -eq 'error' -and $j.sections.hardware.state -eq 'timeout' -and -not $j.sections.hardware.data -and $elapsed -lt 12 -and ($raw|Test-Json -SchemaFile $schema));entered=$entered;containedProcessGone=$gone;elapsedSeconds=[math]::Round($elapsed,2)}
    }
    foreach($case in 'unframed','truncated','overflow'){
        $env:PCDIAG_DEADLINE_CASE=$case
        $raw=& $file sensors -DeadlineSeconds 10
        $exit=$LASTEXITCODE
        $j=$raw|ConvertFrom-Json
        $expected=if($case -eq 'overflow'){'Report execution: Provider stdout exceeded capture limit'}else{'Report engine did not emit a completed report frame'}
        $results+= [pscustomobject]@{test=$case;pass=($exit -eq 1 -and $j.sections.hardware.state -eq 'error' -and $j.sections.hardware.error -ceq $expected -and ($raw|Test-Json -SchemaFile $schema))}
    }
    # Inject cleanup failure only after real job termination, preserving the primary timeout.
    $cleanupFile=Join-Path $base 'cleanup fixture.ps1'
    $needle="if(-not `$p.StopAndVerify(3000)){throw 'Report job still has active members'}"
    if(-not $code.Contains($needle)){throw 'Cleanup fixture point missing'}
    [IO.File]::WriteAllText($cleanupFile,$code.Replace($needle,$needle+[char]10+"throw 'Synthetic cleanup verification failure'"))
    $env:PCDIAG_DEADLINE_CASE='validation'
    $raw=& $cleanupFile sensors -DeadlineSeconds 6
    $exit=$LASTEXITCODE;$j=$raw|ConvertFrom-Json
    $results+= [pscustomobject]@{test='cleanup_preserves_timeout';pass=($exit -eq 1 -and $j.sections.hardware.state -eq 'timeout' -and $j.sections.hardware.error -match 'cleanup could not be confirmed' -and ($raw|Test-Json -SchemaFile $schema))}
}finally{
    Remove-Item Env:PCDIAG_DEADLINE_CASE,Env:PCDIAG_DEADLINE_MARKER,Env:PCDIAG_FIXTURE_CASE -ErrorAction SilentlyContinue
}
$results|ConvertTo-Json -Depth 4|Set-Content (Join-Path $base 'results.json') -Encoding utf8
$results|ConvertTo-Json -Compress
if(@($results|Where-Object {-not $_.pass}).Count){exit 1}
exit 0
