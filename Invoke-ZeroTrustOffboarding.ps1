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

    [ValidateSet('HappyPath', 'Protected', 'UnknownProtection', 'Synced',
        'ConversionFailure', 'VerificationFailure', 'UnknownMailbox', 'RetentionHold',
        'LargeMailbox', 'ArchiveMailbox', 'DynamicGroup', 'UnknownGroup', 'UnknownAssignment', 'RevocationFailure')]
    [string]$Scenario = 'HappyPath',

    [switch]$WriteAuditLog
)

$ErrorActionPreference = 'Stop'

function New-Step($Name, $Status, $Detail) {
    [pscustomobject]@{ Name = $Name; Status = $Status; Detail = $Detail }
}

function Get-PreflightIssue($Fixture, $State) {
    if ($ExpectedTenantId -ne [guid]$Fixture.tenantId) { return 'Fixture tenant mismatch.' }
    if ($UserPrincipalName -in $Fixture.protectedUPNs) { return 'Target is on the protected account list.' }
    if ($UserPrincipalName -ne $Fixture.userPrincipalName) { return 'Target is absent from the fixture.' }
    if ($State.privilege -ne 'Standard' -or $State.synced -ne $false) {
        return 'Protection or source-of-authority checks did not establish a standard cloud-only account.'
    }
}

function Invoke-MailboxSimulation($State) {
    if ($State.mailboxType -ne 'UserMailbox') {
        return New-Step 'ConvertMailbox' 'ReviewRequired' 'Source mailbox type is unknown or unsupported.'
    }
    if ($State.conversionFails) {
        return New-Step 'ConvertMailbox' 'Failed' 'Fixture conversion request failed.'
    }
    return New-Step 'ConvertMailbox' 'Simulated' 'Fixture conversion request accepted.'
}

function Get-LicenseHoldReason($State, $Fixture, $MailboxVerified) {
    if (!$MailboxVerified) { return 'Shared mailbox conversion was not verified.' }
    if ($State.hold -ne $false -or $State.archive -ne $false -or
        $State.bytes -isnot [ValueType] -or $State.bytes -lt 0 -or $State.bytes -ge 50GB) {
        return 'Mailbox size, archive or retention requires review.'
    }
    if ($State.unknownAssignment) { return 'License assignment source is unknown.' }
    foreach ($assignment in $Fixture.assignments) {
        if (!$assignment.sku -or !$assignment.Contains('sourceGroup')) {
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
$state = @{
    privilege = 'Standard'; synced = $false; mailboxType = 'UserMailbox'; observedType = 'SharedMailbox'
    hold = $false; archive = $false; bytes = 10GB
}
foreach ($entry in $fixture.scenarios[$Scenario].GetEnumerator()) {
    $state[$entry.Key] = $entry.Value
}
$steps = [System.Collections.Generic.List[object]]::new()
$operations = @('BlockSignIn', 'RevokeSignInSessions', 'ConvertMailbox', 'VerifyMailbox',
    'RemoveGroupMemberships', 'RemoveDirectLicenses')
$issue = Get-PreflightIssue $fixture $state
$approved = $false
if ($issue) {
    $steps.Add((New-Step 'Preflight' 'Blocked' $issue))
    $status = 'Blocked'
} else {
    $steps.Add((New-Step 'Preflight' 'Passed' 'Synthetic account and tenant checks passed.'))
    $approved = $PSCmdlet.ShouldProcess($UserPrincipalName, 'Run in-memory offboarding simulation')
    if (!$approved) {
        $status = if ($WhatIfPreference) { 'WhatIf' } else { 'Declined' }
    }
}
if (!$approved) {
    foreach ($operation in $operations) {
        $steps.Add((New-Step $operation 'Skipped' $status))
    }
} else {
    $steps.Add((New-Step 'BlockSignIn' 'Simulated' 'Fixture account sign-in disabled.'))
    if ($state.revokeFails) {
        $steps.Add((New-Step 'RevokeSignInSessions' 'Failed' 'Fixture revocation request failed.'))
    } else {
        $steps.Add((New-Step 'RevokeSignInSessions' 'Simulated' 'Fixture revocation request accepted.'))
    }
    $conversion = Invoke-MailboxSimulation $state
    $steps.Add($conversion)
    $verified = $conversion.Status -eq 'Simulated' -and $state.observedType -eq 'SharedMailbox'
    if ($verified) {
        $steps.Add((New-Step 'VerifyMailbox' 'Verified' 'Synthetic read-back returned SharedMailbox.'))
    } elseif ($conversion.Status -ne 'Simulated') {
        $steps.Add((New-Step 'VerifyMailbox' 'Skipped' 'Fixture conversion did not run successfully.'))
    } else {
        $steps.Add((New-Step 'VerifyMailbox' 'Failed' "Fixture read-back returned $($state.observedType)."))
    }
    $holdReason = Get-LicenseHoldReason $state $fixture $verified
    foreach ($group in $fixture.groups) {
        $name = "RemoveGroupMemberships/$($group.id)"
        $kind = if ($state.dynamicGroup -and $group.id -eq 'm365-plan') { 'Dynamic' } else { $group.kind }
        if ($kind -ne 'StaticCloud' -or $group.skuIds -isnot [array] -or
            ($state.unknownGroup -and $group.id -eq 'office')) {
            $steps.Add((New-Step $name 'ReviewRequired' 'Membership type or licensing metadata is unsupported or unknown.'))
        } elseif ($group.skuIds.Count -gt 0 -and $holdReason) {
            $steps.Add((New-Step $name 'Blocked' $holdReason))
        } else {
            $steps.Add((New-Step $name 'Simulated' 'Fixture membership removal.'))
        }
    }
    if ($holdReason) {
        $steps.Add((New-Step 'RemoveDirectLicenses' 'Blocked' $holdReason))
    } else {
        $direct = @($fixture.assignments | Where-Object { $null -eq $_.sourceGroup } |
            ForEach-Object { $_.sku } | Sort-Object -Unique)
        $detail = if ($direct.Count) { "Fixture direct SKU removal: $($direct -join ', ')." }
            else { 'Fixture contains no direct SKUs.' }
        $licenseStatus = if ($direct.Count) { 'Simulated' } else { 'Skipped' }
        $steps.Add((New-Step 'RemoveDirectLicenses' $licenseStatus $detail))
    }
    $status = if ($steps.Status -contains 'Failed' -or $steps.Status -contains 'Blocked' -or
        $steps.Status -contains 'ReviewRequired') { 'Partial' } else { 'Simulated' }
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
