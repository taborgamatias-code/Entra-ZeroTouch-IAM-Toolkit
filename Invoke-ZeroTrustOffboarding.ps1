#Requires -Version 7.4
<#
.SYNOPSIS
    Simulates an Entra ID and Exchange Online offboarding workflow with synthetic data.
.DESCRIPTION
    Author: Andres Taborga. Uses only the bundled fixtures and in-memory state.
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
param(
    [ValidatePattern('^[A-Za-z0-9._+-]+@example\.test$')]
    [string]$UserPrincipalName = 'employee@example.test',

    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$')]
    [string]$TicketID = 'DEMO-001',

    [guid]$ExpectedTenantId = '00000000-0000-4000-8000-000000000001',

    [ValidateSet('HappyPath', 'InheritedOnly', 'Protected', 'UnknownProtection', 'Synced',
        'ConversionFailure', 'VerificationFailure', 'UnknownMailbox', 'RetentionHold',
        'LargeMailbox', 'ArchiveMailbox', 'DynamicGroup', 'UnknownGroup', 'UnknownAssignment', 'RevocationFailure')]
    [string]$Scenario = 'HappyPath',

    [switch]$WriteAuditLog
)

$ErrorActionPreference = 'Stop'

function Get-StepRecord($Name, $Status, $Detail) {
    [pscustomobject]@{ Name = $Name; Status = $Status; Detail = $Detail }
}

function Get-PreflightIssue($Fixture, $State, $TenantId) {
    if ($TenantId -ne [guid]$Fixture.tenantId) { return 'Fixture tenant mismatch.' }
    if ($Fixture.protectedUPNs -isnot [array] -or !$Fixture.protectedUPNs.Count) {
        return 'Missing fixture protection policy.'
    }
    foreach ($protected in $Fixture.protectedUPNs) {
        if ($protected -isnot [string] -or $protected -notmatch '^[A-Za-z0-9._+-]+@example\.test\z') {
            return 'Invalid fixture protection policy.'
        }
    }
    if ($UserPrincipalName -in $Fixture.protectedUPNs) { return 'Target is on the protected account list.' }
    if ($UserPrincipalName -ne $Fixture.userPrincipalName) { return 'Target is absent from the fixture.' }
    if ($State.privilege -isnot [string] -or $State.privilege -ne 'Standard' -or
        $State.synced -isnot [bool] -or $State.synced) {
        return 'Protection or source-of-authority checks did not establish a standard cloud-only account.'
    }
}

function Invoke-MailboxSimulation($State) {
    if ($State.mailboxType -isnot [string] -or $State.mailboxType -ne 'UserMailbox') {
        return Get-StepRecord -Name 'ConvertMailbox' -Status 'ReviewRequired' -Detail 'Source mailbox type is unknown or unsupported.'
    }
    if ($State.conversionFails) {
        return Get-StepRecord -Name 'ConvertMailbox' -Status 'Failed' -Detail 'Fixture conversion request failed.'
    }
    return Get-StepRecord -Name 'ConvertMailbox' -Status 'Simulated' -Detail 'Fixture conversion request accepted.'
}

function Get-LicenseHoldReason($State, $Fixture, $MailboxVerified) {
    if (!$MailboxVerified) { return 'Shared mailbox conversion was not verified.' }
    if ($State.hold -isnot [bool] -or $State.hold -or $State.archive -isnot [bool] -or $State.archive -or
        ($State.bytes -isnot [long] -and $State.bytes -isnot [int]) -or $State.bytes -lt 0 -or $State.bytes -ge 50GB) {
        return 'Mailbox size, archive or retention requires review.'
    }
    if ($Fixture.groups -isnot [array] -or $Fixture.assignments -isnot [array] -or $State.unknownAssignment) { return 'License assignment source is unknown.' }
    foreach ($assignment in $Fixture.assignments) {
        if ($assignment -isnot [System.Collections.IDictionary] -or $assignment.sku -isnot [string] -or
            [string]::IsNullOrWhiteSpace($assignment.sku) -or !$assignment.Contains('sourceGroup')) {
            return 'License assignment source is unknown.'
        }
        if ($null -ne $assignment.sourceGroup) {
            $source = @($Fixture.groups | Where-Object { $_.id -eq $assignment.sourceGroup })
            if ($source.Count -ne 1 -or $assignment.sku -notin $source[0].skuIds) {
                return 'Inherited license evidence is incomplete.'
            }
        }
    }
}

$fixture = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'fixtures/offboarding.json') -Raw |
    ConvertFrom-Json -AsHashtable
if ($fixture -isnot [System.Collections.IDictionary] -or
    $fixture.baseline -isnot [System.Collections.IDictionary] -or
    $fixture.scenarios -isnot [System.Collections.IDictionary] -or
    $fixture.userPrincipalName -isnot [string] -or !$fixture.tenantId) {
    throw 'Invalid offboarding fixture structure.'
}
$state = $fixture.baseline
$Scenario = $fixture.scenarios.Keys | Where-Object { $_ -eq $Scenario }
if (!$Scenario -or $fixture.scenarios[$Scenario] -isnot [System.Collections.IDictionary]) {
    throw 'Missing or invalid synthetic scenario.'
}
foreach ($entry in $fixture.scenarios[$Scenario].GetEnumerator()) {
    $state[$entry.Key] = $entry.Value
}
if ($state.Contains('assignments')) {
    $fixture.assignments = $state.assignments
}
$steps = [System.Collections.Generic.List[object]]::new()
$operations = @('BlockSignIn', 'RevokeSignInSessions', 'ConvertMailbox', 'VerifyMailbox',
    'RemoveGroupMemberships', 'RemoveDirectLicenses')
