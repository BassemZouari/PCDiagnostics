# Ordinary-user integration: read a selected, already qualified store without mutations.
# -HistoryMinutes bounds history reads on stores with many days of history (provider deadline).
# -LegacyStopped: after production cutover the legacy collector is disabled, so its route is stale.
param([Parameter(Mandatory)][string]$ManagedRoot,[switch]$ExpectLive,[string]$ExpectedDigest,[ValidateRange(1,10080)][int]$HistoryMinutes=10080,[switch]$LegacyStopped)
$ErrorActionPreference='Stop'
$repo=Split-Path $PSScriptRoot
$cli=Join-Path $repo 'artifacts/cli/pcdiag.ps1'
$schema=Join-Path $repo 'schemas/diagnostic-v1.schema.json'
. (Join-Path $repo 'scripts/managed-read-definitions.ps1')
. ([scriptblock]::Create((Get-ManagedReadDefinitions $repo)))
$sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$ManagedRoot=Assert-DeploymentRootName $ManagedRoot
Assert-ProtectedObject $ManagedRoot $sid $true
$checks=[Collections.Generic.List[object]]::new()
function Check([string]$Name,[bool]$Pass){
    $checks.Add([pscustomobject]@{test=$Name;pass=$Pass})
    if(-not $Pass){Write-Host ('FAIL '+$Name)}
}
function Report([string]$Mode,[string]$Target,[int]$Max=2000){
    $raw=& $cli $Mode -ManagedRoot $Target -Minutes $HistoryMinutes -MaxSamples $Max
    $code=$LASTEXITCODE
    $valid=$raw|Test-Json -SchemaFile $schema -ErrorAction Stop
    [pscustomobject]@{code=$code;valid=$valid;data=($raw|ConvertFrom-Json -DateKind String)}
}
$tokens=$null;$errors=$null
$ast=[System.Management.Automation.Language.Parser]::ParseFile($cli,[ref]$tokens,[ref]$errors)
$names=@($ast.FindAll({param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst]},$true)|ForEach-Object Name)
Check 'only_read_only_contract_is_bundled' ($errors.Count -eq 0 -and $names -contains 'Get-ManagedRead' -and @($names|Where-Object {$_ -in 'New-DeploymentRoot','Invoke-DeploymentTransaction','Register-ProtectedQualificationTask','Invoke-ManagedHandoff','Install-ProtectedRecoverySupervisor','Remove-VerifiedInactivePayload'}).Count -eq 0)
$r=Report history $ManagedRoot
$h=$r.data.sections.history.data
Check 'managed_history_uses_selected_store' ($r.valid -and $r.code -in 0,2 -and $r.data.version -eq '0.3.0' -and $h.source -eq 'protected managed collector history' -and $h.history.returned -gt 0 -and $h.history.invalidLines -eq 0)
Check 'managed_history_digest_attribution' (@($h.history.samples|Where-Object {$_.deploymentDigest -cnotmatch '^[0-9A-F]{64}$'}).Count -eq 0)
$r=Report history $ManagedRoot 1
$h=$r.data.sections.history.data.history
Check 'managed_history_cap_propagates' ($r.valid -and $r.code -in 0,2 -and $h.returned -eq 1 -and $h.truncated -eq ($h.matched -gt 1))
$r=Report sensors $ManagedRoot
if($ExpectLive){
    $d=$r.data.sections.hardware.data
    $read=Get-ManagedRead $ManagedRoot $sid
    Check 'live_managed_sensors_identity' ($r.valid -and $r.code -in 0,2 -and $d.fresh -and $d.source -eq 'protected managed LibreHardwareMonitor/PawnIO collector' -and $d.deploymentDigest -ceq $ExpectedDigest -and $read.fresh -and $d.deploymentGeneration -eq $read.generation -and $d.collectorPid -eq $read.processId -and $d.count -gt 0)
    $r=Report status $ManagedRoot
    Check 'managed_status_combines_os_and_selected_hardware' ($r.valid -and $r.code -in 0,2 -and $r.data.sections.hardware.data.fresh -and $r.data.sections.hardware.data.deploymentDigest -ceq $ExpectedDigest -and $r.data.sections.os.state -in 'ok','partial')
}else{
    Check 'inactive_managed_target_fails_closed' ($r.valid -and $r.code -eq 1 -and $r.data.sections.hardware.state -eq 'error' -and -not $r.data.sections.hardware.data)
    $r=Report status $ManagedRoot
    Check 'inactive_managed_status_never_falls_back' ($r.valid -and $r.code -eq 2 -and $r.data.sections.hardware.state -eq 'error' -and $r.data.sections.os.state -in 'ok','partial')
}
$r=Report sensors (Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'PCDiagnostics')
Check 'legacy_root_rejected_as_managed_target' ($r.valid -and $r.code -eq 1 -and $r.data.sections.hardware.state -eq 'error' -and -not $r.data.sections.hardware.data)
$raw=& $cli sensors
$code=$LASTEXITCODE;$legacy=$raw|ConvertFrom-Json -DateKind String
$legacyFreshAsExpected=if($LegacyStopped){$legacy.sections.hardware.state -eq 'stale' -and -not $legacy.sections.hardware.data.fresh}else{[bool]$legacy.sections.hardware.data.fresh}
Check 'default_legacy_route_unchanged' ($code -in 0,2 -and $legacyFreshAsExpected -and $legacy.sections.hardware.data.source -eq 'protected LibreHardwareMonitor/PawnIO collector' -and -not $legacy.sections.hardware.data.deploymentGeneration)
$bad=& (Join-Path $PSHOME 'pwsh.exe') -NoProfile -NonInteractive -File $cli -Mode sensors -ManagedRoot ' ' 2>&1
Check 'explicit_blank_managed_target_rejected' ($LASTEXITCODE -ne 0)
$checks.ToArray()|ConvertTo-Json -Compress
if(@($checks|Where-Object {-not $_.pass}).Count){exit 1}
exit 0
