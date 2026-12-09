# Fixed release payload; package contents never determine extraction paths.
$script:ReleaseFiles=@(
    'collector/BlackSharp.Core.dll',
    'collector/DiskInfoToolkit.dll',
    'collector/HidSharp.dll',
    'collector/LibreHardwareMonitorLib.dll',
    'collector/PCDiagnostics.Collector.deps.json',
    'collector/PCDiagnostics.Collector.dll',
    'collector/PCDiagnostics.Collector.exe',
    'collector/PCDiagnostics.Collector.runtimeconfig.json',
    'collector/RAMSPDToolkit-NDD.dll',
    'collector/System.IO.Ports.dll',
    'collector/System.Management.dll',
    'collector/pcdiag.ps1',
    'cli/pcdiag.ps1'
)
function Get-VerifiedRelease {
    param([Parameter(Mandatory)][string]$Archive,
          [Parameter(Mandatory)][ValidatePattern('^[0-9A-Fa-f]{64}$')][string]$ExpectedSha256)
    $stream=[IO.File]::Open($Archive,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
    try{
        if($stream.Length -gt 16MB){throw 'Archive exceeds size limit'}
        $actual=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream))
        if($actual -ine $ExpectedSha256){throw 'Archive SHA256 mismatch'}
        $stream.Position=0
        $zip=[IO.Compression.ZipArchive]::new($stream,[IO.Compression.ZipArchiveMode]::Read,$true)
        try{
            $allowed=@('manifest.json')+$script:ReleaseFiles
            if($zip.Entries.Count -ne $allowed.Count){throw 'Unexpected entry count'}
            $entries=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
            foreach($e in $zip.Entries){
                if($e.FullName -cnotin $allowed -or $entries.ContainsKey($e.FullName)){throw 'Unexpected or duplicate entry'}
                if($e.Length -lt 1 -or $e.Length -gt 8MB -or ($e.FullName -ceq 'manifest.json' -and $e.Length -gt 64KB)){throw 'Entry size outside limit'}
                $entries.Add($e.FullName,$e)
            }
            if(($zip.Entries|Measure-Object Length -Sum).Sum -gt 16MB){throw 'Uncompressed payload exceeds limit'}
            $data=[ordered]@{}
            foreach($name in $allowed){
                if(-not $entries.ContainsKey($name)){throw 'Required entry missing'}
                $entry=$entries[$name];$input=$entry.Open()
                try{
                    $buffer=[byte[]]::new([int]$entry.Length)
                    $input.ReadExactly($buffer)
                    if($input.ReadByte() -ne -1){throw 'Unexpected decompressed size'}
                    $data[$name]=$buffer
                }finally{$input.Dispose()}
            }
            $manifest=[Text.UTF8Encoding]::new($false,$true).GetString($data['manifest.json'])|ConvertFrom-Json -AsHashtable
            if($manifest.schemaVersion -ne 1 -or $manifest.packageVersion -cnotin '0.3.0-rc.1','0.3.0-rc.2','0.3.0-rc.3','0.3.0-rc.4','0.3.0-rc.5','0.3.0-rc.6','0.3.0','0.3.1' -or $manifest.sourceRevision -cnotmatch '^[0-9a-f]{40}$' -or $manifest.sdkVersion -cne '10.0.404' -or $manifest.upstreamArchiveSha256 -cne '29739C4959B01B348FDDAD87664066634BCFD4F46E9BF41E4E916C318BCFDB99'){throw 'Invalid manifest identity'}
            if($manifest.files.Count -ne $script:ReleaseFiles.Count){throw 'Unexpected manifest file count'}
            $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            foreach($f in $manifest.files){
                if($f.path -cnotin $script:ReleaseFiles -or -not $seen.Add($f.path)){throw 'Unexpected manifest file'}
                $bytes=$data[$f.path]
                if($f.length -ne $bytes.Length -or $f.sha256 -cne [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))){throw 'Payload integrity mismatch'}
            }
            [pscustomobject]@{manifest=$manifest;archiveSha256=$actual;files=$data}
        }finally{$zip.Dispose()}
    }finally{$stream.Dispose()}
}
