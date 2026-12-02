param([string]$Dotnet='dotnet')
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
Push-Location $root
try {
    $project=Join-Path $root 'src/collector/Collector.csproj'
    $output=Join-Path $root 'artifacts/collector'
    $config=Join-Path $root 'src/collector/NuGet.Config'
    & $Dotnet --version
    if($LASTEXITCODE -ne 0){throw 'SDK unavailable'}
    & $Dotnet build $project -c Release -o $output --disable-build-servers "-p:RestoreConfigFile=$config"
    if($LASTEXITCODE -ne 0){throw 'Build failed'}
    Copy-Item (Join-Path $root 'src/collector/pcdiag.ps1') (Join-Path $output 'pcdiag.ps1')
    & (Join-Path $PSScriptRoot 'build-cli.ps1')
}finally{Pop-Location}
