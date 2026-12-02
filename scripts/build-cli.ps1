# Build the standalone CLI deterministically from the modular source and schema.
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
$src=Join-Path $root 'src/cli'
$entry=[IO.File]::ReadAllText((Join-Path $src 'pcdiag.ps1'))
$pattern='(?ms)^# BEGIN MODULES\r?\n.*?^# END MODULES'
if(([regex]::Matches($entry,$pattern)).Count -ne 1){throw 'Module loader marker changed'}
$files=@('providers/hardware.ps1','providers/windows.ps1','providers/gpu.ps1','providers/processes.ps1','providers/nvme.ps1','job-process.ps1','runtime.ps1','deadline.ps1')
$modules=($files|ForEach-Object {
    [IO.File]::ReadAllText((Join-Path $src $_)).Replace(([string][char]13+[char]10),[string][char]10).TrimEnd()
}) -join ([string][char]10+[char]10)
$entry=$entry.Replace(([string][char]13+[char]10),[string][char]10)
$bundle=[regex]::Replace($entry,$pattern,[Text.RegularExpressions.MatchEvaluator]{param($m) $modules})
$managedPattern='(?ms)^\s*# BEGIN MANAGED CONTRACT\r?\n.*?^\s*# END MANAGED CONTRACT'
if(([regex]::Matches($bundle,$managedPattern)).Count -ne 1){throw 'Managed reader loader marker changed'}
. (Join-Path $PSScriptRoot 'managed-read-definitions.ps1')
$managedDefinitions=Get-ManagedReadDefinitions $root
$bundle=[regex]::Replace($bundle,$managedPattern,[Text.RegularExpressions.MatchEvaluator]{param($m) ([string][char]10+$managedDefinitions)})
$schemaPattern='(?ms)^\s*# BEGIN PROVIDER SCHEMA\r?\n.*?^\s*# END PROVIDER SCHEMA'
if(([regex]::Matches($bundle,$schemaPattern)).Count -ne 1){throw 'Provider schema loader marker changed'}
$schema=([IO.File]::ReadAllText((Join-Path $root 'schemas/provider-v1.schema.json'))|ConvertFrom-Json -AsHashtable -Depth 100)|ConvertTo-Json -Depth 100 -Compress
if($schema.Contains("'@")){throw 'Unexpected schema literal delimiter'}
$literal=([char]10+'        $script:ProviderContracts=@'''+[char]10+$schema+[char]10+'''@ | ConvertFrom-Json -AsHashtable -Depth 100')
$bundle=[regex]::Replace($bundle,$schemaPattern,[Text.RegularExpressions.MatchEvaluator]{param($m) $literal})
$dest=Join-Path $root 'artifacts/cli'
New-Item -ItemType Directory -Force $dest|Out-Null
$out=Join-Path $dest 'pcdiag.ps1'
$tokens=$null;$errors=$null
[void][System.Management.Automation.Language.Parser]::ParseInput($bundle,[ref]$tokens,[ref]$errors)
if($errors.Count){throw ($errors|Out-String)}
[IO.File]::WriteAllText($out,$bundle,[Text.UTF8Encoding]::new($false))
Get-FileHash -LiteralPath $out -Algorithm SHA256|Select-Object Hash,Path
