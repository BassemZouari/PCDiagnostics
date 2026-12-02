# CLI runtime hardening — v0.3.0-dev.2

The ordinary-user CLI now reads worker stdout and stderr concurrently in fixed 4096-character buffers. Stdout capture is capped at 20,000,000 decoded characters, stderr is counted and discarded with a 65,536-character cap. This limits retained stream data rather than total process memory or bytes on the wire. The deadline covers worker execution and pipe drainage; schema parsing happens after capture. Exceeding either cap fails only that provider, and the next provider can still run. Cleanup attempts termination of the owned worker tree and reports unconfirmed worker termination. Parent-death containment and independently detached descendants after root exit remain open: Process.Kill(entireProcessTree) is not a Windows job-object guarantee.

The same provider schema file drives source and standalone bundle validation. The schema contains definitions for ten success envelopes. The runtime selects a local definition by known provider name, validates the captured JSON, and rejects inconsistent hardware sensor totals. Envelope validation covers required provider data, core scalar fields, array types, selected nested sensor/process/limit/NVMe fields and nullability; it is not an exhaustive schema for every optional provider-specific field. Use the existing diagnostic envelope schema to validate final reports. Schema version 1 and diagnostic exit semantics are unchanged. The schema is not a substitute for source provenance, permissions, or independently validated sensor accuracy.

Fault fixtures exercise exact runtime orchestration with smaller test-only caps, malformed responses, stdout/stderr overflow, exact boundaries, UTF-8 output, timeout and worker/child termination. They create only disposable ordinary-user processes. Raw fixture output and test evidence stay outside Git. Live qualification still uses the original hardware profile; hosted CI and broader compatibility remain separate gates.

Privileged collector code and production installation are not changed by this candidate. See collector-review.md for independently reviewed follow-up work.

## Independent runtime review and qualification

A separate read-only Copilot review of the runtime and bundler completed. It confirmed the incremental capture limits and common schema source, and identified two remaining containment blockers:

- RUN-01: an abrupt parent death or a child detached after the worker root exits can bypass process-tree cleanup. The successful live-root/child timeout fixture does not establish parent-death containment. Qualify a Windows job-object kill-on-close implementation with assignment before child execution, sibling isolation and failure-injection tests before declaring containment complete.
- RUN-02: the worker/capture deadline does not bound synchronous JSON parsing and schema validation. Input size is bounded, but a full provider-operation deadline requires a bounded validation execution boundary. Do not claim a hard end-to-end deadline until this is addressed.

The earlier runtime already attempted process-tree termination on timeout; this candidate extends cleanup to unsuccessful capture paths and verifies the behavior with a real disposable descendant. The collector findings in collector-review.md are open or partially mitigated. Do not merge as a stable release while these engineering gates remain open.

Local qualification: 13/13 live modes, 16/16 fault/containment checks, 5/5 extended contracts and 11/11 schema/build checks (45 total). All live report envelopes passed schema validation; existing storage limitations remain explicitly partial. Raw evidence and delegated review output stay outside Git. Comprehensive diagnose took about 19.4 s in this run; schema validation adds overhead, and measurements are not controlled benchmarks. Hosted CI has not run. No production activation.

## Follow-up in dev.3

RUN-01 is addressed for tested process-lifecycle paths by creation-time job assignment and kill-on-close; see job-containment.md for scope, independent review and acceptance evidence. The earlier parent/descendant limitation describes dev.2. RUN-02 remains open. No collector or production upgrade has occurred.

## Follow-up in dev.4

RUN-02 is addressed for the overall supervised report budget, including JSON validation and assembly. Individual provider capture budgets remain; there is not a separate hard validation deadline for each provider. Native launch, teardown and final output are not hard real-time bounded. See deadline-and-history.md.
