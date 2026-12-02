# Physical removal of an explicitly selected inert qualification payload.
# Source release-contract, deployment-store, managed-runtime, managed-reader and
# managed-handoff before use. The trusted external archive must remain available.
function Remove-VerifiedInactivePayload {
    param([Parameter(Mandatory)][string]$Root,[Parameter(Mandatory)][string]$ReaderSid,
          [Parameter(Mandatory)][long]$ExpectedGeneration,
          [Parameter(Mandatory)][string]$Archive,[Parameter(Mandatory)][string]$Digest,
          [switch]$SimulateInterruptionAfterMove)
    Assert-DeploymentAdministrator
    $Root=Assert-DeploymentRootName $Root
    Assert-Digest $Digest
    Assert-ProtectedObject $Root $ReaderSid $true
    $payloads=Join-Path $Root 'payloads'
    Assert-ProtectedObject $payloads $ReaderSid
    $lock=Join-Path $Root 'deployment.lock'
    Assert-ProtectedObject $lock $ReaderSid
    $lease=[IO.File]::Open($lock,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    try{
        $state=Read-DeploymentState $Root $ReaderSid
        if($state.generation -ne $ExpectedGeneration){throw 'Deployment generation conflict'}
        if($state.active -or $state.previous){throw 'Physical removal requires a fully inactive store'}
        $record=Read-RuntimeRecord $Root $ReaderSid
        if($record -and $record.phase -ne 'stopped'){throw 'Runtime must be stopped before physical removal'}
        if(@(Find-QualificationTask $Root).Count){throw 'Qualification task must be absent'}
        $recoveryName=(Get-QualificationTaskName $Root).Replace('PCDiagnostics-Qualification-','PCDiagnostics-Recovery-')
        if((Test-Path -LiteralPath (Join-Path $Root 'supervisor.json')) -or @(Get-ScheduledTask -TaskPath '\' -ErrorAction Stop|Where-Object TaskName -ceq $recoveryName).Count){throw 'Remove recovery supervisor before physical retirement'}
        Assert-StoreWorkerAbsent $Root
        $verified=Get-VerifiedRelease -Archive $Archive -ExpectedSha256 $Digest
        $source=Join-Path $payloads $Digest
        $retired=Join-Path $payloads ('.retired-'+$Digest)
        if((Test-Path -LiteralPath $source) -and (Test-Path -LiteralPath $retired)){throw 'Ambiguous retirement state'}
        if(Test-Path -LiteralPath $source){
            $null=Assert-InstalledPayload $Root $ReaderSid $Digest
            [IO.Directory]::Move($source,$retired)
            if($SimulateInterruptionAfterMove){throw 'Injected interruption after retirement move'}
        }
        if(-not (Test-Path -LiteralPath $retired)){
            return [pscustomobject]@{removed=$true;alreadyAbsent=$true;digest=$Digest;generation=$state.generation}
        }
        Assert-ProtectedObject $retired $ReaderSid
        # Validate a subset of the original immutable payload before deleting anything.
        # This allows recovery from partial deletion without trusting unknown contents.
        $allowed=@('manifest.json','release.zip')+$script:ReleaseFiles
        $files=[Collections.Generic.List[object]]::new()
        $dirs=[Collections.Generic.List[string]]::new()
        foreach($item in Get-ChildItem -LiteralPath $retired -Force -ErrorAction Stop){
            Assert-ProtectedObject $item.FullName $ReaderSid
            if($item.PSIsContainer){
                if($item.Name -cnotin 'collector','cli'){throw 'Unexpected retired directory'}
                $dirs.Add($item.FullName)
                foreach($child in Get-ChildItem -LiteralPath $item.FullName -Force -ErrorAction Stop){
                    Assert-ProtectedObject $child.FullName $ReaderSid
                    $name=$item.Name+'/'+$child.Name
                    if($child.PSIsContainer -or $name -cnotin $allowed){throw 'Unexpected retired content'}
                    $files.Add([pscustomobject]@{path=$child.FullName;name=$name})
                }
            }else{
                if($item.Name -cnotin 'manifest.json','release.zip'){throw 'Unexpected retired content'}
                $files.Add([pscustomobject]@{path=$item.FullName;name=$item.Name})
            }
        }
        foreach($file in $files){
            $expected=if($file.name -ceq 'release.zip'){$Digest}else{[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($verified.files[$file.name]))}
            if((Get-FileHash -LiteralPath $file.path -Algorithm SHA256).Hash -cne $expected){throw 'Retired content integrity mismatch'}
        }
        # The verified tree is administrator-controlled; no recursive delete.
        foreach($file in $files){[IO.File]::Delete($file.path)}
        foreach($dir in $dirs){[IO.Directory]::Delete($dir,$false)}
        [IO.Directory]::Delete($retired,$false)
        [pscustomobject]@{removed=$true;alreadyAbsent=$false;digest=$Digest;generation=$state.generation}
    }finally{$lease.Dispose()}
}
