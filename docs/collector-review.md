# Independent collector review — engineering foundation

A read-only Copilot review of the unchanged v0.2.0 collector source completed through the existing ACPX workflow. Claude had previously reached its usage limit and the Codex request returned an unsupported-model error; those attempts were not successful reviews. No reviewer was given write or terminal access.

## Findings and disposition

| ID | Priority | Finding | Disposition |
| --- | --- | --- | --- |
| COL-01 | P2 | Reparse checks occur after directory creation; the lease path is unchecked and check/open operations can race if a directory is writable by another process. | Existing administrator/SYSTEM-owned ACLs mitigate standard-user replacement. Before a supported installer, validate ownership, paths and lease file before use; review handle-based no-follow opens and fail-closed behavior. Open. |
| COL-02 | P2 | A partial JSONL write can leave an invalid record; subsequent append separates but does not repair it. | Reader counts malformed lines and the existing cap prevents unbounded growth. Implement rollback to original file length for write failures and explicit trailing-record recovery. Open. |
| COL-03 | P2 | Failure of one hardware update can discard all device readings; repeated failures terminate the collector. | Separate per-device collection failure from fatal storage/persistence errors; expose partial quality and failed-device evidence. Open. |
| COL-04 | P2 | Failed status writes can leave the prior running record. | Both readers already reject aged or mismatched snapshots; failures cannot be interpreted as fresh indefinitely. Add bounded collector-side failure evidence and regression tests for simultaneous output-write failures. Partially mitigated, open. |

This review is not an exhaustive security assessment or approval of arbitrary privileged deployment. The live protected collector is unchanged. Raw reviewer output remains in ignored local artifacts; the findings here are generic and contain no telemetry or machine-specific identifiers.

## Follow-up in dev.4

COL-02 is addressed in the development candidate by HistoryJournal (complete-record boundary, partial-tail truncation, append/flush rollback and explicit rollback-failure reporting). See deadline-and-history.md. This is not a production deployment or a guarantee against filesystem failure. COL-01, COL-03 and COL-04 remain open or partly mitigated.

## Follow-up in dev.5

COL-01 has defense-in-depth directory-chain and opened-file identity protection, verified with isolated junctions and hardlinks; ownership/ACL installer qualification remains open. COL-03 is addressed for tested hardware-device exceptions, not native hangs or whole-computer initialization failures. COL-04 now independently publishes a failure marker and validates freshness in both readers; if both writes fail, prior fresh pairs expire normally. See collector-hardening.md for scope, independent review and tests. No production upgrade.
