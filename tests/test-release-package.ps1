param([Parameter(Mandatory)][string]$Archive,[Parameter(Mandatory)][string]$ExpectedSha256)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
. (Join-Path $root 'scripts/release-contract.ps1')
$verified=Get-VerifiedRelease -Archive $Archive -ExpectedSha256 $ExpectedSha256
$base=Join-Path $root ('artifacts/package-contract-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $base|Out-Null
$results=[Collections.Generic.List[object]]::new()
function Check([string]$name,[bool]$pass){$results.Add([pscustomobject]@{test=$name;pass=$pass})}
function Reject([string]$name,[string]$path,[string]$hash,[string]$message){
    try{$null=Get-VerifiedRelease -Archive $path -ExpectedSha256 $hash;Check $name $false}
    catch{Check $name ($_.Exception.Message -like ('*'+$message+'*'))}
}
function Mutant([string]$name,[scriptblock]$change){
    $path=Join-Path $base ($name+'.zip')
    Copy-Item -LiteralPath $Archive -Destination $path
    $zip=[IO.Compression.ZipFile]::Open($path,[IO.Compression.ZipArchiveMode]::Update)
    try{& $change $zip}finally{$zip.Dispose()}
    $path
}
Check 'valid_package' ($verified.manifest.files.Count -eq 13 -and $verified.archiveSha256 -eq $ExpectedSha256)
Reject 'incorrect_external_digest' $Archive ('0'*64) 'Archive SHA256 mismatch'
$p=Mutant 'traversal' {param($z) $z.GetEntry('cli/pcdiag.ps1').Delete();$e=$z.CreateEntry('../escape.ps1');$s=$e.Open();try{$s.WriteByte(1)}finally{$s.Dispose()}}
Reject 'path_traversal_rejected' $p (Get-FileHash $p).Hash 'Unexpected or duplicate entry'
$p=Mutant 'duplicate' {param($z) $z.GetEntry('cli/pcdiag.ps1').Delete();$e=$z.CreateEntry('collector/pcdiag.ps1');$s=$e.Open();try{$s.WriteByte(1)}finally{$s.Dispose()}}
Reject 'duplicate_entry_rejected' $p (Get-FileHash $p).Hash 'Unexpected or duplicate entry'
$p=Mutant 'case' {param($z) $z.GetEntry('cli/pcdiag.ps1').Delete();$e=$z.CreateEntry('CLI/pcdiag.ps1');$s=$e.Open();try{$s.WriteByte(1)}finally{$s.Dispose()}}
Reject 'case_variant_rejected' $p (Get-FileHash $p).Hash 'Unexpected or duplicate entry'
$p=Mutant 'missing' {param($z) $z.GetEntry('cli/pcdiag.ps1').Delete()}
Reject 'missing_payload_rejected' $p (Get-FileHash $p).Hash 'Unexpected entry count'
$p=Mutant 'tampered' {param($z) $e=$z.GetEntry('cli/pcdiag.ps1');$s=$e.Open();try{$s.Position=0;$s.WriteByte(88)}finally{$s.Dispose()}}
Reject 'tampered_payload_rejected_even_with_new_archive_hash' $p (Get-FileHash $p).Hash 'Payload integrity mismatch'
$p=Mutant 'oversized' {param($z) $z.GetEntry('cli/pcdiag.ps1').Delete();$e=$z.CreateEntry('cli/pcdiag.ps1');$s=$e.Open();try{$s.Write([byte[]]::new(8MB+1))}finally{$s.Dispose()}}
Reject 'oversized_entry_rejected' $p (Get-FileHash $p).Hash 'Entry size outside limit'
$p=Mutant 'manifest' {param($z) $z.GetEntry('manifest.json').Delete();$e=$z.CreateEntry('manifest.json');$s=$e.Open();try{$s.Write([Text.Encoding]::UTF8.GetBytes('{"schemaVersion":2}'))}finally{$s.Dispose()}}
Reject 'invalid_manifest_rejected' $p (Get-FileHash $p).Hash 'Invalid manifest identity'
$results.ToArray()|ConvertTo-Json -Depth 4|Set-Content (Join-Path $base 'results.json') -Encoding utf8
$results.ToArray()|ConvertTo-Json -Compress
if(@($results|Where-Object {-not $_.pass}).Count){exit 1}
exit 0
