# Read-only entrypoint for dedicated managed qualification stores.
param([Parameter(Mandatory)][string]$Root,[Parameter(Mandatory)][string]$ReaderSid)
$ErrorActionPreference='Stop'
try{
    foreach($file in 'release-contract.ps1','deployment-store.ps1','managed-runtime.ps1','managed-reader.ps1'){. (Join-Path $PSScriptRoot $file)}
    $result=Get-ManagedRead $Root $ReaderSid
    $result|ConvertTo-Json -Depth 20 -Compress
    if(-not $result.fresh){exit 2}
    exit 0
}catch{
    [pscustomobject]@{fresh=$false;state='error';errorType=$_.Exception.GetBaseException().GetType().Name}|ConvertTo-Json -Compress
    exit 1
}
