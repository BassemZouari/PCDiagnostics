# RC5 lifecycle preparation — reconciliation and physical retirement

This increment operates on already-qualified RC3/RC4 payloads. It changes lifecycle tooling, not the packaged collector or CLI. It remains qualification-only, in dedicated Program Files stores with demand-only SYSTEM tasks.

## Reconciliation

Invoke-ManagedHandoff -Action Reconcile is an administrator-only, lease-serialized operation with the existing expected-generation guard. A healthy running worker is not replaced. A stale but still present worker is not terminated on a single observation. When the authoritative running record matches the active digest and the known task is not running (or is absent), the operation checks exact worker absence, records a transition and reuses the existing verified Recover path. An interrupted transition is reconciled according to the committed generation and persisted running/stopped intent. A stopped or offline deployment is not automatically started. Unknown task identity, inconsistent state or unconfirmed process absence must fail closed.

The qualification harness injects a real exit into its own verified SYSTEM worker and invokes Reconcile in a bounded polling loop. This validates the repair operation, not a deployed periodic supervisor. Automatic scheduling, boot startup, hung-worker policy and production migration are separate gates.

## Physical retirement

Remove-VerifiedInactivePayload requires a fully inactive store, exact expected generation, no qualification task and confirmed absence of collector processes under the store. A trusted external release archive and its independently supplied digest must be available. The operation holds the deployment lease, verifies an entire installed payload, and moves that payload to a deterministic .retired-<digest> directory within the same protected payloads parent. It verifies all remaining entries against the external archive and deletes only explicitly recognized files and empty directories. An interrupted partial removal can resume from a verified subset. Unexpected files, reparse points, hardlinks, inconsistent ACLs or altered payload bytes prevent removal. No recursive deletion, whole-store deletion, data deletion or driver removal. Control records, telemetry and other payloads are preserved. Physical removal of a selected inactive generation does not remove all installation traces.

This is not a defense against concurrent malicious administrators. The protected Program Files ancestry, restrictive ACLs and exclusive deployment lease remain required. Do not execute from an unverified privileged source.

## Qualification

tests/test-managed-recovery-retirement.ps1 uses two distinct trusted package archives in a new protected fixture. It checks healthy no-op, actual worker exit, fresh replacement, generation preservation, stopped and inactive intent, rejection of active removal, pre-deletion interruption, unknown-file rejection, resumed partial deletion, idempotent retirement and byte-identical retained telemetry/control records. Actual acceptance is recorded separately in local receipts. No production modification or binary publication is authorized by this milestone.

Independent review: inactive and stopped reconciliation now confirms absence of any collector in the store, and inaccessible collector image paths fail closed. Existing runtime-record, canonical uppercase digest and no-reparse-point validators address the other reported concerns. Installing a digest while its retirement is incomplete is prohibited.

Ordinary-user synthetic qualification: tests/test-lifecycle-contracts.ps1 passed 32/32 with real RC3/RC4 archives, actual digest-addressed staging/rename/removal, and simulated task/process/ACL dependencies. It includes a real junction rejection, unknown and tampered content, resumed partial deletion and byte-identical retained telemetry/control records. The requested native elevation for the separate real worker-exit harness was canceled; no privileged fixture was created. Do not equate synthetic results with privileged acceptance. The versioned package remains RC4; these changes are an unreleased lifecycle increment.
