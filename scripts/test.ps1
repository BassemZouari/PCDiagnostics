param([switch]$LiveOriginalHardware)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
New-Item -ItemType Directory -Force (Join-Path $root 'artifacts')|Out-Null
$cases=@('test-contract.ps1','test-extended-contract.ps1')
if($LiveOriginalHardware){$cases+='test-live.ps1'}
foreach($case in $cases){
    # Preserve prior test evidence instead of overwriting.
    $name=switch($case){'test-contract.ps1'{'unified-cli-0.2.0-contract-tests'} 'test-extended-contract.ps1'{'unified-cli-0.2.0-extended-tests'} 'test-live.ps1'{'unified-cli-0.2.0-live-tests'}}
    $dir=Join-Path $root ('artifacts/'+$name)
    if(Test-Path -LiteralPath $dir){Move-Item -LiteralPath $dir -Destination ($dir+'-'+[guid]::NewGuid().ToString('N'))}
    & (Join-Path $PSHOME 'pwsh.exe') -NoProfile -NonInteractive -File (Join-Path $root ('tests/'+$case))
    if($LASTEXITCODE -ne 0){throw "Test failed: $case"}
}
