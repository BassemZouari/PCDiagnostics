# Native-elevated, bounded fixture for a separate ordinary-user CLI test.
param([Parameter(Mandatory)][string]$Root,[Parameter(Mandatory)][string]$ReaderSid,
      [Parameter(Mandatory)][string]$Archive,[Parameter(Mandatory)][string]$Digest)
$ErrorActionPreference='Stop'
$repo=Split-Path $PSScriptRoot
foreach($file in 'release-contract.ps1','deployment-store.ps1','managed-runtime.ps1','managed-reader.ps1','managed-handoff.ps1'){
    . (Join-Path $repo ('scripts/'+$file))
}
Assert-DeploymentAdministrator
$verified=Get-VerifiedRelease -Archive $Archive -ExpectedSha256 $Digest
if($verified.manifest.packageVersion -cne '0.3.0-rc.5'){throw 'Expected RC5 package'}
New-DeploymentRoot $Root $ReaderSid
$state=Invoke-DeploymentTransaction -Root $Root -ReaderSid $ReaderSid -Action Install -ExpectedGeneration 0 -Archive $Archive -Digest $Digest
if($state.generation -ne 1 -or $state.active -cne $Digest){throw 'Unexpected activation state'}
$sample=$null
try{
    $sample=Invoke-ManagedHandoff -Root $Root -ReaderSid $ReaderSid -Action Start -ExpectedGeneration 1
    if(-not $sample.fresh -or $sample.digest -cne $Digest){throw 'Managed worker did not qualify'}
    # Bounded observation window; no user-writable signal or privileged reader invocation.
    Start-Sleep -Seconds 70
}finally{
    $record=Read-RuntimeRecord $Root $ReaderSid
    if($record -and $record.phase -eq 'running'){
        $null=Invoke-ManagedHandoff -Root $Root -ReaderSid $ReaderSid -Action Stop -ExpectedGeneration 1
    }elseif($record -and $record.phase -eq 'transitioning'){
        # Only the exact known task is removed; retain transition for operator reconciliation.
        if(@(Find-QualificationTask $Root).Count -eq 1){Remove-ManagedWorker $Root $ReaderSid $Digest}
        throw 'Interrupted fixture activation; retained for reconciliation'
    }
}
$state=Invoke-DeploymentTransaction -Root $Root -ReaderSid $ReaderSid -Action Uninstall -ExpectedGeneration 1
$null=Assert-InstalledPayload $Root $ReaderSid $Digest
if($state.generation -ne 2 -or $state.active -or @(Find-QualificationTask $Root).Count){throw 'Fixture cleanup incomplete'}
[pscustomobject]@{success=$true;sourceRevision=$verified.manifest.sourceRevision;digest=$Digest;workerPid=$sample.processId;generation=$state.generation;inactive=$true;historyPreserved=$true}|ConvertTo-Json -Compress
