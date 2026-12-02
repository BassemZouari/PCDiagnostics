param([string]$Archive)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
$cache=Join-Path $root '.cache'
$target=Join-Path $root 'src/release'
$expected='29739C4959B01B348FDDAD87664066634BCFD4F46E9BF41E4E916C318BCFDB99'
New-Item -ItemType Directory -Force $cache|Out-Null
if(-not $Archive){
    $Archive=Join-Path $cache 'LibreHardwareMonitor.NET.10.zip'
    if(-not (Test-Path -LiteralPath $Archive)){
        $tmp=$Archive+'.download'
        Invoke-WebRequest 'https://github.com/LibreHardwareMonitor/LibreHardwareMonitor/releases/download/v0.9.6/LibreHardwareMonitor.NET.10.zip' -OutFile $tmp -TimeoutSec 120
        if((Get-FileHash -LiteralPath $tmp).Hash -ne $expected){throw 'Download digest mismatch'}
        Move-Item -LiteralPath $tmp -Destination $Archive
    }
}
if((Get-FileHash -LiteralPath $Archive).Hash -ne $expected){throw 'Archive digest mismatch'}
if(Test-Path -LiteralPath $target){throw 'Dependency directory already exists; use a clean checkout or independently verify its contents'}
Expand-Archive -LiteralPath $Archive -DestinationPath $target
'Verified upstream archive and extracted dependencies.'
