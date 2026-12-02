# v0.3.0-rc.1 candidate qualification

This is a private engineering release candidate, not an installed upgrade or public release. The package pairs CLI 0.3.0-rc.1 with the tested development collector 0.2.0-dev.2. It does not include PawnIO, an installer, SDK, telemetry, secrets, or upstream debug files.

## Reproducible package

Run scripts/package.ps1 -Archive <verified upstream archive> -Dotnet <pinned SDK executable> on Windows x64 from a clean committed source tree. It builds an exact Git archive in a fresh ignored directory, verifies the LHM release archive SHA256 before extracting, uses the pinned SDK, and packages 13 explicitly named payload files and a manifest. Stable entry order and timestamps, no compression, and deterministic source/bundle compilation support byte-for-byte repeatability on the qualified host. The manifest records source revision, pinned upstream archive hash, SDK version, and payload lengths/hashes.

Get-VerifiedRelease requires an externally supplied SHA256, checks the archive opened under a read share, rejects unknown, duplicate, missing, case-variant and oversized entries, verifies bounded decompression and all manifest payload hashes. It returns verified byte arrays keyed by fixed paths; it does not perform general archive extraction or privileged writes. A hash from an untrusted archive is not authentication; the external digest must come from trusted acceptance evidence. The package is unsigned and local-only until licensing/redistribution and signing policy are reviewed.

Tests/test-release-package.ps1 exercises the package verifier with actual mutated ZIP files. Local build reproducibility is not a cross-host attestation. Protected installer creation, elevated upgrade/rollback, ACL authorization, CI and multi-machine qualification remain separate gates. Never schedule a binary directly from a writable checkout or package staging folder.

No binary artifacts or personal evidence are committed or published by this milestone.
