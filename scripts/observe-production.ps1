# Read-only local production observation. Does not start, stop or repair anything.
[CmdletBinding()]
param([string]$BaselinePath,[switch]$RequireNewBoot)
$ErrorActionPreference='Stop'
$repo=Split-Path $PSScriptRoot
foreach($file in 'release-contract.ps1','deployment-store.ps1','managed-runtime.ps1','managed-reader.ps1','recovery-supervisor.ps1','production-migration.ps1'){
    . (Join-Path $repo ('scripts/'+$file))
}
$root=Get-ProductionRoot
$sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$state=Read-DeploymentState $root $sid
$manifest=Assert-InstalledPayload $root $sid $state.active
$config=Read-RecoveryConfiguration $root $sid
$null=Assert-RecoveryTask $root $sid
$legacy=Get-LegacyTaskIdentity $sid
$read=Get-ManagedRead $root $sid
$record=Read-RuntimeRecord $root $sid
$path=Join-Path $root 'supervisor-status.json'
Assert-ProtectedObject $path $sid
$tick=Read-ManagedJson $path
$boot=[DateTimeOffset](Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).LastBootUpTime
$now=[DateTimeOffset]::UtcNow
$tickAge=($now-[DateTimeOffset]$tick.timestamp).TotalSeconds
$workers=@(Get-CimInstance Win32_Process -Filter "Name='PCDiagnostics.Collector.exe'" -ErrorAction Stop)
$single=($workers.Count -eq 1 -and $workers[0].ProcessId -eq $read.processId -and $workers[0].SessionId -eq 0)
$health=($read.fresh -and $read.snapshot.quality -ceq 'cpu_available' -and -not $legacy.enabled -and $single -and $tick.installationId -ceq $config.installationId -and $tick.bundleSha256 -ceq $config.bundleSha256 -and $tick.generation -eq $state.generation -and $tick.processId -eq $read.processId -and $tick.outcome -ceq 'fresh' -and $tick.exitCode -eq 0 -and $tickAge -ge -2 -and $tickAge -le 180)
$launcher=Join-Path $HOME '.agents/bin/pcdiag.ps1'
$report=[ordered]@{schemaVersion=1;observedAt=$now.ToString('o');boot=$boot.ToUniversalTime().ToString('o');healthy=[bool]$health;version=$manifest.packageVersion;generation=$state.generation;digest=$state.active;bundleSha256=$config.bundleSha256;installationId=$config.installationId;launcherSha256=(Get-FileHash -LiteralPath $launcher).Hash;legacyFingerprint=$legacy.fingerprint;legacyDisabled=(-not $legacy.enabled);singleCollector=$single;workerPid=$read.processId;workerStartedAt=$record.startedAt;sampleAgeSeconds=$read.ageSeconds;supervisorTick=$tick.timestamp;supervisorAgeSeconds=[math]::Round($tickAge,2);bootQualification='not_requested'}
if($RequireNewBoot){
    if(-not $BaselinePath){throw 'RequireNewBoot needs a pre-reboot baseline'}
    $baseline=Read-ManagedJson $BaselinePath
    if($baseline.schemaVersion -ne 1 -or -not $baseline.healthy){throw 'Invalid pre-reboot baseline'}
    foreach($name in 'generation','digest','bundleSha256','installationId','launcherSha256','legacyFingerprint'){
        if($baseline.$name -cne $report[$name]){throw ('Deployment identity changed since baseline: '+$name)}
    }
    $newBoot=$boot -gt [DateTimeOffset]$baseline.observedAt -and $boot -gt [DateTimeOffset]$baseline.boot
    $postBoot=$newBoot -and [DateTimeOffset]$record.startedAt -ge $boot -and [DateTimeOffset]$tick.timestamp -ge $boot
    $report.bootQualification=if(-not $newBoot){'pending_no_new_boot'}elseif($health -and $postBoot){'automatic_post_boot_health_observed'}else{'post_boot_health_unconfirmed'}
    # This proves post-boot health, not which trigger started the supervisor.
}
$report|ConvertTo-Json -Compress
if(-not $health){exit 1}
if($RequireNewBoot -and $report.bootQualification -ne 'automatic_post_boot_health_observed'){exit 2}
exit 0
