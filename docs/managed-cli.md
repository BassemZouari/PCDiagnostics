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
