# Run only under native elevation in a fresh dedicated qualification root.
param([Parameter(Mandatory)][string]$Root,[Parameter(Mandatory)][string]$ReaderSid,
      [Parameter(Mandatory)][string]$Archive1,[Parameter(Mandatory)][string]$Digest1,
      [Parameter(Mandatory)][string]$Archive2,[Parameter(Mandatory)][string]$Digest2)
$ErrorActionPreference='Stop'
. (Join-Path (Split-Path $PSScriptRoot) 'scripts/release-contract.ps1')
. (Join-Path (Split-Path $PSScriptRoot) 'scripts/deployment-store.ps1')
Assert-DeploymentAdministrator
if($Digest1 -ceq $Digest2){throw 'Distinct packages required'}
$results=[Collections.Generic.List[object]]::new()
function Check([string]$name,[bool]$pass){
    $results.Add([pscustomobject]@{test=$name;pass=$pass})
    if(-not $pass){throw ('Acceptance failed: '+$name)}
}
function Tx([string]$action,[long]$gen,[string]$archive,[string]$digest,[switch]$interrupt){
    Invoke-DeploymentTransaction -Root $Root -ReaderSid $ReaderSid -Action $action -ExpectedGeneration $gen -Archive $archive -Digest $digest -SimulateInterruptionBeforeCommit:$interrupt
}
function Reject([string]$name,[scriptblock]$action,[string]$reason){
    try{$null=& $action}catch{
        Check $name ($_.Exception.Message -like ('*'+$reason+'*'))
        return
    }
    Check $name $false
}
function State {Read-DeploymentState $Root $ReaderSid}
function Matches($s,[long]$gen,$active,$previous){$s.generation -eq $gen -and $s.active -ceq $active -and $s.previous -ceq $previous}
New-DeploymentRoot $Root $ReaderSid
Check 'protected_root_initialized' (Matches (State) 0 $null $null)
Reject 'legacy_root_rejected' {Assert-DeploymentRootName (Join-Path ([Environment]::GetFolderPath([Environment+SpecialFolder]::ProgramFiles)) 'PCDiagnostics')} 'Only dedicated qualification'
Reject 'missing_rollback_rejected' {Tx Rollback 0} 'No rollback target'
$s=Tx Install 0 $Archive1 $Digest1
Check 'install_rc1' (Matches $s 1 $Digest1 $null)
$s=Tx Install 1 $Archive1 $Digest1
Check 'idempotent_install' (Matches $s 1 $Digest1 $null)
Reject 'generation_conflict_rejected' {Tx Install 0 $Archive2 $Digest2} 'Deployment generation conflict'
Reject 'wrong_digest_rejected' {Tx Install 1 $Archive2 ('F'*64)} 'Archive SHA256 mismatch'
Check 'failed_digest_preserves_state' (Matches (State) 1 $Digest1 $null)
Reject 'interruption_before_commit' {Tx Install 1 $Archive2 $Digest2 -interrupt} 'Injected interruption'
Check 'interrupted_upgrade_preserves_old_active' (Matches (State) 1 $Digest1 $null)
Check 'staged_generation_verified' ((Assert-InstalledPayload $Root $ReaderSid $Digest2).packageVersion -eq '0.3.0-rc.2')
$s=Tx Install 1 $Archive2 $Digest2
Check 'resume_upgrade_rc2' (Matches $s 2 $Digest2 $Digest1)
$s=Tx Rollback 2
Check 'rollback_to_exact_rc1' (Matches $s 3 $Digest1 $Digest2)
$s=Tx Rollback 3
Check 'roll_forward_to_rc2' (Matches $s 4 $Digest2 $Digest1)
# Hold only this store's own lease; a second transaction must fail without writing.
$lease=[IO.File]::Open((Join-Path $Root 'deployment.lock'),[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
try{Reject 'concurrent_writer_rejected' {Tx Rollback 4} 'used by another process'}
finally{$lease.Dispose()}
Check 'lease_rejection_preserves_state' (Matches (State) 4 $Digest2 $Digest1)
# Add an unexpected inert file, then remove only that owned sentinel.
$extra=Join-Path $Root ('payloads/'+$Digest1+'/collector/unexpected.txt')
try{
    Write-DeploymentFile $extra ([byte[]]@(1))
    Reject 'unexpected_payload_rejected' {Tx Rollback 4} 'Unexpected payload content'
}finally{[IO.File]::Delete($extra)}
Check 'unexpected_file_preserves_state' (Matches (State) 4 $Digest2 $Digest1)
# Tamper with a disposable inactive script only, then restore exact bytes.
$target=Join-Path $Root ('payloads/'+$Digest1+'/cli/pcdiag.ps1')
$original=[IO.File]::ReadAllBytes($target)
try{
    [IO.File]::WriteAllBytes($target,[byte[]]@(65))
    Reject 'tampered_rollback_rejected' {Tx Rollback 4} 'Installed payload mismatch'
}finally{[IO.File]::WriteAllBytes($target,$original)}
Check 'tamper_rejection_preserves_state' (Matches (State) 4 $Digest2 $Digest1)
$s=Tx Uninstall 4
Check 'logical_uninstall' (Matches $s 5 $null $null)
Check 'verified_payloads_retained' ((Assert-InstalledPayload $Root $ReaderSid $Digest1).packageVersion -eq '0.3.0-rc.1' -and (Assert-InstalledPayload $Root $ReaderSid $Digest2).packageVersion -eq '0.3.0-rc.2')
$s=Tx Uninstall 5
Check 'idempotent_uninstall' (Matches $s 5 $null $null)
$s=Tx Install 5 $Archive2 $Digest2
Check 'reinstall_retained_generation' (Matches $s 6 $Digest2 $null)
$s=Tx Uninstall 6
Check 'final_fixture_inactive' (Matches $s 7 $null $null)
# Boundary fixture: temporarily replace only this store's own inactive state.
$statePath=Join-Path $Root 'state.json'
$originalState=[IO.File]::ReadAllBytes($statePath)
try{
    $exhausted=[ordered]@{schemaVersion=1;generation=[long]::MaxValue;active=$null;previous=$null}|ConvertTo-Json -Compress
    [IO.File]::WriteAllText($statePath,$exhausted)
    Reject 'exhausted_generation_rejected' {Tx Install ([long]::MaxValue) $Archive2 $Digest2} 'Deployment generation exhausted'
    Check 'exhausted_state_unchanged' (([IO.File]::ReadAllText($statePath)) -ceq $exhausted)
}finally{[IO.File]::WriteAllBytes($statePath,$originalState)}
# Protecting a child DACL with copied ACEs must fail the exact inherited policy.
$probe=Join-Path $Root 'acl-probe'
[IO.Directory]::CreateDirectory($probe)|Out-Null
try{
    $acl=Get-Acl -LiteralPath $probe;$acl.SetAccessRuleProtection($true,$true);Set-Acl -LiteralPath $probe -AclObject $acl
    Reject 'unexpected_child_acl_protection_rejected' {Assert-ProtectedObject $probe $ReaderSid} 'Unexpected ACL protection state'
}finally{[IO.Directory]::Delete($probe)}
Check 'final_state_preserved_after_boundary_checks' (Matches (State) 7 $null $null)
$results.ToArray()|ConvertTo-Json -Depth 4 -Compress
