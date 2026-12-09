# Ordinary-user differential test of managed history parsing; no protected store or ACLs needed.
# The oracle is the 0.3.0 per-line loop, copied verbatim apart from taking bytes from fixtures.
# The reader is compared with the same loop after the 0.3.1 identity check replaces the 0.3.0 one;
# the lines that only 0.3.0 accepts are checked separately.
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
$base=Join-Path $root 'artifacts/history-reader-tests'
if(Test-Path $base){throw 'Existing fixture; reconcile'}
New-Item -ItemType Directory $base|Out-Null
. (Join-Path $root 'scripts/managed-read-definitions.ps1')
. ([scriptblock]::Create((Get-ManagedReadDefinitions $root)))
. (Join-Path $root 'src/cli/providers/hardware.ps1')
$results=[Collections.Generic.List[object]]::new()
function Check([string]$Name,[bool]$Pass,$Detail=$null){$results.Add([pscustomobject]@{test=$Name;pass=$Pass;detail=$Detail})}

function Read-OracleHistory([object[]]$files,[DateTimeOffset]$observedAt,[DateTimeOffset]$cutoff,[int]$MaxSamples) {
    $queue=[Collections.Generic.Queue[object]]::new();$invalid=0;$matched=0
    foreach($file in $files){
        $bytes=$file.Bytes
        if($bytes.Length -eq 0){continue}
        $last=[Array]::LastIndexOf($bytes,[byte]10)
        if($last -ne $bytes.Length-1){$invalid++}
        if($last -lt 0){continue}
        $text=[Text.UTF8Encoding]::new($false,$true).GetString($bytes,0,$last+1)
        $reader=[IO.StringReader]::new($text)
        try{
            while($null -ne ($line=$reader.ReadLine())){
                try{
                    if($line.Length -gt 65536){throw 'History record exceeds limit'}
                    $row=$line|ConvertFrom-Json -DateKind String -NoEnumerate
                    if($row -isnot [pscustomobject] -or -not $row.timestamp -or $row.processId -le 0 -or $row.sequence -le 0){throw 'Invalid managed history identity'}
                    Assert-Digest $row.deploymentDigest
                    $stamp=[DateTimeOffset]$row.timestamp
                    if($stamp.UtcDateTime.ToString('yyyyMMdd') -cne $file.BaseName -or $stamp -gt $observedAt.AddSeconds(2)){throw 'History timestamp outside committed day or observation'}
                }catch{$invalid++;continue}
                if($stamp -ge $cutoff){$matched++;$queue.Enqueue($row);if($queue.Count -gt $MaxSamples){[void]$queue.Dequeue()}}
            }
        }finally{$reader.Dispose()}
    }
    [pscustomobject]@{matched=$matched;returned=$queue.Count;invalidLines=$invalid;truncated=($matched -gt $queue.Count);samples=$queue.ToArray()}
}

$oldCheck='if($row -isnot [pscustomobject] -or -not $row.timestamp -or $row.processId -le 0 -or $row.sequence -le 0){throw ''Invalid managed history identity''}'
$newCheck='if($row -isnot [Management.Automation.PSCustomObject] -or $row.timestamp -isnot [string] -or -not $row.timestamp -or ($row.processId -isnot [long] -and $row.processId -isnot [int]) -or $row.processId -le 0 -or ($row.sequence -isnot [long] -and $row.sequence -isnot [int]) -or $row.sequence -le 0 -or $row.deploymentDigest -isnot [string]){throw ''Invalid managed history identity''}'
function Get-FunctionText([string]$Path,[string]$Name){
    $tokens=$null;$errors=$null
    $ast=[System.Management.Automation.Language.Parser]::ParseFile($Path,[ref]$tokens,[ref]$errors)
    $found=@($ast.EndBlock.Statements|Where-Object {$_ -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -ceq $Name})
    if($errors.Count -or $found.Count -ne 1){throw ('Expected one function '+$Name)}
    $found[0].Extent.Text
}
$oracleText=Get-FunctionText $PSCommandPath 'Read-OracleHistory'
if(([regex]::Matches($oracleText,[regex]::Escape($oldCheck))).Count -ne 1){throw 'Oracle identity check changed'}
. ([scriptblock]::Create($oracleText.Replace('function Read-OracleHistory','function Read-HardenedOracle').Replace($oldCheck,$newCheck)))
if(([regex]::Matches((Get-FunctionText (Join-Path $root 'src/cli/providers/hardware.ps1') 'Select-ManagedHistory'),[regex]::Escape($newCheck))).Count -ne 1){throw 'Reader identity check differs from the hardened oracle'}

