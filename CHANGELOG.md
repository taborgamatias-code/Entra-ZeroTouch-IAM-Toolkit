# Changelog

## Unreleased — v2

### Added

- Offline PowerShell scenarios with tenant and account preflight, confirmation, preview, structured step outcomes and optional JSON audit files.
- Synthetic macOS triage, read-only local diagnostics and an optional IPv4 gateway probe.
- Pester and Bash regression suites, static analysis checks, a GitHub Actions workflow, a terminal demo and a sample audit report.

### Changed

- Replaced the earlier live offboarding path with fixture-only decisions. Both membership and direct license cleanup now depend on synthetic mailbox verification and preservation checks.
- Required PowerShell 7.4. A known empty assignment or membership list produces `NoOp`. Missing evidence still blocks cleanup.
- Preserved exact disabled-state diagnostics on nonzero exits. Unrecognized, conflicting and empty security output produces `Unknown`.
- Documented audit-write conditions, sensitive output handling and the limits of simulated verification.

### Validation boundary

Local tests use synthetic identities and command output. Live tenant operations, deployed CI and disabled security settings on physical devices have not been validated as part of this release.
