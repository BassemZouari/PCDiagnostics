param([string]$Dotnet='dotnet')
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
Push-Location $root
try{
    $project=Join-Path $root 'tests/collector-history/HistoryTests.csproj'
    $config=Join-Path $root 'src/collector/NuGet.Config'
    & $Dotnet build $project -c Release --disable-build-servers "-p:RestoreConfigFile=$config"
    if($LASTEXITCODE -ne 0){throw 'Collector test build failed'}
    $raw=& $Dotnet (Join-Path $root 'tests/collector-history/bin/Release/net10.0/HistoryTests.dll')
    $code=$LASTEXITCODE
    New-Item -ItemType Directory -Force (Join-Path $root 'artifacts')|Out-Null
    $raw|Set-Content (Join-Path $root 'artifacts/history-journal-results.json') -Encoding utf8
    $raw
    if($code -ne 0){throw 'Collector history and safety tests failed'}
}finally{Pop-Location}
