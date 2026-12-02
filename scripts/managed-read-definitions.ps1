# Share the exact read-only lifecycle contract with the standalone diagnostics CLI.
# No lifecycle mutators or top-level installer statements are included.
function Get-ManagedReadDefinitions([string]$RepositoryRoot) {
    $groups=[ordered]@{
        'deployment-store.ps1'=@('Assert-DeploymentRootName','Get-QualificationTaskName','Assert-ProtectedObject','Assert-Digest','Read-DeploymentState')
        'managed-runtime.ps1'=@('Get-ManagedCollectorPath','Read-RecoveryConfiguration','Get-QualificationWorkerLimit','Assert-QualificationTask','Read-ManagedJson')
        'managed-reader.ps1'=@('Read-RuntimeRecord','Get-ManagedRead')
    }
    $definitions=foreach($file in $groups.Keys){
        $path=Join-Path $RepositoryRoot ('scripts/'+$file)
        $tokens=$null;$errors=$null
        $ast=[System.Management.Automation.Language.Parser]::ParseFile($path,[ref]$tokens,[ref]$errors)
        if($errors.Count){throw ('Invalid shared reader source: '+$file)}
        foreach($name in $groups[$file]){
            $matches=@($ast.EndBlock.Statements|Where-Object {$_ -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -ceq $name})
            if($matches.Count -ne 1){throw ('Expected exactly one top-level reader function: '+$name)}
            $matches[0].Extent.Text.Replace(([string][char]13+[char]10),[string][char]10)
        }
    }
    $definitions -join ([string][char]10+[char]10)
}