$issue = Get-PreflightIssue -Fixture $fixture -State $state -TenantId $ExpectedTenantId
$approved = $false
if ($issue) {
    $steps.Add((Get-StepRecord -Name 'Preflight' -Status 'Blocked' -Detail $issue))
    $status = 'Blocked'
} else {
    $steps.Add((Get-StepRecord -Name 'Preflight' -Status 'Passed' -Detail 'Synthetic account and tenant checks passed.'))
    $approved = $PSCmdlet.ShouldProcess($UserPrincipalName, 'Run in-memory offboarding simulation')
    if (!$approved) {
        $status = if ($WhatIfPreference) { 'WhatIf' } else { 'Declined' }
    }
}
if (!$approved) {
    foreach ($operation in $operations) {
        $steps.Add((Get-StepRecord -Name $operation -Status 'Skipped' -Detail $status))
    }
} else {
    $steps.Add((Get-StepRecord -Name 'BlockSignIn' -Status 'Simulated' -Detail 'Fixture account sign-in disabled.'))
    if ($state.revokeFails) {
        $steps.Add((Get-StepRecord -Name 'RevokeSignInSessions' -Status 'Failed' -Detail 'Fixture revocation request failed.'))
    } else {
        $steps.Add((Get-StepRecord -Name 'RevokeSignInSessions' -Status 'Simulated' -Detail 'Fixture revocation request accepted.'))
    }
    $conversion = Invoke-MailboxSimulation $state
    $steps.Add($conversion)
    $verified = $conversion.Status -eq 'Simulated' -and $state.observedType -is [string] -and
        $state.observedType -eq 'SharedMailbox'
    if ($verified) {
        $steps.Add((Get-StepRecord -Name 'VerifyMailbox' -Status 'Verified' -Detail 'Synthetic read-back returned SharedMailbox.'))
    } elseif ($conversion.Status -ne 'Simulated') {
        $steps.Add((Get-StepRecord -Name 'VerifyMailbox' -Status 'Skipped' -Detail 'Fixture conversion did not run successfully.'))
    } else {
        $steps.Add((Get-StepRecord -Name 'VerifyMailbox' -Status 'Failed' -Detail "Fixture read-back returned $($state.observedType)."))
    }
    $holdReason = Get-LicenseHoldReason -State $state -Fixture $fixture -MailboxVerified $verified
    if ($fixture.groups -isnot [array]) {
        $steps.Add((Get-StepRecord -Name 'RemoveGroupMemberships' -Status 'Blocked' -Detail 'Missing membership evidence.'))
    } elseif (!$fixture.groups.Count) {
        $steps.Add((Get-StepRecord -Name 'RemoveGroupMemberships' -Status 'NoOp' -Detail 'No fixture memberships.'))
    }
    foreach ($group in $fixture.groups) {
        $name = "RemoveGroupMemberships/$($group.id)"
        $kind = if ($state.dynamicGroup -and $group.id -eq 'm365-plan') { 'Dynamic' } else { $group.kind }
        if ($group.id -isnot [string] -or !$group.id -or $kind -isnot [string] -or $kind -ne 'StaticCloud' -or $group.skuIds -isnot [array] -or
            ($state.unknownGroup -and $group.id -eq 'office')) {
            $steps.Add((Get-StepRecord -Name $name -Status 'ReviewRequired' -Detail 'Membership type or licensing metadata is unsupported or unknown.'))
        } elseif ($holdReason) {
            $steps.Add((Get-StepRecord -Name $name -Status 'Blocked' -Detail $holdReason))
        } else {
            $steps.Add((Get-StepRecord -Name $name -Status 'Simulated' -Detail 'Fixture membership removal.'))
        }
    }
    if ($holdReason) {
        $steps.Add((Get-StepRecord -Name 'RemoveDirectLicenses' -Status 'Blocked' -Detail $holdReason))
    } else {
        $direct = @($fixture.assignments | Where-Object { $null -eq $_.sourceGroup } |
            ForEach-Object { $_.sku } | Sort-Object -Unique)
        $detail = if ($direct.Count) { "Fixture direct SKU removal: $($direct -join ', ')." }
            else { 'Fixture contains no direct SKUs.' }
        $licenseStatus = if ($direct.Count) { 'Simulated' } else { 'NoOp' }
        $steps.Add((Get-StepRecord -Name 'RemoveDirectLicenses' -Status $licenseStatus -Detail $detail))
    }
    $status = if ($steps.Status -contains 'Failed' -or $steps.Status -contains 'Blocked' -or
        $steps.Status -contains 'ReviewRequired' -or $steps.Status -contains 'Skipped') { 'Partial' } else { 'Simulated' }
}

$record = [pscustomobject]@{
    SchemaVersion = 2
    Mode = 'OfflineSimulation'
    TimestampUtc = [datetime]::UtcNow.ToString('o')
    TicketID = $TicketID
    Target = $UserPrincipalName
    Scenario = $Scenario
    Status = $status
    Steps = $steps.ToArray()
}
if ($WriteAuditLog -and $approved) {
    $directory = Join-Path $PSScriptRoot 'AuditLogs'
    [void][IO.Directory]::CreateDirectory($directory)
    $path = Join-Path $directory "offboarding-$([guid]::NewGuid()).json"
    [IO.File]::WriteAllText($path, ($record | ConvertTo-Json -Depth 5))
}
$record
