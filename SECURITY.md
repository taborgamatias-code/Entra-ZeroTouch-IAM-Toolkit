# Security and data handling

## Scope

This version demonstrates offboarding decisions using synthetic JSON. The PowerShell entry point has no Microsoft Graph or Exchange adapter. It cannot check a tenant, enumerate privileged identities, convert a mailbox, change membership, revoke sessions or verify a real license assignment. The expected tenant ID and the protected account list apply only to the fixture.

Use reviewed local copies of the scripts and fixtures. Fixture data controls the simulated outcomes. Local reports have no signature, tamper detection or retention policy. They are demonstration artifacts and provide no evidence of a real administrative action.

## Handling reports

Use synthetic identifiers. An approved simulation with `-WriteAuditLog` records the supplied ticket, target, scenario, UTC timestamp, outcome and step details under `AuditLogs/`. Preflight blocks, previews and declined confirmations produce no audit file. See the [audit rules](README.md#audit-files) for error cases.

The macOS default reads fixture files. `--local` queries this Mac, and `--gateway-ping` also sends a gateway probe when an IPv4 gateway is available. Output can include internal DNS addresses and process paths. Keep local reports private. Review staged files before sharing. Ignore patterns cover common report and credential filenames, with no protection for arbitrary names or previously tracked files.

## Reporting a concern

Use GitHub private vulnerability reporting if the repository offers it. Otherwise request a private contact channel from the maintainer. Share the affected revision, platform, expected behavior and a minimal synthetic reproduction. Keep credentials, real user identifiers, internal addresses and raw operational logs out of public reports.
