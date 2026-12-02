# Changelog

## 0.3.0-dev.1 — engineering foundation candidate
- Split the unified CLI into five provider modules, runtime and entry script; build a deterministic standalone script.
- Reject invalid worker success envelopes and invalid typed provider contracts.
- Add versioned JSON Schema contracts for diagnostic reports and collector snapshots.
- Extend fault contracts and add schema/build regression tests.
- Keep the installed collector and CLI unchanged. This is a private review candidate, not a production release.

## 0.2.0 — private baseline
- Preserve the existing collector and unified CLI source.
- Include synthetic regression tests and opt-in hardware-profile live tests.
- Add pinned dependency bootstrap and local build/test entrypoints.
- Exclude private evidence, machine-specific deployment scripts and downloaded binaries.
- No changes to the existing installed collector or reader.
