# Self-contained contracts; no live devices, elevation, or additional packages.
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
$diagSchema=Join-Path $root 'schemas/diagnostic-v1.schema.json'
$snapSchema=Join-Path $root 'schemas/snapshot-v1.schema.json'
$bundle=Join-Path $root 'artifacts/cli/pcdiag.ps1'
$source=Join-Path $root 'src/cli/pcdiag.ps1'
$build=Join-Path $root 'scripts/build-cli.ps1'
$results=[Collections.Generic.List[object]]::new()
function Check([string]$name,[bool]$pass){
    $results.Add([pscustomobject]@{test=$name;pass=$pass})
}
function Valid($obj,[string]$schema){
    $raw=$obj|ConvertTo-Json -Depth 20 -Compress
    [bool]($raw|Test-Json -SchemaFile $schema -ErrorAction SilentlyContinue)
}
$null=& $build
$first=(Get-FileHash $bundle).Hash
$null=& $build
Check 'deterministic_cli_bundle' ((Get-FileHash $bundle).Hash -eq $first)
$a=& $source help
$codeA=$LASTEXITCODE
$b=& $bundle help
$codeB=$LASTEXITCODE
Check 'source_bundle_help_parity' ($codeA -eq 0 -and $codeB -eq 0 -and $a -ceq $b)
# Synthetic object examples intentionally contain no workstation data.
$stamp='2026-01-01T00:00:00Z'
$diag=[ordered]@{
    schemaVersion=1;version='0.3.0-dev.1';mode='sensors';startedAt=$stamp;completedAt=$stamp;state='ok';readOnly=$true
    sections=[ordered]@{hardware=[ordered]@{state='ok';elapsedMs=1;data=[ordered]@{fresh=$true}}}
    findings=@();limitations=@('Synthetic fixture')
}
Check 'diagnostic_valid' (Valid $diag $diagSchema)
$diag.sections.hardware.Remove('data')
Check 'diagnostic_missing_data' (-not (Valid $diag $diagSchema))
$diag.sections.hardware.state='error'
$diag.sections.hardware.error='Synthetic failure'
$diag.state='error'
Check 'diagnostic_error_valid' (Valid $diag $diagSchema)
$diag.sections.hardware.data=[ordered]@{fresh=$true}
Check 'diagnostic_error_with_data_rejected' (-not (Valid $diag $diagSchema))
$diag.sections.hardware.Remove('data')
$diag.readOnly=$false
Check 'diagnostic_not_read_only_rejected' (-not (Valid $diag $diagSchema))
$snapshot=[ordered]@{
    schemaVersion=1;collectorVersion='0.1.0';timestamp=$stamp;processId=1;startedAt=$stamp;sequence=1;intervalSeconds=10
    quality='partial';storageUpdatedAt=$null;sampleDurationMilliseconds=1;workingSetMiB=1;totalCpuMilliseconds=0
    sensors=@([ordered]@{hardware='Synthetic';hardwareType='Cpu';id='/fixture/0';name='Example';type='Temperature';value=$null;status='unavailable'})
}
Check 'snapshot_valid' (Valid $snapshot $snapSchema)
$snapshot.sensors[0].value=42
Check 'snapshot_unavailable_value_rejected' (-not (Valid $snapshot $snapSchema))
$snapshot.sensors[0].status='reported'
Check 'snapshot_reported_valid' (Valid $snapshot $snapSchema)
$snapshot.sensors[0].value=$null
Check 'snapshot_reported_null_rejected' (-not (Valid $snapshot $snapSchema))
$out=Join-Path $root 'artifacts/schema-build-results.json'
$results.ToArray()|ConvertTo-Json -Depth 5|Set-Content -LiteralPath $out -Encoding utf8
$results.ToArray()|ConvertTo-Json -Compress
if(@($results|Where-Object {-not $_.pass}).Count){exit 1}
exit 0
