# Release gates

- v0.2.0 baseline: source migration, pinned build inputs, synthetic regression, private repository.
- Engineering foundation: separate providers and schema contracts; deterministic fixtures; dependency inventory/SBOM, static analysis and CI.
- Deployment lifecycle: protected installation, upgrades, uninstallation and rollback; explicit operator authorization for privileged changes; isolated failure injection.
- Reliability: hung-process detection, normal reboot/sleep/wake evidence, multi-day overhead, bounded data, fault recovery.
- Diagnostic intelligence: evidence-backed correlations and actionable findings; avoid false causal claims.
- Public release: independent security review, licensing clearance, compatibility matrix, documentation, release packaging and owner approval.

Do not change live collector or expose the repository publicly simply because a milestone is tagged. Public visibility requires a separate explicit decision after release qualification.