function Read-NewHistory([object[]]$files,[DateTimeOffset]$observedAt,[DateTimeOffset]$cutoff,[int]$MaxSamples,[int]$ChunkChars=1048576) {
    $v=Select-ManagedHistory $files {param($f) ,$f.Bytes} $observedAt $cutoff $MaxSamples $ChunkChars
    $samples=$v.samples
    [pscustomobject]@{matched=$v.matched;returned=$samples.Count;invalidLines=$v.invalid;truncated=($v.matched -gt $samples.Count);samples=$samples}
}

function Compare-History($a,$b) {
    if($a.matched -ne $b.matched -or $a.returned -ne $b.returned -or $a.invalidLines -ne $b.invalidLines -or $a.truncated -ne $b.truncated){return 'counts differ'}
    if($a.samples.Count -ne $b.samples.Count){return 'sample count differs'}
    if(($a.samples|ConvertTo-Json -Depth 64 -Compress -AsArray) -cne ($b.samples|ConvertTo-Json -Depth 64 -Compress -AsArray)){return 'samples differ'}
    for($i=0;$i -lt $a.samples.Count;$i++){
        $x=$a.samples[$i];$y=$b.samples[$i]
        # 0.3.0 also accepts a one-element array root ([psobject] check); compare the unwrapped types.
        if($null -eq $x -or $null -eq $y -or $x.GetType() -ne $y.GetType()){return "sample $i root type differs"}
        if(@($y.timestamp|Where-Object {$_ -isnot [string]}).Count -or ($x.timestamp -join "`n") -cne ($y.timestamp -join "`n")){return "sample $i timestamp differs"}
        $xp=($x.PSObject.Properties|ForEach-Object {$_.Name+':'+$(if($null -eq $_.Value){'null'}else{$_.Value.GetType().FullName})}) -join ','
        $yp=($y.PSObject.Properties|ForEach-Object {$_.Name+':'+$(if($null -eq $_.Value){'null'}else{$_.Value.GetType().FullName})}) -join ','
        if($xp -cne $yp){return "sample $i property types differ"}
    }
    $null
}

$digest='64D271E0532C6AA3625A3BFCEB73C50592548F57D654DC79B2A81CAC4A849377'
$seq=0
function Row([string]$Stamp,[string]$Extra='',[int]$ProcessId=4242){
    $script:seq++
    '{"timestamp":"'+$Stamp+'","sequence":'+$script:seq+',"processId":'+$ProcessId+',"deploymentDigest":"'+$digest+'","quality":"cpu_available","metrics":[{"id":"/intelcpu/0/load/0","value":'+($script:seq%100)+'.5,"status":"reported"},{"id":"/intelcpu/0/temperature/0","value":72,"status":"reported"}]'+$Extra+'}'
}
function Day([string]$Name,[string[]]$Lines,[switch]$NoFinalNewline,[switch]$Bom){
    $text=($Lines -join "`n")+$(if($NoFinalNewline){''}else{"`n"})
    $bytes=[Text.UTF8Encoding]::new($Bom.IsPresent).GetBytes($text)
    if($Bom){$bytes=[byte[]](@(0xEF,0xBB,0xBF)+$bytes)}
    [pscustomobject]@{BaseName=$Name;Bytes=[byte[]]$bytes}
}

