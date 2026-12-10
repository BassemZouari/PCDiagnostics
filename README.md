# PCDiagnostics

[![Windows qualification](https://github.com/bassemzouari/PCDiagnostics/actions/workflows/qualification.yml/badge.svg)](https://github.com/bassemzouari/PCDiagnostics/actions/workflows/qualification.yml) [![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Read-only Windows workstation diagnostics that scripts and AI agents can call. You run one PowerShell command as an ordinary user and get one JSON report, validated against a schema. It covers the operating system, processes, storage, network, event logs, NVIDIA GPUs and NVMe health. An optional privileged collector adds hardware sensor readings (temperatures, clocks, power) and sensor history.

> **Status: v0.3.1, pre-1.0.** Qualified on one Windows 11 x64 reference workstation, including a long-running production deployment and an observed reboot. Other hardware is untested. The standalone CLI is ready to use. The collector has **no installer**: it is source code plus reference deployment tooling for experienced administrators. See [Limitations](#limitations).

[Download v0.3.1](https://github.com/bassemzouari/PCDiagnostics/releases/tag/v0.3.1) · [Quick start](#quick-start) · [Report schema](schemas/diagnostic-v1.schema.json)

## Requirements

- Windows x64. Qualified on Windows 11; Windows 10 / Server 2016 or later is required for the Job Object features used, but untested
- [PowerShell 7.5 or later](https://learn.microsoft.com/powershell/scripting/install/installing-powershell-on-windows)
- Optional: an NVIDIA driver with `nvidia-smi` for the GPU provider
- Optional: the PCDiagnostics collector for hardware sensors (see [Collector](#collector-optional))

## Quick start

Download `pcdiag.ps1` and `SHA256SUMS.txt` from the [v0.3.1 release](https://github.com/bassemzouari/PCDiagnostics/releases/tag/v0.3.1). Then check the file and unblock it:

```powershell
(Get-FileHash .\pcdiag.ps1 -Algorithm SHA256).Hash   # compare with SHA256SUMS.txt
Unblock-File .\pcdiag.ps1                            # only after the hash matches
pwsh -NoProfile -File .\pcdiag.ps1 help
pwsh -NoProfile -File .\pcdiag.ps1 status
pwsh -NoProfile -File .\pcdiag.ps1 diagnose -DeadlineSeconds 120
```

The script is not code-signed. Windows marks downloaded files, so the default `RemoteSigned` execution policy refuses to run them until you unblock the file. Verify the hash first.

Common options: `-Top 1..100`, `-SampleSeconds 1..10`, `-Hours 1..168` (event window), `-Minutes` / `-MaxSamples` (history), `-HardwareType Cpu|GpuNvidia|GpuIntel|GpuAmd|Memory|Storage|Battery`, `-DeadlineSeconds 1..300` (overall report budget).

## Observed diagnostic behavior

<details>
<summary>Watch how current, stale and invalid provider data are handled</summary>

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/assets/readme/qualification-demo-final.png">
  <img src="docs/assets/readme/qualification-demo.gif" alt="Three observed synthetic tests: current data reports ok and exits 0, stale data reports stale and exits 2, malformed data reports error and exits 1. All three pass their schema and contract checks." width="648">
</picture>

| Synthetic case | Hardware state | Process exit |
| --- | --- | --- |
| Valid response at capture boundary | `ok` | 0 |
| Stale response | `stale` | 2 |
| Malformed response | `error` | 1 |

*Selected results from the [successful hosted Windows qualification](https://github.com/bassemzouari/PCDiagnostics/actions/runs/48495803583), using the synthetic provider fixture in [tests/test-contract.ps1](tests/test-contract.ps1). Edited pacing; not a recording of live workstation telemetry.*

[Static final result](docs/assets/readme/qualification-demo-final.png)

</details>

## Collection model

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/overview-dark.svg">
  <img src="docs/assets/readme/overview-light.svg" alt="An ordinary-user CLI composes bounded Windows provider results with optional sensor readings from a protected collector store. It emits one schema-described JSON report with provider states, findings and limitations. The privileged collector is separate and optional.">
</picture>

The collector is optional. The ordinary-user CLI can report other providers even if sensor data is unavailable.

## What it does

| Mode | Providers | Needs collector |
| --- | --- | --- |
| `status` | hardware summary; OS counters (CPU load, memory, commit, paging, disk throughput) and OS/CPU inventory | for sensor values |
| `cpu`, `throttling` | Windows processor performance limits, CPU sensors | for sensor values |
| `memory` | OS memory, top processes, memory sensors | for sensor values |
| `gpu` | `nvidia-smi` (if installed), GPU sensors | for sensor values |
| `storage`, `smart` | volumes, physical disks, reliability counters, read-only NVMe health log pages | for drive temperatures |
| `network` | adapters and error/discard counters | no |
| `processes` | CPU and memory use over a short sampling interval | no |
| `events` | grouped critical, error and warning events (provider, ID, level, time) from the System and Application logs | no |
| `sensors`, `history` | all collector sensors, recent history | yes |
| `diagnose` | all of the above except `history`, plus rule-based findings | partially |

Every report says which providers succeeded, which failed and why, and which data is stale. It never takes corrective action, raises privileges, opens a network connection or writes to the system.

## Output and exit codes

The CLI writes one compact JSON document per run. It is described by [`schemas/diagnostic-v1.schema.json`](schemas/diagnostic-v1.schema.json) (JSON Schema 2020-12). The document has a `sections` object with one entry per provider (`state`: `ok`, `partial`, `stale`, `timeout` or `error`), a list of `findings` and explicit `limitations`.

| Exit code | Meaning |
| --- | --- |
| `0` | All selected providers returned current data |
| `2` | Partial result: at least one provider failed, timed out or returned stale data |
| `1` | No provider returned usable data, or the arguments were invalid |

Without a collector, the hardware section fails or is stale, so most modes exit `2` while the other providers still work. `sensors` and `history` exit `1`, because the collector is their only provider. The same applies to `gpu` on a machine that has neither an NVIDIA GPU nor a collector.

Interpretation rules that the report also states: measurements are not taken at the same instant. Windows performance-limit counters are not direct Intel thermal or power throttling flags, so zero limit flags do not rule out hardware throttling. A high temperature alone does not prove throttling.

## Collector (optional)

`src/collector` is a small .NET 10 program built on [LibreHardwareMonitorLib](https://github.com/LibreHardwareMonitor/LibreHardwareMonitor). It reads hardware sensors through the separately installed [PawnIO](https://github.com/namazso/PawnIO.Setup) driver, every 10 seconds. It atomically publishes `latest.json` and `status.json`, keeps bounded daily JSONL history (24 MiB per day, seven days) and records failures independently. It must run as SYSTEM from an administrator-protected directory. Ordinary users then read its output without elevation.

There is deliberately no installer. A collector deployment means a privileged scheduled task plus a kernel driver. The repository documents and tests the protected-deployment design used on the reference workstation: a digest-verified package store, transactional activation and rollback, a periodic recovery supervisor and production migration. That tooling is tied to its documented paths and is not a general-purpose installer. Read [docs/architecture.md](docs/architecture.md) and [SECURITY.md](SECURITY.md) before you deploy anything privileged. Never schedule or elevate binaries from a writable checkout.

## Build and test from source

You need Windows x64, PowerShell 7.5+ and the exact .NET SDK pinned in [`global.json`](global.json) (10.0.404). No elevation and no driver are needed.

```powershell
pwsh -NoProfile -File scripts/fetch-dependencies.ps1   # downloads the pinned LibreHardwareMonitor archive and checks its SHA-256
pwsh -NoProfile -File scripts/build.ps1                # collector -> artifacts/collector, standalone CLI -> artifacts/cli/pcdiag.ps1
pwsh -NoProfile -File scripts/test.ps1                 # synthetic CLI, schema, job-containment and deadline contracts
pwsh -NoProfile -File scripts/test-collector.ps1       # collector journal, filesystem-safety and collection-isolation tests
```

`scripts/build-cli.ps1` alone builds the standalone CLI deterministically from `src/cli` and `schemas/provider-v1.schema.json`. For development you can run the modular source directly: `pwsh -NoProfile -File src/cli/pcdiag.ps1 status`. The same suites run in [GitHub Actions](.github/workflows/qualification.yml) on pushes to `main` and on pull requests that target it. Live-hardware, collector-integration and privileged lifecycle tests are opt-in. They are documented next to the components they qualify.

## Safety and privacy

- The CLI is read-only. It has no network listener, makes no network requests, runs no arbitrary commands and attempts no repairs.
- Provider workers run in Windows Job Objects with kill-on-close, bounded output capture and an overall deadline. See [docs/job-containment.md](docs/job-containment.md) and [docs/deadline-and-history.md](docs/deadline-and-history.md).
- Reports stay on your machine. They can contain process names and IDs, CPU, GPU, disk and adapter names, the GPU driver version, volume letters and sizes, the OS version, boot time and event-source identifiers. Review a report before you share it.
- Never commit machine telemetry, diagnostic logs or deployment receipts. `.gitignore` excludes the usual locations.

## Limitations

- Qualified on one reference workstation. CPU, GPU, motherboard and storage coverage depends on LibreHardwareMonitor and the drivers you have installed.
- Fan readings, direct Intel throttle flags and complete NVMe error-log retrieval are not qualified. Windows may deny storage reliability counters to ordinary users.
- Process working-set sums can count shared pages more than once.
- Performance-counter paths are in English, so the `os` and `limits` providers may fail on localized Windows. Constrained Language Mode blocks the `Add-Type` interop that job containment needs. Both are untested.
- A `history` query over several full days of collector history is slow. On the reference workstation, 7 days took about 20 s of the 45-second provider deadline (about 30 s in 0.3.0). A busier machine or a larger store can still exceed it. Returning many samples is also slow: 7 days with `-MaxSamples 2000` exceeded the deadline. Query a shorter window (for example `-Minutes 60`) or keep the default `-MaxSamples 360` when you can. The history provider has no memory limit: records near the 65,536-character line limit with thousands of fields can take about 2 GiB for 2,000 retained samples, as in 0.3.0. The collector writes records of about 2 KB.
- In the reference deployment, a recovery supervisor restarts the collector after a reboot or process exit. A collector that hangs while still running is not restarted. Sleep/wake and multi-day overhead have not been measured systematically.
- Supply-chain provenance comes from pinned digests and reproducible local builds. Releases are not code-signed and have no build attestations yet.

## Documentation

| Topic | Document |
| --- | --- |
| Architecture and limitations | [docs/architecture.md](docs/architecture.md) |
| Dependencies and licensing | [docs/dependencies.md](docs/dependencies.md) |
| CLI runtime, containment and deadlines | [runtime-hardening](docs/runtime-hardening.md), [job-containment](docs/job-containment.md), [deadline-and-history](docs/deadline-and-history.md) |
| Collector hardening and review | [collector-hardening](docs/collector-hardening.md), [collector-review](docs/collector-review.md) |
| Release package and deployment lifecycle | [release-candidate](docs/release-candidate.md), [deployment-lifecycle](docs/deployment-lifecycle.md), [managed-runtime](docs/managed-runtime.md), [managed-handoff](docs/managed-handoff.md), [recovery-and-retirement](docs/recovery-and-retirement.md), [recovery-supervisor](docs/recovery-supervisor.md), [managed-cli](docs/managed-cli.md), [production-migration](docs/production-migration.md) |
| Release gates and history | [docs/roadmap.md](docs/roadmap.md), [CHANGELOG.md](CHANGELOG.md) |

Most documents in `docs/` are engineering records written at each milestone. A statement such as "not published" or "private" describes the project at that milestone.

## Security, contributions and license

Report vulnerabilities privately as described in [SECURITY.md](SECURITY.md). Bug reports with a sanitized report excerpt (no machine identifiers) and focused pull requests are welcome. Please run `scripts/test.ps1` and `scripts/test-collector.ps1` first.

PCDiagnostics is released under the [MIT License](LICENSE). Third-party components used to build the collector keep their own licenses; see [docs/dependencies.md](docs/dependencies.md).
