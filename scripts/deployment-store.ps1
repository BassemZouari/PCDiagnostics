# Protected managed payload store; stable production and isolated qualification namespaces.
# Dot-source release-contract.ps1 first. Run changes with ordinary native elevation.
function Assert-DeploymentRootName([string]$Root) {
    $base=[Environment]::GetFolderPath([Environment+SpecialFolder]::ProgramFiles)
    $full=[IO.Path]::GetFullPath($Root)
    if([IO.Path]::GetDirectoryName($full) -ine $base -or ([IO.Path]::GetFileName($full) -cne 'PCDiagnostics-Managed' -and [IO.Path]::GetFileName($full) -cnotmatch '^PCDiagnostics-Deployment-Qualification-[0-9a-f]{12}$')){
        throw 'Only the stable managed root and dedicated qualification roots under Program Files are supported'
    }
    if((Get-Item -LiteralPath $base -Force).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Program Files reparse point rejected'}
    $full
}
function Test-ProductionRoot([string]$Root) {
    [IO.Path]::GetFileName((Assert-DeploymentRootName $Root)) -ceq 'PCDiagnostics-Managed'
}
function Get-QualificationTaskName([string]$Root) {
    $name=[IO.Path]::GetFileName((Assert-DeploymentRootName $Root))
    if($name -ceq 'PCDiagnostics-Managed'){return 'PCDiagnostics-Managed-Collector'}
    'PCDiagnostics-Qualification-'+$name.Substring('PCDiagnostics-Deployment-Qualification-'.Length)
}
function Get-RecoveryTaskName([string]$Root) {
    if(Test-ProductionRoot $Root){return 'PCDiagnostics-Managed-Recovery'}
    (Get-QualificationTaskName $Root).Replace('PCDiagnostics-Qualification-','PCDiagnostics-Recovery-')
}
function Assert-DeploymentAdministrator {
    if(-not $IsWindows -or [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture -ne [Runtime.InteropServices.Architecture]::X64){throw 'Windows x64 required'}
    if(-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){throw 'Native administrator elevation required'}
}
function Assert-ProtectedObject([string]$Path,[string]$ReaderSid,[bool]$RootObject=$false) {
    $item=Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Reparse point rejected'}
    if(-not $item.PSIsContainer -and $item.LinkType -eq 'HardLink'){throw 'Hard-linked file rejected'}
    $a=Get-Acl -LiteralPath $Path
    if($a.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin 'S-1-5-32-544','S-1-5-18'){throw 'Unexpected object owner'}
    if($a.AreAccessRulesProtected -ne $RootObject){throw 'Unexpected ACL protection state'}
    $rules=@($a.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier]))
    if($rules.Count -ne 3){throw 'Unexpected ACL rule count'}
    $inheritance=if($item.PSIsContainer){[Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [Security.AccessControl.InheritanceFlags]::ObjectInherit}else{[Security.AccessControl.InheritanceFlags]::None}
    foreach($sid in 'S-1-5-32-544','S-1-5-18',$ReaderSid){
        $r=@($rules|Where-Object {$_.IdentityReference.Value -eq $sid})
        $rights=if($sid -eq $ReaderSid){[Security.AccessControl.FileSystemRights]::ReadAndExecute -bor [Security.AccessControl.FileSystemRights]::Synchronize}else{[Security.AccessControl.FileSystemRights]::FullControl}
        if($r.Count -ne 1 -or $r[0].AccessControlType -ne 'Allow' -or $r[0].FileSystemRights -ne $rights){throw 'Unexpected ACL rights'}
        if($r[0].InheritanceFlags -ne $inheritance -or $r[0].PropagationFlags -ne 'None' -or $r[0].IsInherited -eq $RootObject){throw 'Unexpected ACL inheritance scope'}
    }
}
function New-DeploymentRoot([string]$Root,[string]$ReaderSid) {
    Assert-DeploymentAdministrator
    $Root=Assert-DeploymentRootName $Root
    if(Test-Path -LiteralPath $Root){throw 'Deployment root already exists'}
    $reader=[Security.Principal.SecurityIdentifier]::new($ReaderSid)
    if($reader.Value -notmatch '^S-1-5-21-(?:\d+-){3}\d+$'){throw 'Expected ordinary account SID'}
    $admin=[Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
    $system=[Security.Principal.SecurityIdentifier]::new('S-1-5-18')
    $acl=[Security.AccessControl.DirectorySecurity]::new()
    $acl.SetAccessRuleProtection($true,$false);$acl.SetOwner($admin);$acl.SetGroup($admin)
    foreach($id in $admin,$system,$reader){
        $rights=if($id -eq $reader){[Security.AccessControl.FileSystemRights]::ReadAndExecute -bor [Security.AccessControl.FileSystemRights]::Synchronize}else{[Security.AccessControl.FileSystemRights]::FullControl}
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($id,$rights,'ContainerInherit,ObjectInherit','None','Allow'))
    }
    [IO.FileSystemAclExtensions]::Create([IO.DirectoryInfo]::new($Root),$acl)
    Assert-ProtectedObject $Root $ReaderSid $true
    [IO.Directory]::CreateDirectory((Join-Path $Root 'payloads'))|Out-Null
    Assert-ProtectedObject (Join-Path $Root 'payloads') $ReaderSid
    Write-DeploymentFile (Join-Path $Root 'deployment.lock') ([byte[]]::new(0))
    Write-DeploymentFile (Join-Path $Root 'state.json') ([Text.Encoding]::UTF8.GetBytes('{"schemaVersion":1,"generation":0,"active":null,"previous":null}'))
}
function Write-DeploymentFile([string]$Path,[byte[]]$Bytes) {
    $s=[IO.File]::Open($Path,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try{$s.Write($Bytes);$s.Flush($true)}finally{$s.Dispose()}
}
function Assert-Digest([string]$Digest) {
    if($Digest -cnotmatch '^[0-9A-F]{64}$'){throw 'Invalid generation digest'}
}
function Read-DeploymentState([string]$Root,[string]$ReaderSid) {
    $path=Join-Path $Root 'state.json'
    if(-not (Test-Path -LiteralPath $path)){throw 'Deployment state missing; reconcile manually'}
    Assert-ProtectedObject $path $ReaderSid
    if((Get-Item -LiteralPath $path).Length -gt 4096){throw 'State size exceeds limit'}
    $s=[IO.File]::ReadAllText($path)|ConvertFrom-Json -AsHashtable
    if($s.Count -ne 4 -or $s.schemaVersion -ne 1 -or ($s.generation -isnot [int] -and $s.generation -isnot [long]) -or $s.generation -lt 0 -or -not $s.Contains('active') -or -not $s.Contains('previous')){throw 'Invalid deployment state'}
    foreach($id in $s.active,$s.previous){if($null -ne $id){Assert-Digest $id}}
    if($s.generation -eq 0 -and ($null -ne $s.active -or $null -ne $s.previous)){throw 'Invalid initial generation'}
    if($null -eq $s.active -and $null -ne $s.previous){throw 'Inactive state cannot have a rollback target'}
    if($null -ne $s.active -and $s.active -ceq $s.previous){throw 'Invalid duplicate generation'}
    $s
}
function Assert-InstalledPayload([string]$Root,[string]$ReaderSid,[string]$Digest) {
    Assert-Digest $Digest
    $base=Join-Path $Root ('payloads/'+$Digest)
    Assert-ProtectedObject $base $ReaderSid
    foreach($dir in 'collector','cli'){Assert-ProtectedObject (Join-Path $base $dir) $ReaderSid}
    $archive=Join-Path $base 'release.zip'
    Assert-ProtectedObject $archive $ReaderSid
    $v=Get-VerifiedRelease -Archive $archive -ExpectedSha256 $Digest
    # Inert store has no data directories or other writable content.
    $expectedRoot=@('cli','collector','manifest.json','release.zip')
    $actualRoot=@(Get-ChildItem -LiteralPath $base -Force|ForEach-Object Name)
    if(@(Compare-Object $expectedRoot $actualRoot -CaseSensitive).Count){throw 'Unexpected generation content'}
    foreach($dir in 'collector','cli'){
        $expected=@($script:ReleaseFiles|Where-Object {$_ -clike "$dir/*"}|ForEach-Object {$_.Substring($dir.Length+1)})
        $actual=@(Get-ChildItem -LiteralPath (Join-Path $base $dir) -Force|ForEach-Object Name)
        if(@(Compare-Object $expected $actual -CaseSensitive).Count){throw 'Unexpected payload content'}
    }
    foreach($name in @('manifest.json')+$script:ReleaseFiles){
        $file=Join-Path $base $name
        Assert-ProtectedObject $file $ReaderSid
        if((Get-Item -LiteralPath $file).PSIsContainer -or (Get-Item -LiteralPath $file).Length -ne $v.files[$name].Length -or (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -cne [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($v.files[$name]))){throw 'Installed payload mismatch'}
    }
    $v.manifest
}
function Add-DeploymentPayload([string]$Root,[string]$ReaderSid,[string]$Archive,[string]$Digest) {
    Assert-Digest $Digest
    $target=Join-Path $Root ('payloads/'+$Digest)
    if(Test-Path -LiteralPath (Join-Path $Root ('payloads/.retired-'+$Digest))){throw 'Incomplete retirement must be reconciled before installation'}
    # Read a bounded byte snapshot while holding a deny-write file share.
    $input=[IO.File]::Open($Archive,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
    try{
        if($input.Length -gt 16MB){throw 'Archive exceeds size limit'}
        $bytes=[byte[]]::new([int]$input.Length);$input.ReadExactly($bytes)
    }finally{$input.Dispose()}
    if([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) -cne $Digest){throw 'Archive SHA256 mismatch'}
    if(Test-Path -LiteralPath $target){
        $existing=Assert-InstalledPayload $Root $ReaderSid $Digest
        if((Test-ProductionRoot $Root) -and $existing.packageVersion -cnotin '0.3.0-rc.6','0.3.0','0.3.1'){throw 'Package lacks stable production-root support'}
        return $existing
    }
    $stage=Join-Path $Root ('payloads/.stage-'+[guid]::NewGuid().ToString('N'))
    [IO.Directory]::CreateDirectory($stage)|Out-Null
    Assert-ProtectedObject $stage $ReaderSid
    # An interrupted stage is deliberately preserved, never activated or blindly deleted.
    $zip=Join-Path $stage 'release.zip'
    Write-DeploymentFile $zip $bytes
    $v=Get-VerifiedRelease -Archive $zip -ExpectedSha256 $Digest
    if((Test-ProductionRoot $Root) -and $v.manifest.packageVersion -cnotin '0.3.0-rc.6','0.3.0','0.3.1'){throw 'Package lacks stable production-root support'}
    foreach($dir in 'collector','cli'){[IO.Directory]::CreateDirectory((Join-Path $stage $dir))|Out-Null}
    foreach($name in @('manifest.json')+$script:ReleaseFiles){Write-DeploymentFile (Join-Path $stage $name) $v.files[$name]}
    [IO.Directory]::Move($stage,$target)
    Assert-InstalledPayload $Root $ReaderSid $Digest
}
function Invoke-DeploymentTransaction {
    param([Parameter(Mandatory)][string]$Root,[Parameter(Mandatory)][string]$ReaderSid,
          [Parameter(Mandatory)][ValidateSet('Install','Rollback','Uninstall')][string]$Action,
          [Parameter(Mandatory)][long]$ExpectedGeneration,
          [string]$Archive,[string]$Digest,[switch]$SimulateInterruptionBeforeCommit)
    Assert-DeploymentAdministrator
    $Root=Assert-DeploymentRootName $Root
    Assert-ProtectedObject $Root $ReaderSid $true
    Assert-ProtectedObject (Join-Path $Root 'payloads') $ReaderSid
    $lock=Join-Path $Root 'deployment.lock'
    Assert-ProtectedObject $lock $ReaderSid
    $lease=[IO.File]::Open($lock,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    try{
        # Offline changes must never race a managed task or an interrupted handoff.
        $runtimePath=Join-Path $Root 'runtime.json'
        if(Test-Path -LiteralPath $runtimePath){
            Assert-ProtectedObject $runtimePath $ReaderSid
            if((Get-Item -LiteralPath $runtimePath).Length -gt 4096){throw 'Runtime record exceeds limit'}
            $runtime=[IO.File]::ReadAllText($runtimePath)|ConvertFrom-Json
            if($runtime.schemaVersion -ne 1 -or $runtime.phase -cne 'stopped'){throw 'Managed runtime must be stopped before offline deployment'}
        }
        $qualificationName=Get-QualificationTaskName $Root
        if(@(Get-ScheduledTask -TaskPath '\' -ErrorAction Stop|Where-Object TaskName -ceq $qualificationName).Count){throw 'Qualification task must be removed before offline deployment'}
        $recoveryName=Get-RecoveryTaskName $Root
        if((Test-Path -LiteralPath (Join-Path $Root 'supervisor.json')) -or @(Get-ScheduledTask -TaskPath '\' -ErrorAction Stop|Where-Object TaskName -ceq $recoveryName).Count){throw 'Remove recovery supervisor before offline deployment'}
        $old=Read-DeploymentState $Root $ReaderSid
        if($old.generation -ne $ExpectedGeneration){throw 'Deployment generation conflict'}
        if($old.generation -eq [long]::MaxValue){throw 'Deployment generation exhausted'}
        foreach($id in $old.active,$old.previous){if($null -ne $id){$null=Assert-InstalledPayload $Root $ReaderSid $id}}
        $active=$old.active;$previous=$old.previous
        switch($Action){
            'Install' {
                Assert-Digest $Digest
                if(-not $Archive){throw 'Archive required'}
                $null=Add-DeploymentPayload $Root $ReaderSid $Archive $Digest
                if($active -ceq $Digest){return $old}
                $previous=$active;$active=$Digest
            }
            'Rollback' {
                if(-not $previous){throw 'No rollback target'}
                $tmp=$active;$active=$previous;$previous=$tmp
            }
            'Uninstall' {
                if(-not $active){return $old}
                $active=$null;$previous=$null
            }
        }
        $next=[ordered]@{schemaVersion=1;generation=($old.generation+1);active=$active;previous=$previous}
        $path=Join-Path $Root 'state.json'
        $tmp=Join-Path $Root ('state-'+[guid]::NewGuid().ToString('N')+'.tmp')
        Write-DeploymentFile $tmp ([Text.UTF8Encoding]::new($false).GetBytes(($next|ConvertTo-Json -Compress)))
        Assert-ProtectedObject $tmp $ReaderSid
        # Internal fixture injection only. No public arbitrary command interface.
        if($SimulateInterruptionBeforeCommit){throw 'Injected interruption before state commit'}
        [IO.File]::Move($tmp,$path,$true)
        Read-DeploymentState $Root $ReaderSid
    }finally{$lease.Dispose()}
}
