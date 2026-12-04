# Entra ZeroTouch IAM Toolkit v2

A portfolio toolkit for demonstrating an Entra ID and Exchange Online offboarding workflow and collecting read-only macOS endpoint diagnostics. Both entry points default to synthetic data. The offboarding script runs exclusively offline with bundled fixtures and requires PowerShell 7.4 or later. Tenant credentials, Microsoft Graph and Exchange modules, and tenant permissions are unnecessary.

## Quick demonstration

A failed mailbox conversion can put retained mail at risk if cleanup proceeds. Run the demo from the repository root to see how the workflow handles that decision alongside a protected account and an inherited-only license.

```bash
pwsh -NoProfile -File ./examples/Show-OfflineDemo.ps1
bash macos-vip-endpoint-triage.sh --fixture
```

```text
Scenario          Outcome   Mailbox  Groups    Direct
--------          -------   -------  ------    ------
HappyPath         Simulated Verified Simulated Simulated
InheritedOnly     Simulated Verified Simulated NoOp
ConversionFailure Partial   Skipped  Blocked   Blocked
Protected         Blocked   Skipped  Skipped   Skipped
```

The mailbox column shows the verification step. A failed conversion skips verification and blocks cleanup. The inherited-only scenario has no direct SKU to remove. The demo prints step details and writes no files. [Full synthetic conversion-failure report](examples/conversion-failure.json)

## Architecture

```mermaid
flowchart TD
    A[CLI arguments and synthetic JSON] --> B{Valid input?}
    B -->|No| X[Stop with error]
    B -->|Yes| C{Tenant and account preflight}
    C -->|Blocked| D[Blocked report]
    C -->|Passed| E{ShouldProcess}
    E -->|Preview or declined| F[Skipped steps]
    E -->|Approved| G[Simulate sign-in block and revocation]
    G --> H[Simulate mailbox conversion and check read-back]
    H --> I{Verified shared mailbox and preservation checks passed?}
    I -->|No| J[Hold cleanup for review]
    I -->|Yes| K[Evaluate memberships and direct SKUs separately]
    J --> L[Aggregate all step outcomes]
    K --> L
    L --> M[Return simulation report]
    L -->|WriteAuditLog requested| N[Local JSON audit]
    D --> O[Return report only]
    F --> O
    subgraph macOS triage
        P[Default fixtures] --> Q[Parse diagnostic output and status]
        R[Optional local collection] --> Q
        Q --> S[Terminal report]
    end
```

## Run individual scenarios


Run these commands in PowerShell 7.4 or later from the repository root.

```powershell
./Invoke-ZeroTrustOffboarding.ps1 | ConvertTo-Json -Depth 5
./Invoke-ZeroTrustOffboarding.ps1 -Scenario VerificationFailure | ConvertTo-Json -Depth 5
./Invoke-ZeroTrustOffboarding.ps1 -UserPrincipalName emergency@example.test | ConvertTo-Json -Depth 5
./Invoke-ZeroTrustOffboarding.ps1 -WhatIf -WriteAuditLog
./Invoke-ZeroTrustOffboarding.ps1 -Confirm
```

The default fixture returns `Simulated`. The verification-failure fixture returns `Partial` and blocks both license-removal paths. The emergency account returns `Blocked` before any simulated operation. `-WhatIf` runs preflight, skips execution, and writes no file. `-Confirm` prompts once before simulation and any requested audit write. Inspect the report’s `Status` for the scenario outcome. A handled failure can return process exit code zero. Handled scenarios return a report even when blocked or partial.

## Audit files

| Run | Report | Audit file |
| --- | --- | --- |
| Approved, no audit switch | `Simulated` or `Partial` | None |
| Approved with `-WriteAuditLog` | `Simulated` or `Partial` | One new JSON file per run |
| Protected, unknown or mismatched target | `Blocked` | None, even with the switch |
| Passed preflight, then preview or refusal | `WhatIf` or `Declined` | None, even with the switch |
| Invalid arguments, unreadable JSON or invalid fixture structure | Terminating error | None |

An approved run writes under `AuditLogs/offboarding-<GUID>.json` beside the script when requested. An I/O failure raises an error and may leave an incomplete file. Use synthetic ticket IDs. [Security and data handling](SECURITY.md)

A `NoOp` step means the fixture establishes there is nothing to remove. It allows a `Simulated` outcome. A required step marked `Failed`, `Blocked`, `ReviewRequired` or `Skipped` yields `Partial` during an approved run. An absent collection differs from an explicitly empty collection.

## macOS triage

```bash
bash macos-vip-endpoint-triage.sh             # Synthetic output on macOS or Linux
bash macos-vip-endpoint-triage.sh --local     # Read-only macOS collection
bash macos-vip-endpoint-triage.sh --gateway-ping  # Also sends up to two pings to the IPv4 gateway
```

Triage reports uptime, root filesystem usage, FileVault, SIP, Gatekeeper, MDM enrollment, default IPv4 interface, resolver configuration, and the top five processes by CPU with their memory percentages. The gateway probe measures average ICMP round-trip time. Configured resolvers do not measure DNS response time, and enrollment status does not establish MDM health or policy compliance. Unexpected or unavailable signals are reported as `Unknown`. The root filesystem's figures describe the mounted filesystem and can reflect shared APFS capacity.

### Interpreting security diagnostics

