# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0

Describe 'Known gap register contract' {
    BeforeAll {
        Set-StrictMode -Version Latest
        $repositoryRoot = Split-Path -Parent $PSScriptRoot
        $checkerPath = Join-Path $repositoryRoot 'scripts/Test-KnownGapRegister.ps1'
        $policyPath = Join-Path $repositoryRoot 'docs/known-gap-acceptance.md'
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')

        $decisionHeader = @(
            '# Sample decision'
            ''
            'Decision: ACCEPT_WITH_CONDITIONS'
            'Decider: Sample reviewer'
            'Decider-Independence: heterogeneous'
            'Gap-IDs: other-gap, sample-gap'
            'Applies-To: 0.7.1'
            'Conditions: Keep unsupported cases BLOCKED.'
            'Conditions-Status: completed'
            'Evidence: Regression test for the unsupported format.'
            'Evidence-Location: Regression test result in the sample review.'
            'Evidence-Verified: yes'
            'Dispositions:'
            '  other-gap: open @ 0.7.1'
            '  sample-gap: tracked-only @ 0.7.1'
        ) -join "`n"
        $notVerified = "## NOT VERIFIED`n`nNone."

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
                decisionRef = 'decision.md'
                reviewCondition = 'Review when the Skill version changes.'
                sample = 'numbers = 1 .. "x"'
                expected = 'The numeric concatenation evaluates to 1x.'
            }
        }

        function New-GapRegisterFixture {
            param(
                [object[]] $Entries = @((New-GapEntry)),
                [string] $DecisionText = "$decisionHeader`n`n$notVerified"
            )

            $fixtureRoot = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $referenceRoot = Join-Path $fixtureRoot 'docs'
            [void](New-Item -ItemType Directory -Path $referenceRoot -Force)
            Set-Content -LiteralPath (Join-Path $referenceRoot 'decision.md') -Value $DecisionText -Encoding utf8

            $registerPath = Join-Path $fixtureRoot 'register.json'
            @{ schemaVersion = 1; entries = $Entries } | ConvertTo-Json -Depth 6 |
                Set-Content -LiteralPath $registerPath -Encoding utf8
            @{
                RepositoryRoot = $fixtureRoot
                RegisterPath = $registerPath
                PassThru = $true
            }
        }

        function New-SilentP2GapEntry {
            $entry = New-GapEntry
            $entry.direction = 'wrong-pass'
            $entry.class = 'silent'
            $entry.severity = 'P2'
            $entry.trigger = 'rare-or-adversarial'
            $entry.defenseStatus = 'verified-blocking'
            $entry.withinPromisedScope = $false
            $entry.defenseEvidenceAppliesTo = $entry.version
            $entry.sample = 'Rare reorderings can change a value at runtime.'
            $entry.failureSamples = @('cross-key-reorder', 'within-key-reorder')
            $entry.defenseEvidence = @(
                @{ sample = 'cross-key-reorder'; execution = 'Run the independent runtime test for cross-key reordering.'; result = 'blocked'; scope = '0.7.1 / supported tables' }
                @{ sample = 'within-key-reorder'; execution = 'Run the independent runtime test for language-field reordering.'; result = 'blocked'; scope = '0.7.1 / supported tables' }
            )
            $entry.prDisclosure = 'PR #70 / Known limitations'
            $entry.receiptDisclosure = 'receipt.json / limitations'
            return $entry
        }

        $acceptedDecision = $decisionHeader.Replace('sample-gap: tracked-only @', 'sample-gap: accepted @')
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

    It 'UnitT31_RejectsWrongPassAtP3: <Class>' -ForEach @(
        @{ Class = 'silent'; ErrorText = 'wrong-pass cannot have severity P3' }
        @{ Class = 'reported'; ErrorText = 'wrong-pass cannot have severity P3' }
        @{ Class = 'false-block'; ErrorText = 'wrong-pass cannot have class false-block*wrong-pass cannot have severity P3' }
        @{ Class = 'unverified-defense'; ErrorText = 'wrong-pass cannot have severity P3' }
    ) {
        $entry = New-GapEntry
        $entry.direction = 'wrong-pass'
        $entry.class = $Class
        $fixture = New-GapRegisterFixture -Entries @($entry)

        { & $checkerPath @fixture } | Should -Throw "*Entry 'sample-gap'*$ErrorText*"
    }

    It 'UnitT32_RejectsInvalidFalseBlockCombinationsEvenWhenOpen: <Class> <Severity>' -ForEach @(
        @{ Class = 'false-block'; Severity = 'P1'; ErrorText = 'false-block must have severity P3' }
        @{ Class = 'false-block'; Severity = 'P2'; ErrorText = 'false-block must have severity P3' }
        @{ Class = 'silent'; Severity = 'P2'; ErrorText = 'false-block must have class false-block*false-block must have severity P3' }
        @{ Class = 'reported'; Severity = 'P3'; ErrorText = 'false-block must have class false-block' }
        @{ Class = 'unverified-defense'; Severity = 'P3'; ErrorText = 'false-block must have class false-block' }
    ) {
        $entry = New-GapEntry
        $entry.class = $Class
        $entry.severity = $Severity
        $entry.status = 'open'
        $fixture = New-GapRegisterFixture -Entries @($entry)

        { & $checkerPath @fixture } | Should -Throw "*Entry 'sample-gap'*$ErrorText*"
    }

    It 'UnitT35_AcceptsOpenWithOnlyBasicFields' {
        $entry = @{
            id = 'open-gap'
            title = 'Needs evidence'
            severity = 'P2'
            class = 'silent'
            direction = 'wrong-pass'
            status = 'open'
            trackingIssue = 'SYP-718'
            reviewCondition = 'Review once the evidence is available.'
        }
        $fixture = New-GapRegisterFixture -Entries @($entry)

        (& $checkerPath @fixture).entriesChecked | Should -Be 1
    }

    It 'UnitT36_RejectsReportedOrdinaryWrongPassAtP2WithoutAVerifiedDefense: <Class>' -ForEach @(
        @{ Class = 'reported' }
        @{ Class = 'unverified-defense' }
    ) {
        $entry = New-SilentP2GapEntry
        $entry.class = $Class
        if ($Class -ceq 'unverified-defense') { $entry.continuesAfterWarning = $true }
        $entry.trigger = 'ordinary'
        $entry.defenseStatus = 'missing-or-unverified'
        $fixture = New-GapRegisterFixture -Entries @($entry) -DecisionText "$acceptedDecision`n`n$notVerified"

        { & $checkerPath @fixture } | Should -Throw '*reported wrong-pass with an ordinary trigger and missing or unverified defense must have severity P1*'
    }

    It 'UnitT37_AppliesTheReportedSeverityRuleToOpenEntries: <Trigger> <DefenseStatus> <Severity>' -ForEach @(
        @{ Trigger = 'ordinary'; DefenseStatus = 'missing-or-unverified'; Severity = 'P1' }
        @{ Trigger = 'ordinary'; DefenseStatus = 'verified-blocking'; Severity = 'P2' }
        @{ Trigger = 'rare-or-adversarial'; DefenseStatus = 'missing-or-unverified'; Severity = 'P2' }
    ) {
        $entry = New-GapEntry
        $entry.direction = 'wrong-pass'
        $entry.class = 'reported'
        $entry.trigger = $Trigger
        $entry.defenseStatus = $DefenseStatus
        $entry.severity = $Severity
        $entry.status = 'open'
        $entry.Remove('decisionRef')
        $fixture = New-GapRegisterFixture -Entries @($entry)

        (& $checkerPath @fixture).result | Should -BeExactly 'passed'
    }

    It 'UnitT38_RequiresAnExplicitOverlapFlagForUnverifiedDefense' {
        $entry = New-GapEntry
        $entry.direction = 'wrong-pass'
        $entry.class = 'unverified-defense'
        $entry.severity = 'P2'
        $entry.status = 'open'
        $entry.Remove('decisionRef')
        $fixture = New-GapRegisterFixture -Entries @($entry)

        { & $checkerPath @fixture } | Should -Throw '*continuesAfterWarning must be a boolean*'
    }

    It 'UnitT39_RejectsAcceptingP2WithoutVerifiedDefenseButAllowsOpen: <Class> <Trigger> continues=<ContinuesAfterWarning>' -ForEach @(
        @{ Class = 'reported'; Trigger = 'rare-or-adversarial'; ContinuesAfterWarning = $null }
        @{ Class = 'reported'; Trigger = 'unverified'; ContinuesAfterWarning = $null }
        @{ Class = 'unverified-defense'; Trigger = 'unverified'; ContinuesAfterWarning = $true }
        @{ Class = 'unverified-defense'; Trigger = 'unverified'; ContinuesAfterWarning = $false }
    ) {
        $entry = New-SilentP2GapEntry
        $entry.class = $Class
        $entry.trigger = $Trigger
        if ($Class -ceq 'unverified-defense') { $entry.continuesAfterWarning = $ContinuesAfterWarning }
        $entry.defenseStatus = 'missing-or-unverified'
        $fixture = New-GapRegisterFixture -Entries @($entry) -DecisionText "$acceptedDecision`n`n$notVerified"

        { & $checkerPath @fixture } | Should -Throw "*an accepted P2 requires defenseStatus 'verified-blocking'*"

        $entry.status = 'open'
        $openDecision = $acceptedDecision.Replace('sample-gap: accepted @', 'sample-gap: open @')
        $fixture = New-GapRegisterFixture -Entries @($entry) -DecisionText "$openDecision`n`n$notVerified"
        (& $checkerPath @fixture).result | Should -BeExactly 'passed'
    }

    It 'UnitT40_RejectsAnAcceptedEntryMissing_<Field>' -ForEach @(
        @{ Field = 'version' }
        @{ Field = 'introducedIn' }
        @{ Field = 'scope' }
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

    It 'UnitT46_AcceptsSilentP2WithBlockingEvidenceAndEitherReceiptField: <ReceiptKey>' -ForEach @(
        @{ ReceiptKey = 'receiptDisclosure'; ReceiptValue = 'receipt.json / limitations' }
        @{ ReceiptKey = 'receiptNotApplicableReason'; ReceiptValue = 'No workset or receipt is produced.' }
    ) {
        $entry = New-SilentP2GapEntry
        $entry.Remove('receiptDisclosure')
        $entry[$ReceiptKey] = $ReceiptValue
        $fixture = New-GapRegisterFixture -Entries @($entry) -DecisionText "$acceptedDecision`n`n$notVerified"

        (& $checkerPath @fixture).result | Should -BeExactly 'passed'
    }

    It 'UnitT46A_RejectsAcceptedSilentP2WithP1Conditions: <Case>' -ForEach @(
        @{ Case = 'ordinary trigger'; Field = 'trigger'; Value = 'ordinary'; ErrorText = 'ordinary trigger is P1 and cannot be accepted' }
        @{ Case = 'within promised scope'; Field = 'withinPromisedScope'; Value = $true; ErrorText = 'within the promised scope is P1 and cannot be accepted' }
        @{ Case = 'another version'; Field = 'defenseEvidenceAppliesTo'; Value = '0.7.10'; ErrorText = 'defenseEvidenceAppliesTo must exactly match' }
        @{ Case = 'another input'; Field = 'defenseEvidenceAppliesTo'; Value = 'Unrelated locale sample'; ErrorText = 'defenseEvidenceAppliesTo must exactly match' }
    ) {
        $entry = New-SilentP2GapEntry
        $entry[$Field] = $Value
        $fixture = New-GapRegisterFixture -Entries @($entry) -DecisionText "$acceptedDecision`n`n$notVerified"

        { & $checkerPath @fixture } | Should -Throw "*$ErrorText*"
    }

    It 'UnitT46B_RequiresStructuredSilentP2Fields: <Field>' -ForEach @(
        @{ Field = 'trigger'; ErrorText = 'trigger must be a non-empty string' }
        @{ Field = 'withinPromisedScope'; ErrorText = 'withinPromisedScope must be a boolean' }
        @{ Field = 'defenseEvidenceAppliesTo'; ErrorText = 'defenseEvidenceAppliesTo must be a non-empty string' }
    ) {
        $entry = New-SilentP2GapEntry
        $entry.Remove($Field)
        $fixture = New-GapRegisterFixture -Entries @($entry) -DecisionText "$acceptedDecision`n`n$notVerified"

        { & $checkerPath @fixture } | Should -Throw "*$ErrorText*"
    }

    It 'UnitT46C_AcceptsAnExactSampleScopeForTheDefense' {
        $entry = New-SilentP2GapEntry
        $entry.defenseEvidenceAppliesTo = $entry.sample
        $fixture = New-GapRegisterFixture -Entries @($entry) -DecisionText "$acceptedDecision`n`n$notVerified"

        (& $checkerPath @fixture).result | Should -BeExactly 'passed'
    }

    It 'UnitT47_RejectsSilentP2WhenTheDefenseDoesNotBlockEverySample: <Outcome>' -ForEach @(
        @{ Outcome = 'passed' }
        @{ Outcome = 'warning' }
        @{ Outcome = 'skipped' }
        @{ Outcome = 'not-verified' }
    ) {
        $entry = New-SilentP2GapEntry
        $entry.defenseEvidence[1].result = $Outcome
        $fixture = New-GapRegisterFixture -Entries @($entry) -DecisionText "$acceptedDecision`n`n$notVerified"

        { & $checkerPath @fixture } | Should -Throw "*result must be 'blocked' for sample 'within-key-reorder'*"
    }

    It 'UnitT48_RejectsSilentP2WithoutRequiredDisclosures: <Field>' -ForEach @(
        @{ Field = 'prDisclosure'; ErrorText = 'prDisclosure must be a non-empty string' }
        @{ Field = 'receiptDisclosure'; ErrorText = 'provide exactly one non-empty receiptDisclosure or receiptNotApplicableReason' }
    ) {
        $entry = New-SilentP2GapEntry
        $entry.Remove($Field)
        $fixture = New-GapRegisterFixture -Entries @($entry) -DecisionText "$acceptedDecision`n`n$notVerified"

        { & $checkerPath @fixture } | Should -Throw "*$ErrorText*"
    }

    It 'UnitT49_RejectsMissingOrUnrelatedSilentP2SampleEvidence: <Sample>' -ForEach @(
        @{ Sample = 'cross-key-reorder' }
        @{ Sample = 'unrelated-reorder' }
    ) {
        $entry = New-SilentP2GapEntry
        $entry.defenseEvidence[1].sample = $Sample
        $fixture = New-GapRegisterFixture -Entries @($entry) -DecisionText "$acceptedDecision`n`n$notVerified"

        { & $checkerPath @fixture } | Should -Throw "*must document blocking for failure sample 'within-key-reorder'*"
    }

    It 'UnitT49A_RequiresExecutionAndScopeForEachSilentP2Sample: <Field>' -ForEach @(
        @{ Field = 'execution' }
        @{ Field = 'scope' }
    ) {
        $entry = New-SilentP2GapEntry
        $entry.defenseEvidence[1].Remove($Field)
        $fixture = New-GapRegisterFixture -Entries @($entry) -DecisionText "$acceptedDecision`n`n$notVerified"

        { & $checkerPath @fixture } | Should -Throw "*defenseEvidence*.$Field must be a non-empty string*"
    }

    It 'UnitT50_RejectsMissingDecisionFiles' {
        $entry = New-GapEntry
        $entry.decisionRef = 'missing.md'
        $fixture = New-GapRegisterFixture -Entries @($entry)

        { & $checkerPath @fixture } | Should -Throw "*Entry 'sample-gap'*missing.md*existing file*"
    }

    It 'UnitT51_RejectsDecisionRefsOutsideTheSkillRoot: <Ref>' -ForEach @(
        @{ Ref = '../../decision.md' }
        @{ Ref = '..\..\decision.md' }
        @{ Ref = '.. /../decision.md' }
    ) {
        $entry = New-GapEntry
        $entry.decisionRef = $Ref
        $fixture = New-GapRegisterFixture -Entries @($entry)
        $validDecision = Join-Path $fixture.RepositoryRoot 'docs/decision.md'
        Copy-Item -LiteralPath $validDecision -Destination (Join-Path $fixture.RepositoryRoot 'decision.md')

        { & $checkerPath @fixture } | Should -Throw "*Entry 'sample-gap'*decisionRef*Parent traversal*"
    }

    It 'UnitT52_RejectsAbsoluteDecisionRefs' {
        $target = New-GapRegisterFixture
        $entry = New-GapEntry
        $entry.decisionRef = Join-Path $target.RepositoryRoot 'docs/decision.md'
        $fixture = New-GapRegisterFixture -Entries @($entry)

        { & $checkerPath @fixture } | Should -Throw "*Entry 'sample-gap'*decisionRef*must be relative to the docs directory*"
    }

    It 'UnitT53_RejectsDecisionRefsThroughAReparsePoint' {
        $target = New-GapRegisterFixture
        $entry = New-GapEntry
        $entry.decisionRef = 'linked-docs/decision.md'
        $fixture = New-GapRegisterFixture -Entries @($entry)
        $link = Join-Path $fixture.RepositoryRoot 'docs/linked-docs'
        $targetPath = Join-Path $target.RepositoryRoot 'docs'
        New-TestReparsePoint -Path $link -Target $targetPath | Out-Null

        { & $checkerPath @fixture } | Should -Throw "*Entry 'sample-gap'*decisionRef*symlink or reparse point*"
    }

    It 'UnitT54_NormalizesRelativeDecisionRefs' {
        $entry = New-GapEntry
        $entry.decisionRef = './decision.md'
        $fixture = New-GapRegisterFixture -Entries @($entry)

        (& $checkerPath @fixture).result | Should -BeExactly 'passed'
    }

    It 'UnitT60_RejectsAnInvalidDecisionValue' {
        $header = $decisionHeader.Replace('ACCEPT_WITH_CONDITIONS', 'APPROVED')
        $fixture = New-GapRegisterFixture -DecisionText "$header`n`n$notVerified"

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
        $header = $decisionHeader.Replace('ACCEPT_WITH_CONDITIONS', 'REJECT')
        $fixture = New-GapRegisterFixture -DecisionText (@(
            $header, '', '## Review', '', '```', 'Decision: ACCEPT', '```', '', $notVerified
        ) -join "`n")

        { & $checkerPath @fixture } | Should -Throw '*accepted entry cannot reference a REJECT decision*'
    }

    It 'UnitT63_UsesOnlyTheHeaderDecisionAndAcceptsExplicitNone' {
        $header = $decisionHeader.Replace('Decision: ACCEPT_WITH_CONDITIONS', "Date: 2026-11-29`nDecision: ACCEPT")
        $fixture = New-GapRegisterFixture -DecisionText (@(
            '<!-- SPDX-License-Identifier: Apache-2.0 -->', '', $header,
            '', '## Examples', '', '```markdown', 'Decision: REJECT', '```', '', '## NOT VERIFIED', '', '無'
        ) -join "`n" -replace '\n', "`r`n")

        (& $checkerPath @fixture).result | Should -BeExactly 'passed'
    }

    It 'UnitT64_RejectsMissingOrBlankDecisionFields: <Field>' -ForEach @(
        @{ Field = 'Conditions'; Replacement = '' }
        @{ Field = 'Conditions-Status'; Replacement = '' }
        @{ Field = 'Decider'; Replacement = '' }
        @{ Field = 'Decider-Independence'; Replacement = '' }
        @{ Field = 'Evidence'; Replacement = 'Evidence:   ' }
        @{ Field = 'Evidence-Location'; Replacement = 'Evidence-Location:   ' }
        @{ Field = 'Evidence-Verified'; Replacement = '' }
        @{ Field = 'Gap-IDs'; Replacement = 'Gap-IDs:   ' }
        @{ Field = 'Applies-To'; Replacement = '' }
    ) {
        $replacementLine = if ($Replacement) { "$Replacement`n" } else { '' }
        $header = $decisionHeader -creplace "(?m)^${Field}: [^`n]*`n?", $replacementLine
        $fixture = New-GapRegisterFixture -DecisionText "$header`n`n$notVerified"

        { & $checkerPath @fixture } | Should -Throw "*must contain one non-empty $Field line in the first header block*"
    }

    It 'UnitT65_RejectsADecisionForOtherGapIds' {
        $header = $decisionHeader.Replace('other-gap, sample-gap', 'other-gap, sample-gap-suffix')
        $fixture = New-GapRegisterFixture -DecisionText "$header`n`n$notVerified"

        { & $checkerPath @fixture } | Should -Throw "*Gap-IDs must include 'sample-gap'*"
    }

    It 'UnitT66_RejectsADecisionForADifferentVersion' {
        $header = $decisionHeader.Replace('Applies-To: 0.7.1', 'Applies-To: 0.7.10')
        $fixture = New-GapRegisterFixture -DecisionText "$header`n`n$notVerified"

        { & $checkerPath @fixture } | Should -Throw "*Applies-To must match version '0.7.1'*"
    }

    It 'UnitT67_RejectsADecisionWithoutATitle' {
        $header = $decisionHeader -creplace '^# Sample decision\n\n', ''
        $fixture = New-GapRegisterFixture -DecisionText "$header`n`n$notVerified"

        { & $checkerPath @fixture } | Should -Throw '*must start with a level-one Markdown heading*'
    }

    It 'UnitT68_RejectsAcceptingAGapExcludedFromTheActualHistoricalDecision' {
        $register = Get-Content -LiteralPath (Join-Path $repositoryRoot 'docs/known-gap-register.json') -Raw | ConvertFrom-Json -AsHashtable
        $entry = $register.entries | Where-Object { $_.id -ceq 'luajit-pin-no-digest' }
        $entry.status = 'accepted'
        $entry.decisionRef = 'gap-decision-syp-700-pr70.md'
        $fixture = New-GapRegisterFixture -Entries @($entry)
        $fixture.RepositoryRoot = $repositoryRoot

        { & $checkerPath @fixture } | Should -Throw "*gap-decision-syp-700-pr70.md*Gap-IDs must include 'luajit-pin-no-digest'*"
    }

    It 'UnitT69_RejectsMismatchedDispositions: <Case>' -ForEach @(
        @{ Case = 'missing block'; HeaderRow = 'Dispositions:'; Replacement = 'Other:'; ErrorText = 'must contain one Dispositions:' }
        @{ Case = 'missing id'; HeaderRow = '  sample-gap: tracked-only @ 0.7.1'; Replacement = ''; ErrorText = "must contain a disposition for Gap-IDs entry 'sample-gap'" }
        @{ Case = 'duplicate id'; HeaderRow = '  sample-gap: tracked-only @ 0.7.1'; Replacement = "  sample-gap: tracked-only @ 0.7.1`n  sample-gap: open @ 0.7.1"; ErrorText = "must contain exactly one disposition for 'sample-gap'" }
        @{ Case = 'wrong version'; HeaderRow = 'sample-gap: tracked-only @ 0.7.1'; Replacement = 'sample-gap: tracked-only @ 0.7.10'; ErrorText = "disposition for 'sample-gap' must match Applies-To '0.7.1'" }
        @{ Case = 'open disposition'; HeaderRow = 'sample-gap: tracked-only @'; Replacement = 'sample-gap: open @'; ErrorText = "disposition for 'sample-gap' must be accepted" }
    ) {
        $header = $decisionHeader.Replace($HeaderRow, $Replacement)
        $fixture = New-GapRegisterFixture -DecisionText "$header`n`n$notVerified"

        { & $checkerPath @fixture } | Should -Throw "*$ErrorText*"
    }

    It 'UnitT69A_RejectsAcceptedDispositionsForOtherOpenEntries' {
        $openEntry = New-GapEntry
        $openEntry.id = 'other-gap'
        $openEntry.status = 'open'
        $openEntry.Remove('decisionRef')
        $header = $decisionHeader.Replace('other-gap: open @', 'other-gap: accepted @')
        $fixture = New-GapRegisterFixture -Entries @((New-GapEntry), $openEntry) -DecisionText "$header`n`n$notVerified"

        { & $checkerPath @fixture } | Should -Throw "*disposition for 'other-gap' must be open when the entry is open*"
    }

    It 'UnitT69B_RejectsTrackedOnlyAsAuthorityForAcceptedP2' {
        $fixture = New-GapRegisterFixture -Entries @((New-SilentP2GapEntry))

        { & $checkerPath @fixture } | Should -Throw "*disposition for 'sample-gap' must be accepted*"
    }

    It 'UnitT69C_RequiresQualifiedDecisionMetadataForAcceptedP2: <Case>' -ForEach @(
        @{ Case = 'NOT VERIFIED source'; From = 'Decider-Independence: heterogeneous'; To = 'Decider-Independence: unverified'; ErrorText = 'Decider-Independence must be heterogeneous or user' }
        @{ Case = 'same-source decider'; From = 'Decider-Independence: heterogeneous'; To = 'Decider-Independence: same-source'; ErrorText = 'Decider-Independence must be heterogeneous or user' }
        @{ Case = 'pending conditions'; From = 'Conditions-Status: completed'; To = 'Conditions-Status: pending'; ErrorText = 'Conditions-Status must be completed' }
        @{ Case = 'unverified evidence'; From = 'Evidence-Verified: yes'; To = 'Evidence-Verified: no'; ErrorText = 'Evidence-Verified must be yes' }
    ) {
        $header = $acceptedDecision.Replace($From, $To)
        $fixture = New-GapRegisterFixture -Entries @((New-SilentP2GapEntry)) -DecisionText "$header`n`n$notVerified"

        { & $checkerPath @fixture } | Should -Throw "*$ErrorText for an accepted disposition*"
    }

    It 'UnitT69D_AllowsUnconfirmedDecisionMetadataForTrackedOnlyP3' {
        $header = $decisionHeader.Replace('Decider-Independence: heterogeneous', 'Decider-Independence: unverified').
            Replace('Conditions-Status: completed', 'Conditions-Status: pending').Replace('Evidence-Verified: yes', 'Evidence-Verified: no')
        $fixture = New-GapRegisterFixture -DecisionText "$header`n`n$notVerified"

        (& $checkerPath @fixture).result | Should -BeExactly 'passed'
    }

    It 'UnitT70_RejectsADecisionWithoutANotVerifiedHeading' {
        $fixture = New-GapRegisterFixture -DecisionText "$decisionHeader`n`nText mentioning NOT VERIFIED."

        { & $checkerPath @fixture } | Should -Throw "*Entry 'sample-gap'*must contain a ## NOT VERIFIED heading*"
    }

    It 'UnitT71_RejectsInvalidNotVerifiedSections: <Case>' -ForEach @(
        @{ Case = 'backtick fence'; Body = '```markdown', '## NOT VERIFIED', '', 'None.', '```' }
        @{ Case = 'tilde fence'; Body = '~~~~markdown', '~~~', '## NOT VERIFIED', 'None.', '~~~~' }
        @{ Case = 'empty section'; Body = '## NOT VERIFIED', '', '## Other evidence', '', 'This is a different section.' }
        @{ Case = 'comment only'; Body = '## NOT VERIFIED', '', '<!-- None. -->' }
        @{ Case = 'empty list item'; Body = '## NOT VERIFIED', '', '-' }
        @{ Case = 'list item with only a comment'; Body = '## NOT VERIFIED', '', '- <!-- x -->' }
        @{ Case = 'list item with only a multiline comment'; Body = '## NOT VERIFIED', '', '1. <!--', '   x', '   -->' }
    ) {
        $fixture = New-GapRegisterFixture -DecisionText ((@($decisionHeader, '') + $Body) -join "`n")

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

    It 'UnitT101_RequiresBothFieldsForFixedP1: <Field>' -ForEach @(
        @{ Field = 'fixedIn' }
        @{ Field = 'verification' }
    ) {
        $entry = New-GapEntry
        $entry.direction = 'wrong-pass'
        $entry.class = 'silent'
        $entry.severity = 'P1'
        $entry.status = 'fixed'
        $entry.fixedIn = 'b955d06'
        $entry.verification = 'CI run / regression result'
        $entry.Remove('decisionRef')
        $entry.Remove($Field)
        $fixture = New-GapRegisterFixture -Entries @($entry)

        { & $checkerPath @fixture } | Should -Throw "*$Field must be a non-empty string*"
    }

    It 'UnitT102_AcceptsFixedP1WithAVerificationReference' {
        $entry = New-GapEntry
        $entry.direction = 'wrong-pass'
        $entry.class = 'silent'
        $entry.severity = 'P1'
        $entry.status = 'fixed'
        $entry.fixedIn = 'b955d06'
        $entry.verification = 'CI run / regression result'
        $entry.Remove('decisionRef')
        $fixture = New-GapRegisterFixture -Entries @($entry)

        (& $checkerPath @fixture).result | Should -BeExactly 'passed'
    }

    # Scenario: An open entry records in-progress work in currentState (SYP-738, ruling Q19).
    # Purpose: currentState is a known field, allowed only on open entries and only as a non-empty string.
    It 'UnitT103_AllowsCurrentStateOnAnOpenEntry' {
        $entry = @{
            id = 'open-gap'; title = 'Needs evidence'; severity = 'P2'; class = 'silent'; direction = 'wrong-pass'
            status = 'open'; trackingIssue = 'SYP-738'; reviewCondition = 'Review once the evidence is available.'
            currentState = 'In progress: the fix is merged on one side; the entry turns fixed after the pin bump merges.'
        }
        $fixture = New-GapRegisterFixture -Entries @($entry)

        (& $checkerPath @fixture).result | Should -BeExactly 'passed'
    }

    It 'UnitT104_RejectsCurrentStateOnANonOpenEntry: <Status>' -ForEach @(
        @{ Status = 'fixed' }
        @{ Status = 'accepted' }
    ) {
        $entry = New-GapEntry
        if ($Status -ceq 'fixed') {
            $entry.direction = 'wrong-pass'; $entry.class = 'silent'; $entry.severity = 'P1'; $entry.status = 'fixed'
            $entry.fixedIn = 'b955d06'; $entry.verification = 'CI run / regression result'; $entry.Remove('decisionRef')
        }
        $entry.currentState = 'Still in progress.'
        $fixture = New-GapRegisterFixture -Entries @($entry)

        { & $checkerPath @fixture } | Should -Throw '*currentState is allowed only on open entries*'
    }

    It 'UnitT105_RejectsAnEmptyCurrentState: <Value>' -ForEach @(
        @{ Value = '' }
        @{ Value = '   ' }
    ) {
        $entry = @{
            id = 'open-gap'; title = 'Needs evidence'; severity = 'P2'; class = 'silent'; direction = 'wrong-pass'
            status = 'open'; trackingIssue = 'SYP-738'; reviewCondition = 'Review once the evidence is available.'
            currentState = $Value
        }
        $fixture = New-GapRegisterFixture -Entries @($entry)

        { & $checkerPath @fixture } | Should -Throw '*currentState must be a non-empty string*'
    }

    # Scenario: An entry carries a field the register does not define, e.g. a misspelt currentState.
    # Purpose: The checker rejects unknown fields instead of silently ignoring them.
    It 'UnitT106_RejectsUnknownEntryFields' {
        $entry = @{
            id = 'open-gap'; title = 'Needs evidence'; severity = 'P2'; class = 'silent'; direction = 'wrong-pass'
            status = 'open'; trackingIssue = 'SYP-738'; reviewCondition = 'Review once the evidence is available.'
            curentState = 'Misspelt.'
        }
        $fixture = New-GapRegisterFixture -Entries @($entry)

        { & $checkerPath @fixture } | Should -Throw "*unknown field 'curentState'*"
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
        foreach ($term in @(
            'P1', 'P2', 'P3', 'ACCEPT_WITH_CONDITIONS', 'NOT VERIFIED', '停損', 'known-gap-register.json',
            '承諾範圍內', '欠缺有效獨立防線', '對同一失敗樣本實際執行並阻擋', '不適用理由',
            '供應商及模型家族', '使用者作具名決定', 'version', 'introducedIn', 'scope',
            'Decider', 'Gap-IDs', 'Applies-To', 'Conditions', 'Evidence', 'Dispositions', 'family', '複審輪次', '接續 PR',
            'failureSamples', 'defenseEvidence', 'prDisclosure', 'receiptDisclosure', 'receiptNotApplicableReason',
            'fixedIn', 'verification', 'continuesAfterWarning', 'trigger', 'defenseStatus',
            'withinPromisedScope', 'defenseEvidenceAppliesTo', 'Decider-Independence', 'Conditions-Status',
            'Evidence-Location', 'Evidence-Verified', 'tracked-only', 'currentState'
        )) {
            $policy | Should -MatchExactly ([regex]::Escape($term))
        }
    }
}