$observedAt=[DateTimeOffset]::Parse('2026-12-09T12:00:00+00:00')
$cutoff=$observedAt.AddMinutes(-1440)
$big='{"timestamp":"2026-12-08T18:00:00+00:00","sequence":1,"processId":1,"deploymentDigest":"'+$digest+'","pad":"'+('x'*65600)+'"}'
$edge='{"timestamp":"2026-12-08T18:00:01+00:00","sequence":1,"processId":1,"deploymentDigest":"'+$digest+'","pad":""}'
$edge=$edge.Replace('"pad":"','"pad":"'+('y'*(65536-$edge.Length)))
$days=@(
    (Day '20261207' @((Row '2026-12-07T08:00:00+00:00'),(Row '2026-12-07T23:59:59.9999999+00:00'),'{"timestamp":')),
    (Day '20261208' @(
        (Row '2026-12-08T06:00:00.123456+00:00'),
        (Row '2026-12-08T13:00:00.613653+00:00'),
        '{"timestamp":"2026-12-08T13:00:01+00:00"',
        ('['+(Row '2026-12-08T13:00:02+00:00')+']'),
        'null','42','"text"','true','',' ',"`t",
        $big,$edge,
        (Row '2026-12-07T13:00:03+00:00'),
        (Row '2026-12-09T13:00:03+00:00'),
        (Row '2026-12-09T01:00:00+05:00'),
        (Row 'not a date'),
        '// comment only',
        ((Row '2026-12-08T13:00:04+00:00')+' // trailing comment'),
        ('/* lead */ '+(Row '2026-12-08T13:00:05+00:00')),
        ((Row '2026-12-08T13:00:06+00:00')+' /*'),
        ('*/,'+(Row '2026-12-08T13:00:07+00:00')),
        ((Row '2026-12-08T13:00:08+00:00')+','+(Row '2026-12-08T13:00:09+00:00')),
        ((Row '2026-12-08T13:00:10+00:00')+(Row '2026-12-08T13:00:11+00:00')),
        ((Row '2026-12-08T13:00:12+00:00')+','),
        (Row '2026-12-08T13:00:13+00:00' ',"Timestamp":"x"'),
        (Row '2026-12-08T13:00:14+00:00' ',"":1'),
        (Row '2026-12-08T13:00:15+00:00' ',"nested":{"a":1,"a":2}'),
        (Row '2026-12-08T13:00:16+00:00' ',"when":"2026-12-08T13:00:16Z"'),
        (Row '2026-12-08T13:00:17+00:00' '' 0),
        ((Row '2026-12-08T13:00:18+00:00').Replace('"processId":4242','"processId":"abc"')),
        ((Row '2026-12-08T13:00:19+00:00').Replace('"processId":4242','"processId":[1]')),
        ((Row '2026-12-08T13:00:20+00:00').Replace('"processId":4242','"processId":true')),
        ((Row '2026-12-08T13:00:21+00:00').Replace('"sequence":','"sequence":-1,"x":')),
        ((Row '2026-12-08T13:00:22+00:00').Replace($digest,$digest.ToLowerInvariant())),
        ((Row '2026-12-08T13:00:23+00:00').Replace(',"deploymentDigest":"'+$digest+'"','')),
        ((Row '2026-12-08T13:00:24+00:00').Replace('"timestamp":"2026-12-08T13:00:24+00:00"','"timestamp":""')),
        ((Row '2026-12-08T13:00:25+00:00').Replace('"value":72','"value":1e400')),
        ((Row '2026-12-08T13:00:26+00:00').Replace('"value":72','"value":123456789012345678901234567890')),
        ((Row '2026-12-08T13:00:27+00:00').Replace('"quality":"cpu_available"',"'quality':'single'")),
        ((Row '2026-12-08T13:00:28+00:00').Replace('cpu_available','line'+[char]13+'split')),
        ((Row '2026-12-08T13:00:29+00:00').Replace('cpu_available','tab'+[char]9+'raw')),
        ([string][char]0xFEFF+(Row '2026-12-08T13:00:30+00:00')),
        ([string][char]0xA0+(Row '2026-12-08T13:00:31+00:00')),
        (Row '2026-12-08T13:00:32+00:00' ',"deep":[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[1]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]'),
        (Row '2026-12-08T23:59:59.9999999+00:00'),
        ''
    )),
    (Day '20261209' @((Row '2026-12-09T00:00:00+00:00'),(Row '2026-12-09T11:59:00+00:00'),(Row '2026-12-09T12:00:01.999+00:00'),(Row '2026-12-09T12:00:03+00:00'),(Row '2026-12-09T11:59:59+00:00')) -NoFinalNewline),
    (Day '20261210' @('{"partial":') -NoFinalNewline),
    [pscustomobject]@{BaseName='20261211';Bytes=[byte[]]::new(0)}
)
$bomDay=Day '20261208' @((Row '2026-12-08T14:00:00+00:00'),(Row '2026-12-08T14:00:01+00:00')) -Bom
$cr=[string][char]13
$endings=Day '20261208' @(
    ((Row '2026-12-08T15:00:00+00:00')+$cr),
    ((Row '2026-12-08T15:00:01+00:00')+$cr+$cr),
    ($cr+(Row '2026-12-08T15:00:02+00:00')),
    ((Row '2026-12-08T15:00:03+00:00')+$cr+(Row '2026-12-08T15:00:04+00:00')),
    ((Row '2026-12-08T15:00:05+00:00').Replace('cpu_available','a'+[char]0x2028+'b'+[char]0x85+'c'+[char]0x0C+'d')),
    ((Row '2026-12-08T15:00:06+00:00')+$cr)
)
$bulkLines=[Collections.Generic.List[string]]::new()
$start=[DateTimeOffset]::Parse('2026-12-08T00:00:00+00:00')
for($i=0;$i -lt 1500;$i++){
    $line=Row ($start.AddSeconds($i*50).ToString('yyyy-MM-ddTHH:mm:ss.ffffffzzz'))
    if($i%97 -eq 5){$line=$line.Substring(0,40)}
    if($i%211 -eq 7){$line='['+$line+']'}
    $bulkLines.Add($line)
}
$bulk=@((Day '20261208' $bulkLines.ToArray()),(Day '20261209' @($bulkLines[0].Replace('2026-12-08','2026-12-09'))))

