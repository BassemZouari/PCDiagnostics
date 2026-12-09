# Release gates

- v0.2.0 baseline: source migration, pinned build inputs, synthetic regression, private repository.
- Engineering foundation: separate providers and schema contracts; deterministic fixtures; dependency inventory/SBOM, static analysis and CI.
- Deployment lifecycle: protected installation, upgrades, uninstallation and rollback; explicit operator authorization for privileged changes; isolated failure injection.
- Reliability: hung-process detection, normal reboot/sleep/wake evidence, multi-day overhead, bounded data, fault recovery.
- Diagnostic intelligence: evidence-backed correlations and actionable findings; avoid false causal claims.
- Public release: independent security review, licensing clearance, compatibility matrix, documentation, release packaging and owner approval.

Do not change the live collector because a milestone is tagged.

## Status at v0.3.0 (first public release, 2026-12-09)

- Done: modular CLI with schema contracts, job containment and deadlines; collector hardening; deterministic build and package verification; protected deployment store, managed handoff, recovery supervisor and production migration on the reference workstation; reboot recovery observed; MIT license and third-party license inventory; hosted Windows CI on push and pull request; owner-approved public release.
- Open: a supported installer and publisher signing or build attestations; a compatibility matrix beyond the reference workstation; hung-but-running collector detection; sleep/wake and multi-day overhead evidence; per-provider payload schemas for all optional fields.
