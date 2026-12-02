# Engineering foundation — v0.3.0-dev.1

This candidate preserves the existing privileged collector. It modularizes only the ordinary-user CLI and adds explicit contracts and tests. The installed v0.2.0 is not upgraded.

## Design

The entry script owns parameter validation, worker dispatch and final report construction. Five provider files contain hardware/history, Windows OS/storage/network/events/limits, NVIDIA GPU, process, and NVMe functions; runtime.ps1 owns subprocess orchestration. The standalone build concatenates an explicit ordered set of source files into artifacts/cli/pcdiag.ps1. It is reproducible for identical source contents after line-ending normalization. No dynamic module discovery. The source entrypoint and bundled entrypoint share one implementation. The protected reader is a separate component and must never be replaced by the unified CLI.

The worker success envelope requires an object, Boolean success and object payload; hardware freshness and availability must be typed, and other providers must declare Boolean completeness. Malformed results fail the affected section rather than being silently counted as success. Existing diagnostics, schemaVersion 1 and exit-code meanings are retained.

JSON Schema 2020-12 contracts cover the report envelope (including section success/failure shape) and collector snapshot. The report schema does not yet constrain all provider payload fields, enforce aggregate state consistency, or describe help/worker internals. Snapshot schema describes the existing collector; it does not itself enforce the filesystem trust boundary. Run synthetic and opt-in live tests to verify contracts.

## Qualification

The default test suite builds the CLI bundle and runs synthetic contract tests, extended provider findings/unsigned integer tests, and positive/negative schema plus deterministic build tests. Opt-in original-hardware live tests exercise the standalone bundle, not an installer. Tests and build outputs remain outside Git. Build uses the pinned SDK and checksum-verified LHM archive. Full cross-machine bit-identical .NET builds and supply-chain attestations are not yet established.

## Review and next gates

Manual code inspection identified a worker scope issue during modularization and permissive success-envelope validation; both were fixed. A delegated collector review through Claude was blocked by a usage limit; Codex returned a model-not-supported API error. No completed independent review is claimed. No privileged collector code changed.

Remaining: independent security review, per-provider payload schemas and broader platform/negative testing, isolated installer and rollback, process-tree containment under forced parent death, hard bounded output capture (current limit is checked after capture), dependency/SBOM and licensing clearance, real reboot/sleep/wake and multi-day reliability. Do not equate synthetic or local test passes with cross-machine production qualification. Keep hosted workflow manual until runner availability/authorization is established. Private branch/PR only; no public publication.
