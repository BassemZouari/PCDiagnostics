# Ordinary-user launcher template. Replace @PAYLOAD_DIGEST@ with the qualified
# immutable package digest before activation. No task changes or elevation.
[CmdletBinding()]
param(
    [Parameter(Position=0)][ValidateSet('help','status','cpu','memory','gpu','storage','network','processes','events','sensors','history','diagnose','throttling','smart')][string]$Mode='status',
    [ValidateRange(1,10080)][int]$Minutes=60,
    [ValidateRange(1,2000)][int]$MaxSamples=360,
    [ValidateRange(1,100)][int]$Top=10,
    [ValidateRange(1,168)][int]$Hours=24,
    [ValidateSet('','Cpu','GpuNvidia','GpuIntel','GpuAmd','Memory','Storage','Battery')][string]$HardwareType='',
    [ValidateRange(1,10)][int]$SampleSeconds=2,
    [ValidateRange(0,300)][int]$DeadlineSeconds=0,
    [ValidateScript({-not [string]::IsNullOrWhiteSpace($_)})][string]$ManagedRoot=''
)
$ErrorActionPreference='Stop'
$root=Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'PCDiagnostics-Managed'
$digest='@PAYLOAD_DIGEST@'
if($digest -cnotmatch '^[0-9A-F]{64}$'){throw 'Unconfigured managed reader'}
if($PSBoundParameters.ContainsKey('ManagedRoot')){
    if($ManagedRoot -cne $root){throw 'The production launcher is pinned to the managed production store'}
    [void]$PSBoundParameters.Remove('ManagedRoot')
}
$target=Join-Path $root ('payloads/'+$digest+'/cli/pcdiag.ps1')
if(-not [IO.File]::Exists($target)){throw 'Pinned managed reader unavailable; no legacy fallback'}
& $target @PSBoundParameters -ManagedRoot $root
exit $LASTEXITCODE
