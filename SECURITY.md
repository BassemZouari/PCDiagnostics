# Security model and reporting

Private development project; report security issues directly to the repository owner. Do not disclose machine identifiers, raw telemetry or credentials in issue reports.

The production collector is a fixed-function privileged process. Ordinary agents use read-only files and the CLI. The checkout and build outputs are not privileged deployment locations. A future installer must verify package integrity, protect executable/dependency paths, enforce ACLs, reject reparse points, and provide transaction-safe rollback. No broad elevation, arbitrary register writes, driver access ACL relaxation, shell execution endpoint, or network listener is in scope.

The current baseline is not a security certification. Before public release: independent review of privilege boundaries, dependency and licensing audit, threat modeling, installer/upgrade failure injection, supported hardware tests, and documented vulnerability reporting.
