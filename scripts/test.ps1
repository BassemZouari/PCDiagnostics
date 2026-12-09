param([switch]$LiveOriginalHardware)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
New-Item -ItemType Directory -Force (Join-Path $root 'artifacts')|Out-Null
& (Join-Path $PSScriptRoot 'build-cli.ps1')
$cases=[ordered]@{
    'test-contract.ps1'='unified-cli-contract-tests'
    'test-extended-contract.ps1'='unified-cli-extended-tests'
    'test-schema-build.ps1'='schema-build-results.json'
    'test-job-lifecycle.ps1'='job-lifecycle-tests'
    'test-report-deadline.ps1'='report-deadline-tests'
    'test-history-reader.ps1'='history-reader-tests'
}
if($LiveOriginalHardware){$cases['test-live.ps1']='unified-cli-live-tests'}
foreach($case in $cases.Keys){
    $path=Join-Path $root ('artifacts/'+$cases[$case])
    if(Test-Path -LiteralPath $path){Move-Item -LiteralPath $path -Destination ($path+'-'+[guid]::NewGuid().ToString('N'))}
    & (Join-Path $PSHOME 'pwsh.exe') -NoProfile -NonInteractive -File (Join-Path $root ('tests/'+$case))
    if($LASTEXITCODE -ne 0){throw "Test failed: $case"}
}
