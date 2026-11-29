# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0

Describe 'Known gap register contract' {
    BeforeAll {
        Set-StrictMode -Version Latest
        $repositoryRoot = Split-Path -Parent $PSScriptRoot
        $checkerPath = Join-Path $repositoryRoot 'scripts/Test-KnownGapRegister.ps1'
        $policyPath = Join-Path $repositoryRoot 'skills/auto-update-darktide-mod/references/known-gap-acceptance.md'
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')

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

    It 'UnitT31_RejectsSilentWrongPassAtP3' {
        $entry = New-GapEntry
        $entry.direction = 'wrong-pass'
        $entry.class = 'silent'
        $fixture = New-GapRegisterFixture -Entries @($entry)

        { & $checkerPath @fixture } | Should -Throw "*Entry 'sample-gap'*silent wrong-pass cannot have severity P3*"
    }

    It 'UnitT32_RejectsFalseBlockAtP1EvenWhenOpen' {
        $entry = New-GapEntry
        $entry.severity = 'P1'
        $entry.status = 'open'
        $fixture = New-GapRegisterFixture -Entries @($entry)

        { & $checkerPath @fixture } | Should -Throw "*Entry 'sample-gap'*false-block cannot have severity P1*"
    }

    It 'UnitT35_AcceptsOpenWithOnlyBasicFields' {
        $entry = @{
            id = 'open-gap'
            title = 'Needs evidence'
            severity = 'P2'
            class = 'unverified-defense'
            direction = 'wrong-pass'
            status = 'open'
            trackingIssue = 'SYP-718'
            reviewCondition = 'Review once the evidence is available.'
        }
        $fixture = New-GapRegisterFixture -Entries @($entry)

        (& $checkerPath @fixture).entriesChecked | Should -Be 1
    }

    It 'UnitT40_RejectsAnAcceptedEntryMissing_<Field>' -ForEach @(
        @{ Field = 'failClosedBoundary' }
        @{ Field = 'independentDefenses' }
        @{ Field = 'limitDisclosure' }
        @{ Field = 'trackingIssue' }
        @{ Field = 'decisionRef' }
        @{ Field = 'sample' }
        @{ Field = 'expected' }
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

        { & $checkerPath @fixture } | Should -Throw '*4 error(s)*trackingIssue*failClosedBoundary*limitDisclosure*independentDefenses*'
    }

    It 'UnitT50_RejectsMissingDecisionFiles' {
        $entry = New-GapEntry
        $entry.decisionRef = 'references/missing.md'
        $fixture = New-GapRegisterFixture -Entries @($entry)

        { & $checkerPath @fixture } | Should -Throw "*Entry 'sample-gap'*references/missing.md*existing file*"
    }

    It 'UnitT51_RejectsDecisionRefsOutsideTheSkillRoot: <Ref>' -ForEach @(
        @{ Ref = '../../decision.md' }
        @{ Ref = '..\..\decision.md' }
        @{ Ref = '.. /../decision.md' }
    ) {
        $entry = New-GapEntry
        $entry.decisionRef = $Ref
        $fixture = New-GapRegisterFixture -Entries @($entry)
        $validDecision = Join-Path $fixture.RepositoryRoot 'skills/auto-update-darktide-mod/references/decision.md'
        Copy-Item -LiteralPath $validDecision -Destination (Join-Path $fixture.RepositoryRoot 'decision.md')

        { & $checkerPath @fixture } | Should -Throw "*Entry 'sample-gap'*decisionRef*Parent traversal*"
    }

    It 'UnitT52_RejectsAbsoluteDecisionRefs' {
        $target = New-GapRegisterFixture
        $entry = New-GapEntry
        $entry.decisionRef = Join-Path $target.RepositoryRoot 'skills/auto-update-darktide-mod/references/decision.md'
        $fixture = New-GapRegisterFixture -Entries @($entry)

        { & $checkerPath @fixture } | Should -Throw "*Entry 'sample-gap'*decisionRef*must be relative to the Skill root*"
    }

    It 'UnitT53_RejectsDecisionRefsThroughAReparsePoint' {
        $target = New-GapRegisterFixture
        $entry = New-GapEntry
        $entry.decisionRef = 'linked-references/decision.md'
        $fixture = New-GapRegisterFixture -Entries @($entry)
        $link = Join-Path $fixture.RepositoryRoot 'skills/auto-update-darktide-mod/linked-references'
        $targetPath = Join-Path $target.RepositoryRoot 'skills/auto-update-darktide-mod/references'
        New-TestReparsePoint -Path $link -Target $targetPath | Out-Null

        { & $checkerPath @fixture } | Should -Throw "*Entry 'sample-gap'*decisionRef*symlink or reparse point*"
    }

    It 'UnitT54_NormalizesRelativeDecisionRefs' {
        $entry = New-GapEntry
        $entry.decisionRef = './references/./decision.md'
        $fixture = New-GapRegisterFixture -Entries @($entry)

        (& $checkerPath @fixture).result | Should -BeExactly 'passed'
    }

    It 'UnitT60_RejectsAnInvalidDecisionValue' {
        $fixture = New-GapRegisterFixture -DecisionText "Decision: APPROVED`n`n## NOT VERIFIED`n`nNone."

        { & $checkerPath @fixture } | Should -Throw "*Entry 'sample-gap'*must contain one Decision line*"
    }

    It 'UnitT61_RejectsDecisionValuesOutsideTheFirstHeaderBlock: <Case>' -ForEach @(
        @{ Case = 'later prose'; Block = '# Title', '', 'Summary: Review evidence.', '', 'Decision: ACCEPT' }
        @{ Case = 'fenced example'; Block = '# Title', '', '```markdown', 'Decision: ACCEPT', '```' }
        @{ Case = 'after body heading'; Block = '# Title', '', '## Evidence', 'Decision: ACCEPT' }
        @{ Case = 'duplicate header values'; Block = '# Title', '', 'Decision: ACCEPT', 'Decision: REJECT' }
    ) {
        $fixture = New-GapRegisterFixture -DecisionText (($Block + '', '## NOT VERIFIED', '', 'None.') -join "`n")

        { & $checkerPath @fixture } | Should -Throw '*must contain one Decision line in the first header block*'
    }

    It 'UnitT62_RejectsAcceptedEntriesWithARejectDecision' {
        $fixture = New-GapRegisterFixture -DecisionText (@(
            'Decision: REJECT', '', '## Review', '', '```', 'Decision: ACCEPT', '```', '', '## NOT VERIFIED', '', 'None.'
        ) -join "`n")

        { & $checkerPath @fixture } | Should -Throw '*accepted entry cannot reference a REJECT decision*'
    }

    It 'UnitT63_UsesOnlyTheHeaderDecisionAndAcceptsExplicitNone' {
        $fixture = New-GapRegisterFixture -DecisionText (@(
            '<!-- SPDX-License-Identifier: Apache-2.0 -->', '', '# Title', '', 'Date: 2026-11-29', 'Decision: ACCEPT',
            '', '## Examples', '', '```markdown', 'Decision: REJECT', '```', '', '## NOT VERIFIED', '', '無'
        ) -join "`r`n")

        (& $checkerPath @fixture).result | Should -BeExactly 'passed'
    }

    It 'UnitT70_RejectsADecisionWithoutANotVerifiedHeading' {
        $fixture = New-GapRegisterFixture -DecisionText "Decision: ACCEPT`n`nText mentioning NOT VERIFIED."

        { & $checkerPath @fixture } | Should -Throw "*Entry 'sample-gap'*must contain a ## NOT VERIFIED heading*"
    }

    It 'UnitT71_RejectsInvalidNotVerifiedSections: <Case>' -ForEach @(
        @{ Case = 'backtick fence'; Body = '```markdown', '## NOT VERIFIED', '', 'None.', '```' }
        @{ Case = 'tilde fence'; Body = '~~~~markdown', '~~~', '## NOT VERIFIED', 'None.', '~~~~' }
        @{ Case = 'empty section'; Body = '## NOT VERIFIED', '', '## Other evidence', '', 'This is a different section.' }
        @{ Case = 'comment only'; Body = '## NOT VERIFIED', '', '<!-- None. -->' }
    ) {
        $fixture = New-GapRegisterFixture -DecisionText ((@('Decision: ACCEPT', '') + $Body) -join "`n")

        { & $checkerPath @fixture } | Should -Throw '*must contain a ## NOT VERIFIED heading with content in the Markdown body*'
    }

    It 'UnitT80_RejectsDuplicateIds' {
        $fixture = New-GapRegisterFixture -Entries @((New-GapEntry), (New-GapEntry))

        { & $checkerPath @fixture } | Should -Throw "*Entry 'sample-gap'*duplicate id*"
    }

    It 'UnitT81_RejectsDuplicateJsonPropertiesBeforeConversion: <Field>' -ForEach @(
        @{ Field = 'schemaVersion'; Json = '{"schemaVersion":1,"schemaVersion":1,"entries":[]}' }
        @{ Field = 'status'; Json = '{"schemaVersion":1,"entries":[{"id":"gap","title":"Gap","direction":"wrong-pass","class":"silent","severity":"P1","status":"accepted","st\u0061tus":"open","trackingIssue":"SYP-718","reviewCondition":"Review"}]}' }
        @{ Field = 'review'; Json = '{"schemaVersion":1,"entries":[],"evidence":[{"review":true,"review":false}]}' }
    ) {
        $fixture = New-GapRegisterFixture
        Set-Content -LiteralPath $fixture.RegisterPath -Value $Json -Encoding utf8

        { & $checkerPath @fixture } | Should -Throw "*has duplicate property '$Field'*"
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
