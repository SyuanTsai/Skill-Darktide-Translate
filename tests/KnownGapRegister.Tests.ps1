# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0

Describe 'Known gap register contract' {
    BeforeAll {
        Set-StrictMode -Version Latest
        $repositoryRoot = Split-Path -Parent $PSScriptRoot
        $checkerPath = Join-Path $repositoryRoot 'scripts/Test-KnownGapRegister.ps1'
        $policyPath = Join-Path $repositoryRoot 'skills/auto-update-darktide-mod/references/known-gap-acceptance.md'

        function New-GapEntry {
            [ordered]@{
                id = 'sample-gap'
                title = 'Unsupported key'
                origin = 'SYP-717 / Skill #70'
                direction = 'false-block'
                class = 'false-block'
                severity = 'P3'
                status = 'accepted'
                introducedIn = 'b955d06'
                version = '0.7.1'
                scope = 'Localization format'
                failClosedBoundary = 'Unsupported format is BLOCKED.'
                independentDefenses = @('BLOCKED stops writeback.')
                limitDisclosure = 'references/localization-coverage.md#known-limitations'
                trackingIssue = 'SYP-718'
                decisionRef = 'references/decision.md'
                reviewCondition = 'Review when the Skill version changes.'
                sample = 'numbers = 1 .. "x"'
                expected = 'The numeric concatenation evaluates to 1x.'
            }
        }

        function New-GapRegisterFixture {
            param(
                [object[]] $Entries = @((New-GapEntry)),
                [string] $DecisionText = "Decision: ACCEPT_WITH_CONDITIONS`n`n## NOT VERIFIED`n`nNone."
            )

            $fixtureRoot = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $referenceRoot = Join-Path $fixtureRoot 'skills/auto-update-darktide-mod/references'
            [void](New-Item -ItemType Directory -Path $referenceRoot -Force)
            Set-Content -LiteralPath (Join-Path $referenceRoot 'decision.md') -Value $DecisionText -Encoding utf8

            $registerPath = Join-Path $fixtureRoot 'register.json'
            @{ schemaVersion = 1; entries = $Entries } | ConvertTo-Json -Depth 4 |
                Set-Content -LiteralPath $registerPath -Encoding utf8
            @{
                RepositoryRoot = $fixtureRoot
                RegisterPath = $registerPath
                PassThru = $true
            }
        }
    }

    It 'UnitT10_ValidatesTheRepositoryRegister' {
        $result = & $checkerPath -PassThru

        $result.result | Should -BeExactly 'passed'
        $result.entriesChecked | Should -BeGreaterThan 0
    }

    It 'UnitT20_AcceptsDocumentedP3FalseBlocks' {
        $fixture = New-GapRegisterFixture
        $result = & $checkerPath @fixture

        $result.result | Should -BeExactly 'passed'
        $result.entriesChecked | Should -Be 1
    }

    It 'UnitT30_RejectsAcceptedP1' {
        $entry = New-GapEntry
        $entry.direction = 'wrong-pass'
        $entry.class = 'silent'
        $entry.severity = 'P1'
        $fixture = New-GapRegisterFixture -Entries @($entry)

        { & $checkerPath @fixture } | Should -Throw "*Entry 'sample-gap'*P1 cannot have status accepted*"
    }

    It 'UnitT40_RejectsAnAcceptedEntryMissing_<Field>' -ForEach @(
        @{ Field = 'failClosedBoundary' }
        @{ Field = 'independentDefenses' }
        @{ Field = 'limitDisclosure' }
        @{ Field = 'trackingIssue' }
    ) {
        $entry = New-GapEntry
        $entry.Remove($Field)
        $fixture = New-GapRegisterFixture -Entries @($entry)

        { & $checkerPath @fixture } | Should -Throw "*Entry 'sample-gap'*$Field must be a non-empty*"
    }

    It 'UnitT45_RejectsEmptyAcceptedFieldsAndReportsThemTogether' {
        $entry = New-GapEntry
        $entry.failClosedBoundary = ' '
        $entry.independentDefenses = @()
        $entry.limitDisclosure = ''
        $entry.trackingIssue = $null
        $fixture = New-GapRegisterFixture -Entries @($entry)

        { & $checkerPath @fixture } | Should -Throw '*4 error(s)*failClosedBoundary*limitDisclosure*trackingIssue*independentDefenses*'
    }

    It 'UnitT50_RejectsMissingDecisionFiles' {
        $entry = New-GapEntry
        $entry.decisionRef = 'references/missing.md'
        $fixture = New-GapRegisterFixture -Entries @($entry)

        { & $checkerPath @fixture } | Should -Throw "*Entry 'sample-gap'*references/missing.md*existing file*"
    }

    It 'UnitT60_RejectsAnInvalidDecisionValue' {
        $fixture = New-GapRegisterFixture -DecisionText "Decision: APPROVED`n`n## NOT VERIFIED"

        { & $checkerPath @fixture } | Should -Throw "*Entry 'sample-gap'*must contain one Decision line*"
    }

    It 'UnitT70_RejectsADecisionWithoutANotVerifiedHeading' {
        $fixture = New-GapRegisterFixture -DecisionText "Decision: ACCEPT`n`nText mentioning NOT VERIFIED."

        { & $checkerPath @fixture } | Should -Throw "*Entry 'sample-gap'*must contain a ## NOT VERIFIED heading*"
    }

    It 'UnitT80_RejectsDuplicateIds' {
        $fixture = New-GapRegisterFixture -Entries @((New-GapEntry), (New-GapEntry))

        { & $checkerPath @fixture } | Should -Throw "*Entry 'sample-gap'*duplicate id*"
    }

    It 'UnitT90_RejectsMalformedTrackingIssues' {
        $entry = New-GapEntry
        $entry.trackingIssue = 'syp-718'
        $fixture = New-GapRegisterFixture -Entries @($entry)

        { & $checkerPath @fixture } | Should -Throw "*Entry 'sample-gap'*trackingIssue*must match*"
    }

    It 'UnitT100_RejectsEmptyReviewConditions' {
        $entry = New-GapEntry
        $entry.reviewCondition = ' '
        $fixture = New-GapRegisterFixture -Entries @($entry)

        { & $checkerPath @fixture } | Should -Throw "*Entry 'sample-gap'*reviewCondition must be a non-empty string*"
    }

    It 'UnitT110_DocumentsTheRequiredPolicySectionsAndTerms' {
        $policy = Get-Content -LiteralPath $policyPath -Raw -Encoding utf8
        $sections = @(
            '原則', '缺口分級', '容納條件', '獨立裁決', '缺口登錄',
            '停損規則', '流程檢查', '追溯適用', '首個案例'
        )
        for ($index = 0; $index -lt $sections.Count; $index++) {
            $heading = "## $($index + 1). $($sections[$index])"
            $policy | Should -MatchExactly ('(?m)^' + [regex]::Escape($heading) + '\r?$')
        }
        $policy | Should -MatchExactly '(?m)^### 其他既有容納項目盤點\r?$'
        foreach ($term in @('P1', 'P2', 'P3', 'ACCEPT_WITH_CONDITIONS', 'NOT VERIFIED', '停損', 'known-gap-register.json')) {
            $policy | Should -MatchExactly ([regex]::Escape($term))
        }
    }
}
