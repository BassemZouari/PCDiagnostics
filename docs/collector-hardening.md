# Collector hardening — v0.3.0-dev.5

The development collector is version 0.2.0-dev.2. The installed v0.2.0 CLI and protected collector are unchanged.

## COL-01 — filesystem defense in depth

TelemetryPaths checks every directory component before creating a descendant, rejects reparse directories, and uses Windows OPEN_REPARSE_POINT on opened file leaves. Handle metadata must describe a non-directory, non-reparse, single-link file before any mutation. OPEN_ALWAYS creates the lease or history file without truncating an existing file; exclusive sharing enforces the single-writer lease. Atomic output uses a fixed checked temporary file under the lease, CREATE_NEW, flush-to-disk, and replacement in the same directory. Prior interrupted temp files are reclaimed only after checking their identity. History retention checks file identity before deletion.

The installer must establish and verify a protected administrator/SYSTEM-owned executable, dependency, data and ancestor tree before privileged use. The checks are not race-proof against untrusted modification of directories, file links, or ACLs between separate path-based operations. Handle checks mitigate existing leaf links, not arbitrary concurrent filesystem attacks. Full owner/ACL qualification and adversarial installer tests remain release gates. Do not elevate binaries in the development checkout.

## COL-03 — device exception isolation

CollectionSafety stages each device's own sensor readings and child enumeration before committing that device. A failing device branch records a bounded category/error-type entry; sibling branches continue, and previously committed parent readings survive a failing child. A failed node's descendants are not traversed. Total failure count is retained, with at most 32 entries. No exception messages or stack traces enter the telemetry. The category alone is not a unique device identifier. A storage exception clears the shared storage freshness timestamp and causes a refresh retry. Quality is partial if any device failed; an all-failed collection with no readings fails the cycle. This does not isolate blocked native hardware calls, hardware initialization failure, process crashes or enumeration failures of the whole computer object.

## COL-04 — failure reporting and freshness

The leased collector attempts independent atomic writes of failure.json and status.json after a failed cycle/open/close. Failure records contain timestamp, state, process ID, sequence, stage, error type and consecutive failures. A failed lease acquisition or unsafe directory does not write any failure record. Repeated cycle failures still exit nonzero. Both readers reject malformed failure evidence and a failure marker at or after the snapshot timestamp, require matching snapshot/status sequence and timestamp, and check matching process ID when available. They accept a newer successful pair; old collector snapshots without the optional marker or device failure fields remain supported. Marker ordering uses UTC wall-clock time, so clock rollback can conservatively block valid fresh readings. If both publications fail, an older valid pair may remain apparently fresh until its existing 35-second expiry; no universal failure-reporting guarantee. The GUI-subsystem host may not capture stderr.

## Qualification

Use scripts/test-collector.ps1 with the pinned SDK for linked-source history/path/collection tests. It includes actual Windows hardlinks, file writes, exclusive leases, stale temporary-file reclamation, synthetic partial device reads and independently failed publication callbacks. After scripts/build.ps1, opt in to tests/test-collector-integration.ps1 for ordinary-user copied collector runs and isolated reader fixtures. It uses no elevated access or production data. Archive the prior ignored artifacts/collector-safety-integration directory before a repeat. Real junction and hardlink tests target only a disposable sentinel directory. No elevated integration, hardware-hang injection, power-loss, concurrent attacker or installer ACL qualification is claimed.

Independent read-only Copilot review completed on the initial collector sources. It correctly emphasized the protected tree assumption but misread the lock disposition as OPEN_EXISTING; OPEN_ALWAYS (4) and fresh-tree integration demonstrate actual creation. No other material blocker was identified by that review. The subsequent fixed-temp reclaim and schema changes were qualified locally; the review was not an exhaustive security assessment.

COL-01 has improved defense in depth but remains open for installer trust-boundary qualification. COL-03 is addressed for tested per-device exceptions. COL-04 is improved for tested single-write failures and stale marker handling; simultaneous write failures remain mitigated by reader expiry. No production deployment or public publication.