# Line breaks of every kind next to each other, so that small chunks end at each position.
$lf=[string][char]10
$mixedText=(Row '2026-12-08T16:00:00+00:00')+$cr+$lf+(Row '2026-12-08T16:00:01+00:00')+$cr+(Row '2026-12-08T16:00:02+00:00')+$lf+$cr+$lf+$cr+$cr+$lf+$lf+(Row '2026-12-08T16:00:03+00:00')+$cr+$cr+$cr+(Row '2026-12-08T16:00:04+00:00')+$lf+$lf
$mixed=[pscustomobject]@{BaseName='20261208';Bytes=[Text.UTF8Encoding]::new($false).GetBytes($mixedText)}
# Lines longer than a chunk, ended by LF, CR and CRLF, including one over 1 MiB (the production chunk size).
$longText=(Row '2026-12-08T16:30:00+00:00')+$lf+('x'*200000)+$cr+(Row '2026-12-08T16:30:01+00:00')+$cr+$lf+('y'*70001)+$cr+$lf+(Row '2026-12-08T16:30:02+00:00')+$lf+('z'*1100000)+$lf+(Row '2026-12-08T16:30:03+00:00')+$lf+('w'*65537)+$cr+$cr+(Row '2026-12-08T16:30:04+00:00')+$lf
$long=[pscustomobject]@{BaseName='20261208';Bytes=[Text.UTF8Encoding]::new($false).GetBytes($longText)}
$fixtures=[ordered]@{edge=$days;bom=@($bomDay);endings=@($endings);mixed=@($mixed);long=@($long);bulk=$bulk;none=@()}
foreach($name in $fixtures.Keys){
    foreach($max in 1,3,360,2000){
        $expected=Read-HardenedOracle $fixtures[$name] $observedAt $cutoff $max
        $actual=Read-NewHistory $fixtures[$name] $observedAt $cutoff $max
        $diff=Compare-History $expected $actual
        Check ("differential_{0}_max{1}" -f $name,$max) ($null -eq $diff) ([pscustomobject]@{difference=$diff;matched=$expected.matched;returned=$expected.returned;invalidLines=$expected.invalidLines;newMatched=$actual.matched;newReturned=$actual.returned;newInvalidLines=$actual.invalidLines})
    }
}
# Chunk boundaries: the reader splits at most ChunkChars characters at a time (1 MiB in production).
foreach($name in 'edge','endings','mixed','long','bulk'){
    $expected=Read-HardenedOracle $fixtures[$name] $observedAt $cutoff 2000
    foreach($chunk in 1,2,3,5,64,4096,65537,70000,1048576){
        $actual=Read-NewHistory $fixtures[$name] $observedAt $cutoff 2000 $chunk
        $diff=Compare-History $expected $actual
        Check ("chunked_{0}_chars{1}" -f $name,$chunk) ($null -eq $diff) ([pscustomobject]@{difference=$diff;matched=$expected.matched;invalidLines=$expected.invalidLines;newMatched=$actual.matched;newInvalidLines=$actual.invalidLines})
    }
}
$longOracle=Read-OracleHistory @($long) $observedAt $cutoff 2000
Check 'fixture_long_lines_counted' ($longOracle.matched -eq 5 -and $longOracle.invalidLines -eq 5) ([pscustomobject]@{matched=$longOracle.matched;invalidLines=$longOracle.invalidLines})
$mixedOracle=Read-OracleHistory @($mixed) $observedAt $cutoff 2000
Check 'fixture_mixed_breaks_counted' ($mixedOracle.matched -eq 5 -and $mixedOracle.invalidLines -eq 7) ([pscustomobject]@{matched=$mixedOracle.matched;invalidLines=$mixedOracle.invalidLines})
# Identities that 0.3.0 accepted but the collector never writes; 0.3.1 counts them as invalid lines.
$weakLines=@(
    ('['+(Row '2026-12-08T17:00:00+00:00')+']'),
    ((Row '2026-12-08T17:00:01+00:00').Replace('"processId":4242','"processId":"abc"')),
    ((Row '2026-12-08T17:00:02+00:00').Replace('"processId":4242','"processId":[1]')),
    ((Row '2026-12-08T17:00:03+00:00').Replace('"processId":4242','"processId":true')),
    ((Row '2026-12-08T17:00:04+00:00').Replace('"processId":4242','"processId":4242.5')),
    ((Row '2026-12-08T17:00:05+00:00').Replace('"processId":4242','"processId":99999999999999999999')),
    ((Row '2026-12-08T17:00:06+00:00').Replace('"sequence":','"sequence":"7","x":')),
    ((Row '2026-12-08T17:00:07+00:00').Replace('"sequence":','"sequence":2.0,"x":')),
    ((Row '2026-12-08T17:00:08+00:00').Replace('"deploymentDigest":"'+$digest+'"','"deploymentDigest":["'+$digest+'"]'))
)
$weak=Day '20261208' (@((Row '2026-12-08T16:59:59+00:00'))+$weakLines)
$weakOld=Read-OracleHistory @($weak) $observedAt $cutoff 2000
$weakNew=Read-NewHistory @($weak) $observedAt $cutoff 2000
Check 'hardening_rejects_loose_identities' ($weakOld.matched -eq $weakLines.Count+1 -and $weakOld.invalidLines -eq 0 -and $weakNew.matched -eq 1 -and $weakNew.invalidLines -eq $weakLines.Count -and $weakNew.samples[0].timestamp -ceq '2026-12-08T16:59:59+00:00') ([pscustomobject]@{oldMatched=$weakOld.matched;oldInvalid=$weakOld.invalidLines;newMatched=$weakNew.matched;newInvalid=$weakNew.invalidLines})
$edgeHardened=Read-HardenedOracle $days $observedAt $cutoff 2000
$edgeOld=Read-OracleHistory $days $observedAt $cutoff 2000
# The edge fixture has four such lines (array root, processId "abc", [1] and true).
Check 'hardening_changes_only_loose_identities_in_edge' ($edgeOld.matched-$edgeHardened.matched -eq 4 -and $edgeHardened.invalidLines-$edgeOld.invalidLines -eq 4) ([pscustomobject]@{oldMatched=$edgeOld.matched;newMatched=$edgeHardened.matched})
# Known and unchanged: Newtonsoft reads 010 as octal 8 and 0x1F as hex 31, so both versions accept them.
$literal=Day '20261208' @(((Row '2026-12-08T17:30:00+00:00').Replace('"processId":4242','"processId":010')),((Row '2026-12-08T17:30:01+00:00').Replace('"processId":4242','"processId":0x1F')))
$literalOld=Read-OracleHistory @($literal) $observedAt $cutoff 2000
$literalNew=Read-NewHistory @($literal) $observedAt $cutoff 2000
Check 'lenient_integer_literals_unchanged' ($literalOld.matched -eq 2 -and $literalNew.matched -eq 2 -and $literalNew.samples[0].processId -eq 8 -and $literalNew.samples[1].processId -eq 31)
$canonical=Day '20261208' @((Row '2026-12-08T18:00:00+00:00'),(Row '2026-12-08T18:00:01+00:00'),(Row '2026-12-08T18:00:02.5+00:00'))
$canonicalOld=Read-OracleHistory @($canonical) $observedAt $cutoff 2000
Check 'hardening_keeps_collector_records' ($null -eq (Compare-History $canonicalOld (Read-NewHistory @($canonical) $observedAt $cutoff 2000)) -and $canonicalOld.matched -eq 3)
$edgeOracle=Read-OracleHistory $days $observedAt $cutoff 2000
Check 'fixture_exercises_invalid_and_valid' ($edgeOracle.invalidLines -ge 30 -and $edgeOracle.matched -ge 8 -and $edgeOracle.truncated -eq $false) ([pscustomobject]@{matched=$edgeOracle.matched;invalidLines=$edgeOracle.invalidLines;acceptedTimestamps=@($edgeOracle.samples|ForEach-Object {[string]$_.timestamp})})
Check 'fixture_has_exact_limit_line' ($edge.Length -eq 65536)
Check 'oracle_keeps_string_timestamps' (@($edgeOracle.samples|Where-Object {$_.timestamp -isnot [string]}).Count -eq 0)

$badUtf8=[pscustomobject]@{BaseName='20261208';Bytes=[byte[]]@(0x7B,0xFF,0x7D,0x0A)}
$oldFailed=$false;$newFailed=$false
try{$null=Read-OracleHistory @($badUtf8) $observedAt $cutoff 360}catch{$oldFailed=$true}
try{$null=Read-NewHistory @($badUtf8) $observedAt $cutoff 360}catch{$newFailed=$true}
Check 'invalid_utf8_fails_closed_in_both' ($oldFailed -and $newFailed)

$results.ToArray()|ConvertTo-Json -Depth 4|Set-Content (Join-Path $base 'results.json') -Encoding utf8
$results.ToArray()|Select-Object test,pass|ConvertTo-Json -Compress
if(@($results|Where-Object {-not $_.pass}).Count){exit 1}
exit 0
