# Security policy

## Supported versions

| Version | Security fixes |
| --- | --- |
| 0.3.x (latest release) | Yes |
| Older releases and release candidates | No |

## Reporting a vulnerability

Report vulnerabilities privately through GitHub: on the repository's **Security** tab, choose **Report a vulnerability**. Do not open a public issue for a suspected vulnerability. Your report should include:

- the affected component (CLI, collector, protected reader or deployment tooling) and the version or commit
- the steps to reproduce, the expected and actual behavior, and the impact you believe it has
- only sanitized evidence: no machine names, serial numbers, user names, raw telemetry or credentials

This is a single-maintainer project. Expect an acknowledgement within 14 days. Fixes for confirmed issues are released as a new patch version, and the advisory credits the reporter unless you prefer otherwise.

## Security model

- **Standalone CLI** (`pcdiag.ps1`): runs as an ordinary user and is read-only. No elevation, network requests, listeners, arbitrary command execution or corrective actions. Provider workers run in Windows Job Objects with kill-on-close, bounded output capture and an overall deadline. Job containment manages process lifetime; it is not a sandbox for hostile code.
- **Collector**: a fixed-function program that must run as SYSTEM and uses a kernel driver (PawnIO) through LibreHardwareMonitor. It takes no commands and no arbitrary paths. It validates its directory chain and file identities (no reparse points or hardlinks) before writing, and publishes data atomically. These checks are defense in depth. They depend on the collector, its dependencies and its data directory being under an administrator/SYSTEM-protected tree. They do not defend against a malicious administrator or a concurrent writer inside that tree.
- **Deployment tooling** (`scripts/`): requires administrator consent for any change. It verifies archive digests independently, enforces restrictive ACLs, uses exclusive leases and generation guards, and fails closed on unknown state. It is reference tooling for documented paths, not a general installer. It is not code-signed, so you must verify its source yourself.

Out of scope: privilege escalation that needs an already-compromised administrator or SYSTEM account; issues in LibreHardwareMonitor, PawnIO, PowerShell, .NET or NVIDIA software (report those upstream); and misuse of the deployment tooling against undocumented paths.

## Known limitations

- No installer, publisher signing or build attestations. Integrity comes from SHA-256 digests published with each release and pinned upstream digests.
- Path and handle checks reduce, but do not eliminate, time-of-check/time-of-use risk when untrusted principals can write to the collector's ancestors. Keep the default Program Files ACLs.
- The independent reviews recorded in `docs/` were targeted engineering reviews, not a security certification.
