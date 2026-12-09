# RC5 managed diagnostics interface

The existing 13-mode CLI defaults to the legacy production collector. An explicit -ManagedRoot selects a dedicated protected qualification store. Both job-containment layers forward that argument. The selected root must satisfy the existing managed-store name, location and ACL contract. There is no implicit fallback to legacy hardware or history.

The standalone CLI embeds an allowlist of exact shared read-only lifecycle function definitions at build time; it does not embed deployment, task-registration, supervisor-installation or retirement mutators. Live hardware uses the same generation/digest, task, process creation identity, snapshot/status and failure-marker validation as the qualified managed reader. It returns deploymentDigest and deploymentGeneration in the hardware provider data. Unqualified live managed data is rejected (provider error, no sensor values); other independent providers may still produce a partial report.

Managed history reads the protected store without invoking an arbitrary script from it. It permits historical records across deployment digests and stopped deployments. It limits eligible daily files to eight, each to 24 MiB, each parsed line to 65,536 characters, and the returned records to MaxSamples (at most 2,000). Only newline-committed records with canonical digest and positive process/sequence identities are accepted. Invalid or incomplete lines, out-of-day/future records and truncation affect completeness. Oversized files or invalid UTF-8 fail closed. Historical readings do not establish current worker health.

Example (PowerShell 7, ordinary user):
```powershell
& ./artifacts/cli/pcdiag.ps1 status -ManagedRoot '<verified qualification store>'
& ./artifacts/cli/pcdiag.ps1 history -ManagedRoot '<verified qualification store>' -Minutes 60
```

The versioned RC5 payload retains the fixed 13-file format and the collector 0.2.0-dev.4. Lifecycle tooling is bound to the exact trusted source revision, not executed from an unverified archive. Package verification is by externally trusted SHA-256; it is not publisher signing. The legacy collector and CLI remain installed unchanged. No production-root widening, task cutover or history migration has been performed.

Production migration requires an explicit stable protected root, actual boot qualification, verified startup/recovery and cutover/rollback of the ordinary-user CLI, and preservation of legacy history. Keep the existing collector and reader available as an independent rollback path; never enable two production workers or silently combine telemetry generations. Do not copy qualification-root names into a permanent production installation.

## Acceptance - 2026-12-02

Package source: 6a24367e087847480e4a607421ace9ddcd3963ac. SHA256: B447CDE75FE7D5AA0FEB376D266996418CFEA35FD141B984C6DBCFD48B1105D3. Fixed 13-file archive, 3,324,922 bytes. The 58 legacy regression checks passed before the final blank-argument validator; final packaged CLI passed nine inactive and nine live managed-store checks. Independent review identified the blank-argument edge case, corrected before packaging. Nine archive checks, 29 collector unit checks and 12 isolated collector integration checks passed. All tested payload files matched the final archive. The native RC5 worker qualified in a fresh protected fixture; ordinary-user read matched its generation and digest. Native and reader processes exited 0, qualification task removed, store inactive at generation 2 and history preserved. Production v0.2.0 remained healthy, same worker identity and no protected-file hash mismatches. Local evidence: artifacts/rc5-package-receipt.json and artifacts/rc5-managed-cli-qualification-summary.json. The final package has not been independently rebuilt twice; publisher signing, actual reboot, CI and production migration remain open.

## 0.3.0 qualification - 2026-12-09

The 0.3.0 standalone CLI passed 9/9 ordinary-user checks against the live stable production store with tests/test-managed-cli.ps1 -ExpectLive -HistoryMinutes 60 -LegacyStopped. These options were added because the test's original assumptions no longer hold after a week of production. First, the legacy collector is intentionally disabled after cutover, so its unchanged default route reports stale data. The check still fails without -LegacyStopped. Second, a full week of managed history (about 13 MiB per day) cannot be read within the 45-second history provider deadline. The installed 0.3.0-rc.6 CLI behaves the same: 7 days timed out at 58.7 s, and 24 hours took 52 s. 60 minutes takes about 13 s. The reader parses each line with a separate ConvertFrom-Json call. A faster reader that preserves validation is a follow-up and needs its own qualified transition. Production still uses the pinned 0.3.0-rc.6 launcher.

