# Architecture and baseline

The collector samples LHM/PawnIO every 10 seconds, refreshes storage on a slower cadence, atomically replaces latest/status JSON, and keeps selected history in daily JSONL files (24 MiB/day, seven files). It uses a single-process lease. The protected reader queries that store. The standard-user CLI composes bounded provider processes for hardware, PDH/CIM, process snapshots, NVIDIA SMI, storage, network, events and direct read-only NVMe log-page queries.

The deployed collector has a SYSTEM task with fixed absolute executable and protected working directory, boot and periodic recovery triggers and duplicate suppression. Those settings are documented as baseline design, not an installer shipped by this repository. Ordinary-user agents cannot change executable or telemetry files. Source checkout, dependency cache, build outputs and test fixtures must never be directly elevated or scheduled.

Prior local qualification: 13/13 live modes, 11/11 synthetic contracts, forced-stop and forced-exit recovery and protected-file checks. Raw evidence stays outside Git. Tests in this repo are re-run independently of those historical results.

Known limitations: direct Intel throttle flags, fans and complete NVMe error-log retrieval not qualified; native storage reliability counters can deny access. Zero OS limit flags do not rule out hardware throttling. Process working-set sums may double-count shared pages. Historical data is selected hardware only. A normal reboot of the reference deployment has been observed to recover automatically (see production-migration.md). Sleep/wake, long-duration and multi-machine qualification remain pending. A hung-but-running collector is not automatically restarted. No claim of production-grade portability.
