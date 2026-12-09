# Changelog

## 0.3.1 - 2026-12-09
- Version 0.3.1. Only the CLI changed; the collector component is unchanged (0.2.0-dev.5). 0.3.1 packages are accepted wherever 0.3.0 packages were. The protected recovery supervisor installed with 0.3.0-rc.6 accepts only 0.3.0-rc.6 packages, so the reference deployment adopts 0.3.1 through its ordinary-user launcher, not through a package change. See docs/production-migration.md.
- Read managed history about twice as fast with unchanged validation. Most of the time went into splitting each day file with a PowerShell `ReadLine` loop (about 1.5 s per 13 MiB file), which is now a single `String.Split` that yields the same lines. Records are parsed with `ConvertFrom-Json -InputObject` instead of a pipeline. On the reference store, the 7-day reader took 13 s instead of 26 s on identical bytes, with identical results. Through the standalone CLI, the history provider took 20.3 s instead of 30.6 s for 7 days and 10.1 s instead of 12.8 s for 24 hours, with identical overlapping samples. With the later changes in this release, the provider took 21.1 s instead of 26.7 s for 7 days and 9.3 s instead of 12.0 s for 24 hours, again with identical overlapping samples, and `tests/test-managed-cli.ps1` passed against the live store with a 24-hour window as well as 60 minutes.
- Known issue: a long window with `-MaxSamples 2000` can still exceed the deadline, because passing 2,000 full samples from the provider worker to the report is slow (7 days: about 58 s, in 0.3.0 as well). Use the default `-MaxSamples 360` or a shorter window.
- Parsing all of a file's lines in one `ConvertFrom-Json` call was measured and rejected: it was no faster, because building the PowerShell objects dominates. Parallel runspaces gained only about 20% and were not adopted.
- Split each day file into lines 1 MiB of text at a time. Splitting a whole file at once made memory grow with the number of lines: on a 24 MiB file of empty lines the reader peaked at about 1 GiB, against 418 MiB for 0.3.0 and about 230 MiB now. A line longer than 1 MiB is counted as invalid without being copied, so a 24 MiB single-line file peaks at 177 MiB (0.3.0: 418 MiB). The results are the same; the test compares them at chunk sizes from 1 to 4,096 characters, including CR and LF on either side of a chunk boundary.
- Add `tests/test-history-reader.ps1`, an ordinary-user differential test that compares the reader with the 0.3.0 per-line loop on fixtures. The fixtures cover malformed records, arrays, `null`, the 65,536-character limit, wrong-day and future timestamps, comments, line endings, a byte-order mark and a missing final newline.
- Tighten the history record identity check. 0.3.0 accepted a one-element JSON array that wraps a valid record, `processId` or `sequence` values such as `"abc"`, `[1]`, `true`, `4242.5` or an integer beyond Int64, and a `deploymentDigest` wrapped in an array, because `[pscustomobject]` is the `[psobject]` accelerator and PowerShell comparisons coerce types. 0.3.1 requires a JSON object with a string `timestamp` and `deploymentDigest` and positive integer `processId` and `sequence`, as the collector writes them, and counts other records as invalid lines. The collector never writes such records, and the live reference store returned identical results. The test checks nine such records against both the 0.3.0 loop and the new reader. Integer literals that Newtonsoft reads leniently, such as octal `010` and hex `0x1F`, are still accepted in both versions; the collector never writes them.

## 0.3.0 - 2026-12-09 - first public release
- Promote the 0.3.0-rc.6 code, which ran in production on the reference workstation, to 0.3.0. The CLI now reports version 0.3.0 and requires PowerShell 7.5 or later (`#Requires`). The collector component is unchanged (0.2.0-dev.5).
- Accept 0.3.0 packages wherever 0.3.0-rc.6 packages were accepted (package contract, stable production root, managed handoff). Existing 0.3.0-rc.6 deployments are unaffected.
- Qualify the reboot gate: after a normal Windows restart, a read-only ordinary-user observation found automatic post-boot recovery, unchanged deployment identities, one session-zero collector and fresh telemetry.
- License the project under MIT and document verified third-party licenses. Release artifacts contain only project-authored files.
- Run the Windows qualification workflow on pushes to main and pull requests, with actions pinned to commit SHAs and read-only credentials.
- Rewrite README and SECURITY.md for public use, including private vulnerability reporting.
- Known issue: managed history queries over many days of collector history can exceed the 45-second provider deadline (existing behavior). Use shorter windows.

