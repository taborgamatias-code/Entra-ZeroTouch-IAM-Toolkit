Describe 'Offline offboarding' {
    BeforeEach {
        $caseDir = Join-Path $TestDrive ([guid]::NewGuid())
        $entry = Join-Path $PSScriptRoot '../Invoke-ZeroTrustOffboarding.ps1'
        $copy = Join-Path $caseDir 'Invoke-ZeroTrustOffboarding.ps1'
        $fixtureDir = Join-Path $caseDir 'fixtures'
        New-Item -ItemType Directory -Path $fixtureDir -ErrorAction Stop | Out-Null
        Copy-Item -LiteralPath $entry -Destination $copy -ErrorAction Stop
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot '../fixtures/offboarding.json') -Destination $fixtureDir -ErrorAction Stop
    }

    It 'keeps the published sample consistent with the simulator' {
        $sample = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../examples/conversion-failure.json') -Raw |
            ConvertFrom-Json
        $result = & $entry -Scenario ConversionFailure
        $result.TimestampUtc = $sample.TimestampUtc
        ($result | ConvertTo-Json -Depth 5) | Should -Be ($sample | ConvertTo-Json -Depth 5)
    }

    It 'verifies the simulated mailbox before either license-removal path' {
        $result = & $entry
        $result.Mode | Should -Be 'OfflineSimulation'
        $result.Status | Should -Be 'Simulated'
        $names = $result.Steps.Name
        $verifyIndex = [array]::IndexOf($names, 'VerifyMailbox')
        $verifyIndex | Should -BeGreaterThan ([array]::IndexOf($names, 'ConvertMailbox'))
        $verifyIndex | Should -BeLessThan ([array]::IndexOf($names, 'RemoveGroupMemberships/m365-plan'))
        $verifyIndex | Should -BeLessThan ([array]::IndexOf($names, 'RemoveDirectLicenses'))
        ($result.Steps | Where-Object Name -eq 'VerifyMailbox').Status | Should -Be 'Verified'
        ($result.Steps | Where-Object Name -eq 'RemoveGroupMemberships/m365-plan').Status | Should -Be 'Simulated'
        ($result.Steps | Where-Object Name -eq 'RemoveDirectLicenses').Detail | Should -Be 'Fixture direct SKU removal: m365.'
    }

    It 'blocks preflight for <Scenario>' -ForEach @(
        @{ Scenario = 'Protected' }
        @{ Scenario = 'UnknownProtection' }
        @{ Scenario = 'Synced' }
    ) {
        $result = & $entry -Scenario $Scenario
        $result.Status | Should -Be 'Blocked'
        $result.Steps[0].Name | Should -Be 'Preflight'
        $result.Steps[0].Status | Should -Be 'Blocked'
        @($result.Steps | Where-Object Status -eq 'Skipped').Count | Should -Be 6
    }

    It 'blocks a protected identifier and an unknown target' {
        (& $entry -UserPrincipalName emergency@example.test).Steps[0].Detail | Should -Match 'protected account list'
        (& $entry -UserPrincipalName absent@example.test).Steps[0].Detail | Should -Match 'absent'
    }

    It 'blocks a mismatched fixture tenant' {
        (& $entry -ExpectedTenantId ([guid]::Empty)).Status | Should -Be 'Blocked'
    }

    It 'returns a preview without writing an audit file under WhatIf' {
        $result = & $copy -WhatIf -WriteAuditLog
        $result.Status | Should -Be 'WhatIf'
        @($result.Steps | Where-Object Status -eq 'Skipped').Count | Should -Be 6
        Join-Path $caseDir 'AuditLogs' | Should -Not -Exist
    }

    It 'writes no audit directory for a blocked scenario' {
        (& $copy -Scenario Protected -WriteAuditLog).Status | Should -Be 'Blocked'
        Join-Path $caseDir 'AuditLogs' | Should -Not -Exist
    }

    It 'rejects invalid command arguments before audit creation' {
        { & $copy -Scenario Invalid -WriteAuditLog } | Should -Throw
        { & $copy -ExpectedTenantId 'invalid' -WriteAuditLog } | Should -Throw
        { & $copy -Unsupported -WriteAuditLog } | Should -Throw
        Join-Path $caseDir 'AuditLogs' | Should -Not -Exist
    }

    It 'writes unique, parseable audit logs on explicit simulation runs' {
        & $copy -WriteAuditLog | Out-Null
        & $copy -WriteAuditLog | Out-Null
        $logs = @(Get-ChildItem (Join-Path $caseDir 'AuditLogs') -Filter '*.json')
        $logs.Count | Should -Be 2
        (Get-Content -LiteralPath $logs[0].FullName -Raw | ConvertFrom-Json).Status | Should -Be 'Simulated'
    }

    It 'rejects unsafe ticket IDs and non-fixture domains' {
        { & $entry -TicketID '../escape' } | Should -Throw
        { & $entry -UserPrincipalName person@example.com } | Should -Throw
    }

    It 'preserves both license paths for <Scenario>' -ForEach @(
        @{ Scenario = 'ConversionFailure'; VerifyStatus = 'Skipped' }
        @{ Scenario = 'VerificationFailure'; VerifyStatus = 'Failed' }
        @{ Scenario = 'UnknownMailbox'; VerifyStatus = 'Skipped' }
        @{ Scenario = 'RetentionHold'; VerifyStatus = 'Verified' }
        @{ Scenario = 'LargeMailbox'; VerifyStatus = 'Verified' }
        @{ Scenario = 'ArchiveMailbox'; VerifyStatus = 'Verified' }
        @{ Scenario = 'UnknownAssignment'; VerifyStatus = 'Verified' }
    ) {
        $result = & $entry -Scenario $Scenario
        $result.Status | Should -Be 'Partial'
        ($result.Steps | Where-Object Name -eq 'VerifyMailbox').Status | Should -Be $VerifyStatus
        ($result.Steps | Where-Object Name -eq 'RemoveGroupMemberships/m365-plan').Status | Should -Be 'Blocked'
        ($result.Steps | Where-Object Name -eq 'RemoveDirectLicenses').Status | Should -Be 'Blocked'
    }

    It 'flags unknown group metadata without simulating removal' {
        $result = & $entry -Scenario UnknownGroup
        $result.Status | Should -Be 'Partial'
        ($result.Steps | Where-Object Name -eq 'RemoveGroupMemberships/office').Status | Should -Be 'ReviewRequired'
    }

    It 'leaves a dynamic license-bearing membership for review' {
        $result = & $entry -Scenario DynamicGroup
        $result.Status | Should -Be 'Partial'
        ($result.Steps | Where-Object Name -eq 'RemoveGroupMemberships/m365-plan').Status | Should -Be 'ReviewRequired'
        ($result.Steps | Where-Object Name -eq 'RemoveDirectLicenses').Detail | Should -Be 'Fixture direct SKU removal: m365.'
    }

    It 'keeps a failed revocation visible alongside later simulated steps' {
        $result = & $entry -Scenario RevocationFailure
        $result.Status | Should -Be 'Partial'
        ($result.Steps | Where-Object Name -eq 'RevokeSignInSessions').Status | Should -Be 'Failed'
        ($result.Steps | Where-Object Name -eq 'VerifyMailbox').Status | Should -Be 'Verified'
    }

    It 'blocks a protected address independent of case and confirmation flags' {
        $result = & $copy -UserPrincipalName EMERGENCY@example.test -Confirm:$false -WriteAuditLog
        $result.Status | Should -Be 'Blocked'
        $result.Steps.Status | Should -Not -Contain 'Simulated'
        Join-Path $caseDir 'AuditLogs' | Should -Not -Exist
    }

    It 'holds every membership after a failed conversion' {
        $result = & $entry -Scenario conversionfailure
        ($result.Steps | Where-Object Name -eq 'ConvertMailbox').Status | Should -Be 'Failed'
        ($result.Steps | Where-Object Name -like 'RemoveGroupMemberships/*').Status |
            Should -Not -Contain 'Simulated'
    }

    It 'persists the partial outcome when explicitly requested' {
        $result = & $copy -Scenario ConversionFailure -TicketID DEMO-PARTIAL -WriteAuditLog
        $reports = Get-ChildItem (Join-Path $caseDir 'AuditLogs') -Filter '*.json' |
            ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json }
        ($reports | Where-Object TicketID -eq 'DEMO-PARTIAL').Status | Should -Be 'Partial'
        $result.Status | Should -Be 'Partial'
    }

    It 'distinguishes a direct license no-op from inherited cleanup' {
        $result = & $entry -Scenario InheritedOnly
        $result.Status | Should -Be 'Simulated'
        ($result.Steps | Where-Object Name -eq 'RemoveDirectLicenses').Status | Should -Be 'NoOp'
        ($result.Steps | Where-Object Name -eq 'RemoveGroupMemberships/m365-plan').Status | Should -Be 'Simulated'
    }

    Context 'Incomplete synthetic evidence' {
        BeforeEach {
            $file = Join-Path $fixtureDir 'offboarding.json'
            $data = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json -AsHashtable
            $data.baseline | Should -Not -BeNullOrEmpty
        }
        It 'rejects malformed fixture input without writing an audit' {
            foreach ($invalid in @('{', '[]', '{}', '{"baseline":[],"scenarios":{}}')) {
                Set-Content -LiteralPath $file -Value $invalid
                { & $copy -WriteAuditLog } | Should -Throw
            }
            Join-Path $caseDir 'AuditLogs' | Should -Not -Exist
        }

        It 'blocks missing or invalid account protection evidence' {
            $data.protectedUPNs = @('')
            $data | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $file
            (& $copy).Status | Should -Be 'Blocked'
            $data.Remove('protectedUPNs')
            $data | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $file
            (& $copy).Status | Should -Be 'Blocked'
        }

        It 'holds cleanup without <Field> evidence' -ForEach @('hold', 'archive', 'bytes' | ForEach-Object { @{ Field = $_ } }) {
            $data.baseline.Remove($Field)
            $data | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $file
            $result = & $copy
            $result.Status | Should -Be 'Partial'
            ($result.Steps | Where-Object Name -eq 'RemoveDirectLicenses').Status | Should -Be 'Blocked'
        }

        It 'distinguishes missing assignments from an empty collection' {
            $data.Remove('assignments')
            $data | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $file
            (& $copy).Status | Should -Be 'Partial'
            $data.assignments = @()
            $data.groups = @()
            $data | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $file
            $result = & $copy
            $result.Status | Should -Be 'Simulated'
            @($result.Steps | Where-Object Status -eq 'NoOp').Count | Should -Be 2
        }

        It 'blocks a target with missing privilege evidence' {
            $data.baseline.Remove('privilege')
            $data | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $file
            (& $copy).Status | Should -Be 'Blocked'
        }

        It 'holds licenses without a read-back' {
            $data.baseline.Remove('observedType')
            $data | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $file
            $result = & $copy
            $result.Status | Should -Be 'Partial'
            ($result.Steps | Where-Object Name -eq 'RemoveDirectLicenses').Status | Should -Be 'Blocked'
        }

        It 'records an inherited-only license without claiming direct removal' {
            $data.assignments = @($data.assignments | Where-Object { $null -ne $_.sourceGroup })
            $data | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $file
            $result = & $copy
            $result.Status | Should -Be 'Simulated'
            ($result.Steps | Where-Object Name -eq 'RemoveDirectLicenses').Status | Should -Be 'NoOp'
        }
    }
}