The parser checks the whole message and exit status. The macOS `fdesetup(8)` manual documents exit 1 for FileVault off. Exact disabled messages with other ordinary nonzero exits retain the reported state and exit code. Treat qualified output as a diagnostic requiring confirmation. An empty response, mixed error text, unrecognized output or nonzero enabled response yields `Unknown`. The installed `spctl(8)` and `csrutil(8)` manuals do not establish a universal disabled-state exit code. Disabled-state behavior is covered by command substitutes. The tests never change device security settings.

## Offboarding safeguards

1. Preflight checks the expected fixture tenant and exact target. Protected identifiers, privileged or unclassified accounts, synced accounts and mismatches stop the simulation.
2. The workflow reports sign-in blocking and session revocation separately. A failed revocation remains visible in the overall `Partial` status. Microsoft documents a propagation delay and defines revocation in terms of refresh tokens and browser session cookies. [Microsoft Graph session revocation](https://learn.microsoft.com/en-us/graph/api/user-revokesigninsessions?view=graph-rest-1.0)
3. Mailbox conversion and read-back are separate steps. All membership removals and direct licenses are gated on a successful synthetic read-back of `SharedMailbox` and complete preservation checks. Read-back is a fixture value. The fixture policy retains licenses at or above 50 GiB, with archive or hold evidence, or when verification or assignment evidence is unresolved. [Microsoft shared mailbox conversion and licensing](https://learn.microsoft.com/en-us/microsoft-365/admin/email/convert-user-mailbox-to-shared-mailbox)
4. Direct SKU handling uses assignment provenance. An inherited-only SKU stays out of the direct removal step. Unsupported memberships, such as dynamic groups, require review. [Microsoft Graph license assignment state](https://learn.microsoft.com/en-us/graph/api/resources/licenseassignmentstate?view=graph-rest-1.0)

## Least-privilege reference

These are operation-level references for a separately reviewed live implementation. Graph consent and Entra operator roles are distinct, and Exchange Online has its own RBAC. Tenant discovery, eligibility checks, and post-change reads would need their own permission review. This version has no cloud adapter, mailbox delegation, or address-book changes.

| Operation | Microsoft-documented minimum and constraints |
| --- | --- |
| Update `accountEnabled` | `User.EnableDisableAccount.All` plus `User.Read.All`. Applicable Entra roles and target privilege restrictions also apply. [Update user](https://learn.microsoft.com/en-us/graph/api/user-update?view=graph-rest-1.0) |
| Request session revocation | `User.RevokeSessions.All`. [Revoke sign-in sessions](https://learn.microsoft.com/en-us/graph/api/user-revokesigninsessions?view=graph-rest-1.0) |
| Remove supported static group membership | `GroupMember.ReadWrite.All` and, for delegated access, a supported operator role or equivalent. Use the member reference endpoint ending in `/$ref`. Role-assignable and dynamic groups are outside this simulation's removal policy. [Remove member](https://learn.microsoft.com/en-us/graph/api/group-delete-members?view=graph-rest-1.0) |
| Remove a direct user license | `LicenseAssignment.ReadWrite.All` and, for delegated access, a supported operator role such as License Administrator. [Assign a user license](https://learn.microsoft.com/en-us/graph/api/user-assignlicense?view=graph-rest-1.0) |
| Convert and read back a mailbox | Use Exchange recipient permissions scoped to the required operations and recipients. Check `RecipientTypeDetails` on read-back. Hybrid mailboxes have additional source-of-authority requirements. [Convert a mailbox](https://learn.microsoft.com/en-us/exchange/recipients-in-exchange-online/manage-user-mailboxes/convert-a-mailbox), [Get-EXOMailbox](https://learn.microsoft.com/en-us/powershell/module/exchangepowershell/get-exomailbox?view=exchange-ps) |

Apple describes the platform features reported by triage in its documentation for [FileVault](https://support.apple.com/guide/security/volume-encryption-with-filevault-sec4c6dc1b6e/1/web/1), [SIP](https://support.apple.com/en-us/102149), [Gatekeeper](https://support.apple.com/guide/security/gatekeeper-and-runtime-protection-sec5599b66df/web), and [device enrollment](https://support.apple.com/en-us/guide/business/axma9a72e8a5/web). Parser fixtures represent sample command output. OS versions, permissions and configurations can affect local output.

## Tests

With Pester 5.7.1 available:

```powershell
Import-Module Pester -RequiredVersion 5.7.1
Invoke-Pester ./tests/Offboarding.Tests.ps1 -CI -Output Detailed
```

```bash
bash -n macos-vip-endpoint-triage.sh
bash -n tests/macos-fixtures.sh
bash tests/macos-fixtures.sh
```

GitHub Actions is configured to run both suites on macOS and Ubuntu. These tests establish fixture behavior. The scenario models decisions from supplied evidence. It does not persist account state or independently query a mailbox. Live Microsoft 365 and managed endpoint behavior remain unvalidated.

### Local verification

The local macOS run passed all 35 Pester 5.7.1 tests on each of PowerShell 7.4.6 and 7.6.0, plus 44 Bash assertions. PSScriptAnalyzer 1.24.0 and ShellCheck 0.11.0 reported zero diagnostics. These counts cover the synthetic test suites. Hosted CI remains unverified.

## Release notes

[Changelog](CHANGELOG.md) · [Security and data handling](SECURITY.md) · [Synthetic audit example](examples/conversion-failure.json)
