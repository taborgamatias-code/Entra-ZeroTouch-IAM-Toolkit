#Requires -Version 7.4
$ErrorActionPreference = 'Stop'
$entry = Join-Path $PSScriptRoot '../Invoke-ZeroTrustOffboarding.ps1'
$results = foreach ($scenario in 'HappyPath', 'InheritedOnly', 'ConversionFailure', 'Protected') {
    & $entry -Scenario $scenario
}

'ENTRA ZEROTOUCH  /  OFFLINE SIMULATION'
'employee@example.test   |   DEMO-001   |   Synthetic data'
''
$results | ForEach-Object {
    [pscustomobject]@{
        Scenario = $_.Scenario
        Outcome = $_.Status
        Mailbox = ($_.Steps | Where-Object Name -eq 'VerifyMailbox').Status
        Groups = ($_.Steps | Where-Object Name -like 'RemoveGroupMemberships*').Status |
            Sort-Object -Unique
        Direct = ($_.Steps | Where-Object Name -eq 'RemoveDirectLicenses').Status
    }
} | Format-Table -AutoSize
'CONVERSION FAILURE  /  Step detail'
($results | Where-Object Scenario -eq 'ConversionFailure').Steps |
    Format-Table Name, Status, Detail -Wrap
