# PCDiagnostics

Read-only, AI-accessible Windows workstation diagnostics. A fixed-function privileged .NET collector exposes hardware readings to ordinary-user PowerShell clients. Native Windows and NVIDIA providers add operating-system, process, storage and network diagnostics.

**Private development candidate v0.3.0-rc.4. Not a public release or general-purpose installer.** Existing machine deployment is separate from this source tree. No supported new-machine installer yet.

## Structure
- src/collector: .NET 10 fixed-function collector and protected lower-level reader (collector v0.2.0-dev.2).
- src/cli: modular unified PowerShell 7 CLI (v0.3.0-rc.4), with a deterministic standalone bundle.
- schemas: versioned diagnostic-envelope, collector-snapshot and ten provider JSON contracts.
- tests: synthetic CLI contract and schema/build tests; opt-in live qualification for the original hardware profile.
- scripts: pinned dependency acquisition, build and test commands.
- docs: architecture, limitations and release gates.

## Build and test (Windows x64)
Use PowerShell 7.5+ and the pinned .NET 10 SDK (global.json). Download upstream dependencies separately, then build. No driver installation or elevation is performed by these commands.

    pwsh -NoProfile -File scripts/fetch-dependencies.ps1
    pwsh -NoProfile -File scripts/build.ps1
    pwsh -NoProfile -File scripts/test.ps1
    pwsh -NoProfile -File scripts/test-collector.ps1

The dependency script verifies the official upstream archive digest. An existing archive can be supplied with -Archive. Build accepts -Dotnet with an absolute SDK executable path. The default tests are synthetic and do not require a collector, GPU or privileged access. Live tests are explicitly opt-in and assume an already-qualified original hardware deployment.

## Diagnostic interface

    pwsh -NoProfile -File src/cli/pcdiag.ps1 help
    pwsh -NoProfile -File src/cli/pcdiag.ps1 status
    pwsh -NoProfile -File src/cli/pcdiag.ps1 diagnose

Hardware modes expect the protected collector installed under C:\Program Files\PCDiagnostics. JSON exit codes: 0 all selected providers OK, 2 partial/stale, 1 no usable provider. A diagnostic warning is separate from query success. Never infer absence of hardware throttling from zero Windows limit flags.

## Safety and privacy

No arbitrary privileged commands, network listener or automatic repairs. The collector and its dependencies must be protected by administrator-controlled ACLs; never schedule a binary in a writable Git checkout. Do not commit machine telemetry, task descriptors, user-specific receipts, credentials, downloaded dependencies or diagnostic logs. Build outputs and test evidence are ignored. See SECURITY.md and docs/architecture.md.

Project licensing is deliberately pending review before any public publication or redistributable package; see docs/dependencies.md.

The build creates artifacts/cli/pcdiag.ps1. Run the modular source for development or the generated standalone CLI for qualification. Do not copy it into the protected collector directory. The installed v0.2.0 remains separate.

The development CLI supports -DeadlineSeconds 1..300 for the overall contained report engine (0 derives a budget). See docs/deadline-and-history.md for guarantees and limits. Collector journal tests need the pinned SDK, no elevated hardware access. No production upgrade.

Collector safety and failure-isolation changes: docs/collector-hardening.md. After building, opt in to tests/test-collector-integration.ps1 to qualify ordinary-user copies; never execute the checkout elevated.

For local-only release candidate packaging and verification, see docs/release-candidate.md. Do not publish or install the package before the remaining release gates pass.

Offline protected deployment lifecycle: docs/deployment-lifecycle.md. Qualification roots only; no live collector task or physical uninstall.

Managed runtime qualification: docs/managed-runtime.md. Dedicated demand-only task; not a production launcher.

Managed handoff candidate: docs/managed-handoff.md. Qualification only; runtime acceptance remains required.

Unreleased lifecycle preparation: docs/recovery-and-retirement.md. Reconciliation and selected inactive payload retirement; 32 synthetic and 25 privileged checks passed; automatic scheduling and production migration remain pending.

Protected periodic recovery: docs/recovery-supervisor.md. Native periodic recovery and cleanup qualified (16/16); actual boot execution and production migration pending.

RC5 managed CLI and migration boundary: docs/managed-cli.md. Default legacy route preserved; explicit protected qualification target only. Candidate is local-only, not a production installation.

RC6 stable managed root and migration rehearsal: docs/production-migration.md. Native acceptance required before permanent cutover.
