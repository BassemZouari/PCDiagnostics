param([Parameter(Mandatory)][string]$Archive,[string]$Dotnet='dotnet')
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
. (Join-Path $PSScriptRoot 'release-contract.ps1')
if(-not $IsWindows -or [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture -ne [Runtime.InteropServices.Architecture]::X64){throw 'Windows x64 packaging host required'}
$Archive=(Resolve-Path -LiteralPath $Archive).Path
Push-Location $root
try{
    if(@(git status --porcelain).Count){throw 'Package only from a clean committed source tree'}
    $revision=git rev-parse HEAD
    if($LASTEXITCODE -ne 0 -or $revision -cnotmatch '^[0-9a-f]{40}$'){throw 'Git revision unavailable'}
    $out=Join-Path $root ('artifacts/release/'+$revision+'/'+[guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force $out|Out-Null
    $sourceZip=Join-Path $out 'source.zip'
    git archive --format=zip --output=$sourceZip $revision
    if($LASTEXITCODE -ne 0){throw 'Source archive failed'}
    $tree=Join-Path $out 'source'
    Expand-Archive -LiteralPath $sourceZip -DestinationPath $tree
    & (Join-Path $tree 'scripts/fetch-dependencies.ps1') -Archive $Archive | Out-Host
    & (Join-Path $tree 'scripts/build.ps1') -Dotnet $Dotnet | Out-Host
    $payload=[ordered]@{}
    $manifestFiles=@(foreach($name in $script:ReleaseFiles){
        $path=Join-Path $tree ('artifacts/'+$name)
        $bytes=[IO.File]::ReadAllBytes($path)
        $payload[$name]=$bytes
        [ordered]@{path=$name;length=$bytes.Length;sha256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))}
    })
    $manifest=[ordered]@{
        schemaVersion=1;packageVersion='0.3.0-rc.1';sourceRevision=$revision;sdkVersion='10.0.404'
        upstreamArchiveSha256='29739C4959B01B348FDDAD87664066634BCFD4F46E9BF41E4E916C318BCFDB99'
        files=$manifestFiles
    }
    $payload['manifest.json']=[Text.UTF8Encoding]::new($false).GetBytes(($manifest|ConvertTo-Json -Depth 10 -Compress))
    $zipPath=Join-Path $out 'PCDiagnostics-0.3.0-rc.1-win-x64.zip'
    $file=[IO.File]::Open($zipPath,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try{
        $zip=[IO.Compression.ZipArchive]::new($file,[IO.Compression.ZipArchiveMode]::Create,$true)
        try{
            foreach($name in @('manifest.json')+$script:ReleaseFiles){
                $e=$zip.CreateEntry($name,[IO.Compression.CompressionLevel]::NoCompression)
                $e.LastWriteTime=[DateTimeOffset]::new(2000,1,1,0,0,0,[TimeSpan]::Zero)
                $e.ExternalAttributes=0
                $stream=$e.Open()
                try{$stream.Write($payload[$name])}finally{$stream.Dispose()}
            }
        }finally{$zip.Dispose()}
    }finally{$file.Dispose()}
    $hash=(Get-FileHash $zipPath -Algorithm SHA256).Hash
    $verified=Get-VerifiedRelease -Archive $zipPath -ExpectedSha256 $hash
    [pscustomobject]@{path=$zipPath;sha256=$hash;sourceRevision=$revision;files=$verified.manifest.files.Count;length=(Get-Item $zipPath).Length}
}finally{Pop-Location}
