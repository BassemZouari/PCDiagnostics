# Read-only namespace and production-start exclusion contract tests.
$ErrorActionPreference='Stop'
$repo=Split-Path $PSScriptRoot
. (Join-Path $repo 'scripts/deployment-store.ps1')
. (Join-Path $repo 'scripts/managed-runtime.ps1')
$base=[Environment]::GetFolderPath('ProgramFiles')
$root=Join-Path $base 'PCDiagnostics-Managed'
$qual=Join-Path $base 'PCDiagnostics-Deployment-Qualification-0123456789ab'
$checks=[Collections.Generic.List[object]]::new()
function Check([string]$name,[bool]$pass){$checks.Add([pscustomobject]@{test=$name;pass=$pass});if(-not $pass){throw ('Failed: '+$name)}}
function Reject([string]$name,[scriptblock]$op,[string]$reason){try{$null=& $op}catch{Check $name ($_.Exception.Message -like ('*'+$reason+'*'));return};Check $name $false}
Check 'exact_stable_root' ((Assert-DeploymentRootName $root) -ceq $root -and (Test-ProductionRoot $root))
Check 'qualification_root_preserved' ((Assert-DeploymentRootName $qual) -ceq $qual -and -not (Test-ProductionRoot $qual))
Check 'distinct_task_names' ((Get-QualificationTaskName $root) -ceq 'PCDiagnostics-Managed-Collector' -and (Get-RecoveryTaskName $root) -ceq 'PCDiagnostics-Managed-Recovery' -and (Get-QualificationTaskName $qual) -ceq 'PCDiagnostics-Qualification-0123456789ab' -and (Get-RecoveryTaskName $qual) -ceq 'PCDiagnostics-Recovery-0123456789ab')
Reject 'legacy_root_not_managed' {Assert-DeploymentRootName (Join-Path $base 'PCDiagnostics')} 'Only the stable managed root'
Reject 'lookalike_rejected' {Assert-DeploymentRootName (Join-Path $base 'PCDiagnostics-Managed-Other')} 'Only the stable managed root'
Reject 'wrong_ancestor_rejected' {Assert-DeploymentRootName (Join-Path ([IO.Path]::GetTempPath()) 'PCDiagnostics-Managed')} 'Only the stable managed root'
# Mock only external task/process/config observations inside this test process.
$script:legacyEnabled=$true;$script:legacyState='Ready';$script:workerCount=0;$script:configPresent=$true;$script:supervisorValid=$true;$script:otherLauncher=$false
function Get-ScheduledTask { [CmdletBinding()]param([string]$TaskPath);[pscustomobject]@{TaskName='PCDiagnostics-Collector';Settings=[pscustomobject]@{Enabled=$script:legacyEnabled};State=$script:legacyState;TaskPath='\'};if($script:otherLauncher){[pscustomobject]@{TaskName='other';TaskPath='\other\';Settings=[pscustomobject]@{Enabled=$true};Actions=@([pscustomobject]@{Execute='C:\other\PCDiagnostics.Collector.exe'})}} }
function Get-CollectorProcesses { for($i=0;$i -lt $script:workerCount;$i++){[pscustomobject]@{ExecutablePath='synthetic.exe'}} }
function Read-RecoveryConfiguration {param($Root,$ReaderSid) if($script:configPresent){[pscustomobject]@{schemaVersion=1}}}
function Assert-RecoveryTask {param($Root,$ReaderSid) if(-not $script:supervisorValid){throw 'Supervisor invalid'}}
Reject 'enabled_legacy_blocks_start' {Assert-ProductionStartAllowed $root 'fixture'} 'Legacy collector task must be disabled'
$script:legacyEnabled=$false;$script:legacyState='Running'
Reject 'running_disabled_legacy_blocks_start' {Assert-ProductionStartAllowed $root 'fixture'} 'Legacy collector task must be disabled'
$script:legacyState='Disabled';$script:otherLauncher=$true
Reject 'other_enabled_launcher_blocks_start' {Assert-ProductionStartAllowed $root 'fixture'} 'Another enabled collector launcher'
$script:otherLauncher=$false
$script:legacyState='Disabled';$script:workerCount=1
Reject 'other_collector_blocks_start' {Assert-ProductionStartAllowed $root 'fixture'} 'Another collector process'
$script:workerCount=0;$script:configPresent=$false
Reject 'missing_supervisor_blocks_start' {Assert-ProductionStartAllowed $root 'fixture'} 'Production recovery supervisor configuration required'
$script:configPresent=$true;$script:supervisorValid=$false
Reject 'invalid_supervisor_blocks_start' {Assert-ProductionStartAllowed $root 'fixture'} 'Supervisor invalid'
$script:supervisorValid=$true;$script:otherLauncher=$false;Assert-ProductionStartAllowed $root 'fixture'
Check 'quiescent_legacy_verified_supervisor_allows_start' $true
$script:legacyEnabled=$true;Assert-ProductionStartAllowed $qual 'fixture'
Check 'qualification_namespace_remains_independent' $true
$checks.ToArray()|ConvertTo-Json -Compress