## 0.3.0-rc.6 - stable managed production candidate
- Add the fixed stable production root and isolated task identities, with legacy task and collector exclusion.
- Add verified legacy preflight and reversible production migration rehearsal tooling.

## 0.3.0-rc.5 - managed diagnostics and recovery candidate
- Integrate the managed identity-qualified reader and bounded committed history into the standalone CLI, using an explicit target and no legacy fallback.
- Add protected periodic SYSTEM supervisor, verified boot configuration, automatic recovery and safe removal; 16 native checks passed. Actual reboot remains unqualified.
- Add idempotent reconciliation for a confirmed absent managed worker, preserving stopped/offline intent.
- Add digest-specific resumable physical retirement of fully inactive verified payloads, preserving data and control records.
- Qualify 32 ordinary-user lifecycle contracts and 25 privileged recovery/retirement checks against RC3/RC4 payloads; automatic scheduling remains pending.

## 0.3.0-rc.4 - managed handoff candidate
- Add managed generation-aware reader, deployment lease and transition records.
- Qualify live switch, precommit activation failure, rollback and explicit interrupted-transition recovery.
- Qualification-only tasks; no production routing.

## 0.3.0-rc.3 - isolated managed runtime candidate
- Derive stable qualification telemetry location from a constrained protected payload path.
- Include deployment digest in managed telemetry; qualify fixed demand-only SYSTEM startup, stop and restart.
- No live task handoff or production routing.

## 0.3.0-rc.2 - protected offline lifecycle candidate
- Add qualification-only immutable deployment store with generation-guarded activation, rollback and logical uninstall.
- Verify installed bytes, ACLs and archive digests before state transitions.
- Preserve legacy installation and retain inactive packages. No scheduled task integration.

## 0.3.0-rc.1 - private qualification candidate
- Build a deterministic local package from exact committed source and pinned dependencies.
- Verify external archive digest, strict allowlist and per-file manifest integrity.
- Add mutated-package acceptance tests. No binary publication or production upgrade.

## 0.3.0-dev.5 - collector hardening candidate
- Validate directory ancestry and opened leaf identity, reject reparse points and hardlinks before writes.
- Isolate hardware-device exceptions, retain bounded evidence and invalidate failed storage freshness.
- Publish independent failure marker; both readers validate snapshot/status identity and failure freshness.
- Qualify ordinary-user isolated collector, path and publication failures. No production deployment.

## 0.3.0-dev.4 - report deadlines and history journal candidate
- Contain the complete report engine, including parsing, validation and serialization, under an overall deadline.
- Reject incomplete report frames and preserve primary timeout classification during cleanup errors.
- Recover incomplete JSONL tails and roll back failed history appends; add linked-source collector tests.
- No production deployment.

## 0.3.0-dev.3 — native job containment candidate
- Launch workers using creation-time Windows Job Object association and explicit inherited handle lists.
- Verify job member cleanup, including root exit, parent death, nested jobs and sibling isolation.
- Preserve non-ASCII JSON data across console encodings.
- No changes to the privileged collector or live installation.

## 0.3.0-dev.2 — runtime hardening candidate
- Bound stdout and stderr capture incrementally, with worker deadlines and owned process-tree cleanup.
- Validate ten provider-specific response contracts from a shared source/bundle schema.
- Exercise malformed counts, oversized streams, exact limits, Unicode and disposable child-process timeouts.
- Complete independent collector review; track four follow-up findings, no privileged production changes.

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
