# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
param(
    [hashtable] $ExecutionTestRuntime,
    [Collections.IDictionary] $ExecutionFixtureRecords
)

Describe 'Schema 15 localization workset' {
    # Allocate concrete case IDs during Pester discovery.
    $testCaseNumber = 999

    BeforeAll {
        # Consumer gate has no LuaJIT: explicitly inject a successful compiler double.
        $PSDefaultParameterValues = @{ "*:SyntaxCompilerForTest" = { { "valid" } } }
        $repoRoot = Split-Path -Parent $PSScriptRoot
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $layout = Get-TestRepositoryLayout -RepositoryRoot $repoRoot
        $scriptRoot = Join-Path $repoRoot $layout.SkillPath.Replace('/', [IO.Path]::DirectorySeparatorChar)
        $scriptRoot = Join-Path $scriptRoot 'scripts'
        $script:skillSourcePinPath = New-TestSkillSourcePin -SkillRoot (Split-Path -Parent $scriptRoot) -OutputPath (Join-Path $TestDrive 'skill-source-pin.json')
        Import-Module (Join-Path $scriptRoot 'LocalizationWorksetContract.psm1') -Force
        $translationRepositoryTemplate = Join-Path $TestDrive 'translation-template'
        New-TestTranslationRepositoryTemplate -RepositoryRoot $translationRepositoryTemplate
        function Get-TestPositionalGeneratorLua {
            @'
local output = {}
local locale_order = {"zh-cn", "en", "zh-tw"}
local function generate_translation(t,prefix,suffix,lids)
    if type(t) ~= "table" then return end
    local prefix = prefix or ""
    local suffix = suffix or ""
    local full_id = ""
    for id,text in pairs(t) do
        full_id = prefix..id..suffix
        output[full_id] = output[full_id] or {}
        if type(text) == "table" and type(lids) == "table" and #lids == #text then
            for i = 1,#lids do
                output[full_id][lids[i]] = text[i]
            end
        elseif type(text) == "string" and type(lids) == "string" then
            output[full_id][lids] = text
        end
    end
end
local unused = { fake = {"未使用", "Unused", "未使用"} }
local items = { ["direct-key"] = {"简体", "English", "繁體"}, short = {"短", "Short"} }
generate_translation(items, "pre_", nil, locale_order)
return output
'@
        }
        function Get-TestImmutableWorksetContractSha256 {
            param($Workset)
            Get-ImmutableWorksetContractSha256 -Workset $Workset
        }
        function Get-TestReviewWorksetContractSha256 {
            param($Workset)
            $reviewContract = @($Workset.units | ForEach-Object {
                [ordered]@{
                    unitId = $_.unitId
                    reviewStatus = $_.reviewStatus
                    suggestedZhTwExpression = $_.suggestedZhTwExpression
                }
            })
            $bytes = [Text.UTF8Encoding]::new($false, $true).GetBytes(($reviewContract | ConvertTo-Json -Depth 10 -Compress))
            [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        }
        function New-TestWorksetFixture {
            param([string] $OldLua, [string] $NewLua)

            $repository = Join-Path $TestDrive ('workset-' + [guid]::NewGuid().ToString('N'))
            Copy-Item -LiteralPath $translationRepositoryTemplate -Destination $repository -Recurse -Force
            $oldMod = Join-Path $repository 'mods/Example'
            $run = Join-Path $repository 'runs/review'
            $staging = Join-Path $run 'staging/localization-workset-input/Example'
            New-Item -ItemType Directory -Path $oldMod, $staging -Force | Out-Null
            $null = New-Item -ItemType Directory -Path (Join-Path $run 'review-artifacts')
            $newPath = Join-Path $staging 'Example_localization.lua'
            [IO.File]::WriteAllText((Join-Path $oldMod 'Example_localization.lua'), $OldLua)
            [IO.File]::WriteAllText($newPath, $NewLua)
            & git -C $repository add -- mods/Example
            & git -C $repository commit --quiet -m fixture
            $LASTEXITCODE | Should -Be 0

            @{
                RepositoryRoot = $repository; BaseOid = (& git -C $repository rev-parse HEAD).Trim()
                ModRelativePath = 'mods/Example'; StagingModPath = $staging
                OutputPath = Join-Path $run 'review-artifacts/localization-workset.json'
            }
        }
    }

    # Scenario: Unchanged and removed zh-tw values concatenate the same proven local used by English.
    # Purpose: Preserve canonical classification, restoration, survival and receipt checks on every rescan.
    It 'InterT02_RoundTripsConstantConcatenationsAndRestoresOldTranslation' {
        if ($env:SYP795_TEST_LUAJIT) {
            $PSDefaultParameterValues = @{
                '*:LuaJitPath' = $env:SYP795_TEST_LUAJIT
                '*:LuaJitReceiptPath' = $env:SYP795_TEST_RECEIPT
            }
        }
        $old = 'local version="1.0.1"; return {stable={en="Version "..version,["zh-tw"]="版本 "..version},restore={en="Version "..version,["zh-tw"]="舊版 "..version}}'
        $new = 'local version="1.0.1"; return {stable={en="Version "..version,["zh-tw"]="版本 "..version},restore={en="Version "..version}}'
        $fixture = New-TestWorksetFixture -OldLua $old -NewLua $new
        $raw = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
        $path = Join-Path $fixture.StagingModPath 'Example_localization.lua'
        [IO.File]::Copy($path, $raw)

        (& (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId constants -PassThru).status | Should -BeExactly 'ready'
        $workset = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        @($workset.units | Where-Object key -CEQ 'stable')[0].action | Should -BeExactly 'NONE'
        @($workset.units | Where-Object key -CEQ 'restore')[0].action | Should -BeExactly 'RESTORE_OLD_ZH_TW'
        @($workset.new.zhTwSurvival).Count | Should -Be 2
        @($workset.new.zhTwSurvival | Where-Object reason -CEQ 'preserve_old_zh_tw').Count | Should -Be 2
        (& (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath -PassThru).result | Should -BeExactly 'passed'
        (& (Join-Path $scriptRoot 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $fixture.OutputPath -NewPath $raw -MergedPath $path `
            -RepositoryRoot $fixture.RepositoryRoot -ExpectedBaseOid $fixture.BaseOid -ExpectedModRelativePath $fixture.ModRelativePath -PassThru).result |
            Should -BeExactly 'passed'
        [IO.File]::ReadAllText($path) | Should -Match '舊版 "\.\.version'
    }

    # Scenario: OLD and NEW differ only in an overwritten English field and contain repeated non-target locales.
    # Purpose: Compare the selected source with LuaJIT's effective last value and verify the receipt classification.
    It 'InterT04_UsesEffectiveDuplicateEnglishAcrossWorksetAndReceipt' {
        if ($env:SYP795_TEST_LUAJIT) {
            $PSDefaultParameterValues = @{
                '*:LuaJitPath' = $env:SYP795_TEST_LUAJIT
                '*:LuaJitReceiptPath' = $env:SYP795_TEST_RECEIPT
            }
        }
        $old = 'return {k={en="old first",["zh-cn"]="first",en="last",["zh-cn"]="last",["zh-tw"]="TW"}}'
        $new = $old.Replace('old first', 'new first')
        if ($env:SYP795_TEST_LUAJIT) {
            $actual = $new | & $env:SYP795_TEST_LUAJIT -E -e 'local t=assert(loadstring(io.read("*a")))(); io.write(t.k.en)'
            $LASTEXITCODE | Should -Be 0
            $actual | Should -BeExactly 'last'
        }
        $fixture = New-TestWorksetFixture -OldLua $old -NewLua $new
        $raw = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
        $path = Join-Path $fixture.StagingModPath 'Example_localization.lua'
        [IO.File]::Copy($path, $raw)
        (& (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId duplicate-en -PassThru).status | Should -BeExactly 'ready'
        $workset = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $workset.units[0].new.sourceExpression.raw | Should -BeExactly '"last"'
        $workset.units[0].action | Should -BeExactly 'NONE'
        (& (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath -PassThru).result | Should -BeExactly 'passed'
        (& (Join-Path $scriptRoot 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $fixture.OutputPath -NewPath $raw -MergedPath $path `
            -RepositoryRoot $fixture.RepositoryRoot -ExpectedBaseOid $fixture.BaseOid -ExpectedModRelativePath $fixture.ModRelativePath -PassThru).result |
            Should -BeExactly 'passed'
    }

    # Scenario: The same English and zh-tw expressions depend on different OLD and NEW literal constant values.
    # Purpose: Retain prelude-change execution review and prevent an unsupported unchanged/NONE classification.
    It 'InterT06_ReviewsChangedConstantPreludeBeforeClassifying' {
        if ($env:SYP795_TEST_LUAJIT) {
            $PSDefaultParameterValues = @{
                '*:LuaJitPath' = $env:SYP795_TEST_LUAJIT
                '*:LuaJitReceiptPath' = $env:SYP795_TEST_RECEIPT
            }
        }
        $old = 'local version="1.0.1"; return {k={en="V"..version,["zh-tw"]="T"..version}}'
        $fixture = New-TestWorksetFixture -OldLua $old -NewLua $old.Replace('1.0.1', '1.0.2')
        $null = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId changed-constant -PassThru
        $workset = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $coverage = $workset.new.coverage
        $reasons = @($coverage.blockedReasons)
        if ($coverage.ContainsKey('executionProof')) { $reasons += @($coverage.executionProof.resolvedReasons) }
        $reasons | Should -Contain 'opaque_expression_prelude_changed: k'
        ($workset.status -ceq 'blocked' -or $workset.units[0].action -cne 'NONE') | Should -BeTrue
    }

    # Scenario: A unit repeats Russian and non-language keys while NEW needs its OLD translation restored.
    # Purpose: Preserve Lua's last values and the English/zh-tw unit through Apply and receipt replay.
    It 'InterT10_RoundTripsArbitraryDuplicateFieldsAndRestoresTranslation' {
        if ($env:SYP795_TEST_LUAJIT) {
            $PSDefaultParameterValues = @{
                '*:LuaJitPath' = $env:SYP795_TEST_LUAJIT
                '*:LuaJitReceiptPath' = $env:SYP795_TEST_RECEIPT
            }
        }
        $old = 'return {k={en="English",ru="first",ru="last",id=1,id=2,["zh-tw"]="TW"}}'
        $new = 'return {k={en="English",ru="first",ru="last",id=1,id=2}}'
        $fixture = New-TestWorksetFixture -OldLua $old -NewLua $new
        $raw = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
        $path = Join-Path $fixture.StagingModPath 'Example_localization.lua'
        [IO.File]::Copy($path, $raw)
        (& (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId duplicate-fields -PassThru).status | Should -BeExactly 'ready'
        $workset = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $workset.units[0].new.sourceExpression.raw | Should -BeExactly '"English"'
        $workset.units[0].action | Should -BeExactly 'RESTORE_OLD_ZH_TW'
        (& (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath -PassThru).result | Should -BeExactly 'passed'
        (& (Join-Path $scriptRoot 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $fixture.OutputPath -NewPath $raw -MergedPath $path `
            -RepositoryRoot $fixture.RepositoryRoot -ExpectedBaseOid $fixture.BaseOid -ExpectedModRelativePath $fixture.ModRelativePath -PassThru).result |
            Should -BeExactly 'passed'
        $output = [IO.File]::ReadAllText($path)
        $output | Should -Match 'ru="first",ru="last",id=1,id=2'
        if ($env:SYP795_TEST_LUAJIT) {
            $actual = $output | & $env:SYP795_TEST_LUAJIT -E -e 'local t=assert(loadstring(io.read("*a")))().k; io.write(t.en,"|",t.ru,"|",t.id,"|",t["zh-tw"])'
            $LASTEXITCODE | Should -Be 0
            $actual | Should -BeExactly 'English|last|2|TW'
        }
    }

    # Scenario: Legacy flattened blocker strings contain nested lists and expression details.
    # Purpose: Protect the fallback string parser used when structured blocker evidence is unavailable.
    It 'UnitT00_SplitsKnownStructuredBlockingReasons' {
        Import-Module (Join-Path $scriptRoot 'LocalizationWorksetContract.psm1') -Force

        $nested = @(ConvertTo-LocalizationBlockers -Reason 'unproven_source_fields: en (unproven_language_expression), color_name (unsupported_generated_localization_key)' -Scope document -Side new)
        $units = @(ConvertTo-LocalizationBlockers -Reason 'unproven_localization_units: title (missing_en_source_expression); subtitle (unproven_language_expression)' -Scope document -Side old)
        $ambiguous = @(ConvertTo-LocalizationBlockers -Reason 'ambiguous_key_path: "proximity_"..key' -Scope document -Side old)

        $nested.Count | Should -Be 2
        $nested[0].code | Should -BeExactly 'unproven_source_fields'
        $nested[0].key | Should -BeExactly 'en'
        $nested[0].detailCode | Should -BeExactly 'unproven_language_expression'
        $nested[1].key | Should -BeExactly 'color_name'
        $nested[1].detailCode | Should -BeExactly 'unsupported_generated_localization_key'
        $units.Count | Should -Be 2
        $units[0].key | Should -BeExactly 'title'
        $units[0].detailCode | Should -BeExactly 'missing_en_source_expression'
        $units[1].key | Should -BeExactly 'subtitle'
        $units[1].detailCode | Should -BeExactly 'unproven_language_expression'
        $ambiguous.Count | Should -Be 1
        $ambiguous[0].key | Should -BeNullOrEmpty
        $ambiguous[0].expression | Should -BeExactly '"proximity_"..key'
    }

    # Scenario: A future scanner emits a blocking code that the v1 descriptor table does not know.
    # Purpose: Fail closed with an unknown technical stage and never invent a human decision.
    It 'UnitT02_UsesTheUnknownDescriptorForFutureCodes' {
        Import-Module (Join-Path $scriptRoot 'LocalizationWorksetContract.psm1') -Force

        $descriptor = Get-LocalizationBlockerDescriptor -Code 'future_blocker'

        $descriptor.stage | Should -BeExactly 'unknown'
        $descriptor.missingEvidence | Should -Not -BeNullOrEmpty
        $descriptor.humanDecision | Should -BeNullOrEmpty
    }

    # Scenario: A structured unproven source field has a legal Lua key containing the legacy list separator.
    # Purpose: Build exactly one blocker from the structured key and reason without changing the legacy reason text.
    It 'UnitT04_UsesStructuredUnprovenSourceFieldsWithCommaKeys' {
        Import-Module (Join-Path $scriptRoot 'LocalizationWorksetContract.psm1') -Force
        $legacyReason = 'unproven_source_fields: a, b (unproven_language_expression)'
        $coverage = [ordered]@{
            unprovenFields = @([ordered]@{ key = 'a, b'; reason = 'unproven_language_expression' })
            blockedUnits = @()
            blockedReasons = @($legacyReason)
        }

        $report = Get-LocalizationBlockingReport -Status blocked -NewCoverage $coverage
        $blockers = @($report.blockers | Where-Object code -CEQ 'unproven_source_fields')

        $blockers.Count | Should -Be 1
        $blockers[0].key | Should -BeExactly 'a, b'
        $blockers[0].detailCode | Should -BeExactly 'unproven_language_expression'
        $coverage.blockedReasons[0] | Should -BeExactly $legacyReason
    }

    # Scenario: A structured blocked localization unit has a legal Lua key containing the legacy list separator.
    # Purpose: Build exactly one blocker from the blocked-unit record instead of splitting its flattened reason.
    It 'UnitT06_UsesStructuredBlockedUnitsWithSemicolonKeys' {
        Import-Module (Join-Path $scriptRoot 'LocalizationWorksetContract.psm1') -Force
        $legacyReason = 'unproven_localization_units: a; b (missing_en_source_expression)'
        $coverage = [ordered]@{
            unprovenFields = @()
            blockedUnits = @([ordered]@{ key = 'a; b'; reason = 'missing_en_source_expression' })
            blockedReasons = @($legacyReason)
        }

        $report = Get-LocalizationBlockingReport -Status blocked -OldCoverage $coverage
        $blockers = @($report.blockers | Where-Object code -CEQ 'unproven_localization_units')

        $blockers.Count | Should -Be 1
        $blockers[0].key | Should -BeExactly 'a; b'
        $blockers[0].detailCode | Should -BeExactly 'missing_en_source_expression'
        $coverage.blockedReasons[0] | Should -BeExactly $legacyReason
    }

    # Scenario: A legacy workset only has a flattened nested reason whose separator may belong to its Lua key.
    # Purpose: Preserve the whole ambiguous detail as one conservative blocker instead of guessing a key boundary.
    It 'UnitT08_PreservesAmbiguousLegacyNestedReasonAsOneBlocker' {
        Import-Module (Join-Path $scriptRoot 'LocalizationWorksetContract.psm1') -Force
        $coverage = [ordered]@{
            blockedReasons = @('unproven_source_fields: a, b (unproven_language_expression)')
        }

        $report = Get-LocalizationBlockingReport -Status blocked -NewCoverage $coverage
        $blockers = @($report.blockers | Where-Object code -CEQ 'unproven_source_fields')

        $blockers.Count | Should -Be 1
        $blockers[0].key | Should -BeNullOrEmpty
        $blockers[0].detailCode | Should -BeNullOrEmpty
        $blockers[0].expression | Should -BeExactly 'a, b (unproven_language_expression)'
    }

    # Scenario: A root-level localization unit becomes a non-localization table in NEW.
    # Purpose: Preserve the legacy bare blocker key for root-level units.
    It 'UnitT09_PreservesBareRootLevelBlockerKeys' {
        Import-Module (Join-Path $scriptRoot 'LocalizationWorksetContract.psm1') -Force
        $records = @([ordered]@{
            blockedReason = 'localization_key_no_longer_unit'
            containerPath = '$'
            key = 'legacy'
            old = [ordered]@{ zhTwExpression = [ordered]@{ canonical = '"Existing TW"' } }
        })

        $report = Get-LocalizationBlockingReport -Status blocked -Records $records

        $report.outcome | Should -BeExactly 'needs-human-decision'
        @($report.blockers).Count | Should -Be 1
        $report.blockers[0].key | Should -BeExactly 'legacy'
        $report.blockers[0].humanDecision.decision | Should -Match '`legacy`'
    }

    # Scenario: Schema 15 replaces agent-authored byte spans with one deterministic localization workset.
    # Purpose: Require separate static scanning, workset generation, and workset application boundaries.
    It 'UnitT10_PublishesTheLocalizationWorksetEntrypoints' {
        Test-Path -LiteralPath (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -PathType Leaf | Should -Be $true
        Test-Path -LiteralPath (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') -PathType Leaf | Should -Be $true
        Test-Path -LiteralPath (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -PathType Leaf | Should -Be $true
        Test-Path -LiteralPath (Join-Path $scriptRoot 'Test-LocalizationWorksetReceipt.ps1') -PathType Leaf | Should -Be $true
        Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
        Get-Command Test-LuaTableFieldAssignment -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
    }

    # Scenario: Identical static OLD and NEW localization tables produce a ready workset and a repeated idempotent result.
    # Purpose: Add the v1 blocking contract without changing existing ready fields or persisted idempotency.
    It 'InterT00_EmitsAnEmptyReadyBlockingContract' {
        $lua = 'return { stable = { en = "Same", ["zh-tw"] = "TW" } }'
        $fixture = New-TestWorksetFixture -OldLua $lua -NewLua $lua

        $first = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId contract-ready -PassThru
        $second = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId contract-ready -PassThru
        $workset = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable

        $first.result | Should -BeExactly 'passed'
        $first.status | Should -BeExactly 'ready'
        $first.idempotent | Should -BeFalse
        $second.idempotent | Should -BeTrue
        $first.blockingContract | Should -BeExactly 'localization-blockers-v1'
        $first.outcome | Should -BeExactly 'ready'
        @($first.blockers).Count | Should -Be 0
        @($first.humanDecisions).Count | Should -Be 0
        $workset.blockingContract | Should -BeExactly 'localization-blockers-v1'
        $workset.outcome | Should -BeExactly 'ready'
        @($workset.blockers).Count | Should -Be 0
        @($workset.humanDecisions).Count | Should -Be 0
        $workset.counts.Contains('generated_unchanged_untranslated') | Should -BeFalse
    }

    # Scenario: An applied workset has its persisted blocker evidence changed without recomputing the immutable hash.
    # Purpose: Bind blocker details to the receipt's immutable contract before any downstream receipt checks run.
    It 'InterT01_RejectsTamperedBlockersDuringReceiptVerification' {
        $lua = 'return { stable = { en = "Same", ["zh-tw"] = "TW" } }'
        $fixture = New-TestWorksetFixture -OldLua $lua -NewLua $lua
        $null = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId blockers-tamper -PassThru
        $rawNewPath = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
        [IO.File]::WriteAllBytes($rawNewPath, [IO.File]::ReadAllBytes((Join-Path $fixture.StagingModPath 'Example_localization.lua')))
        $null = & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath -PassThru
        $workset = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $workset.blockers = @([ordered]@{
            code = 'tampered'; detailCode = $null; scope = 'document'; side = 'new'; key = $null; expression = $null
            stage = 'scan'; missingEvidence = 'tampered'; humanDecision = $null
        })
        $workset | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $fixture.OutputPath -NoNewline

        { & (Join-Path $scriptRoot 'Test-LocalizationWorksetReceipt.ps1') `
                -WorksetPath $fixture.OutputPath -NewPath $rawNewPath `
                -MergedPath (Join-Path $fixture.StagingModPath 'Example_localization.lua') `
                -RepositoryRoot $fixture.RepositoryRoot -ExpectedBaseOid $fixture.BaseOid `
                -ExpectedModRelativePath $fixture.ModRelativePath } |
            Should -Throw '*immutable contract changed*'
    }

    # Scenario: NEW ends inside a quoted string while OLD remains a valid localization document.
    # Purpose: Emit the scanner's stable lexical code at the scan stage and retain the offset sentence as expression evidence.
    It 'InterT03_ReportsUnterminatedQuotedStringsAsScanBlockers' {
        $fixture = New-TestWorksetFixture `
            -OldLua 'return { stable = { en = "Same", ["zh-tw"] = "TW" } }' `
            -NewLua 'return { stable = { en = "unterminated } }'

        $result = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId lexical-block -PassThru

        $result.reason | Should -Match 'lexical_error_unterminated_quoted_string at character [0-9]+\.'
        $blocker = @($result.blockers | Where-Object code -CEQ 'lexical_error_unterminated_quoted_string')[0]
        $blocker.code | Should -BeExactly 'lexical_error_unterminated_quoted_string'
        $blocker.stage | Should -BeExactly 'scan'
        $blocker.expression | Should -Match '^at character [0-9]+\.$'
    }

    # Scenario: A workset created before localization-blockers-v1 is resumed after the contract is introduced.
    # Purpose: Keep its original immutable projection and bytes while exposing the v1 report through stdout and receipt verification.
    It 'InterT05_ResumesPreBlockingContractWorksetsWithoutRewritingThem' {
        $lua = 'return { stable = { en = "Same", ["zh-tw"] = "TW" } }'
        $fixture = New-TestWorksetFixture -OldLua $lua -NewLua $lua
        $null = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId legacy-contract -PassThru
        $rawNewPath = Join-Path (Split-Path -Parent $fixture.OutputPath) 'legacy-new.lua'
        [IO.File]::WriteAllBytes($rawNewPath, [IO.File]::ReadAllBytes((Join-Path $fixture.StagingModPath 'Example_localization.lua')))
        $legacy = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        foreach ($field in @('blockingContract', 'outcome', 'blockers', 'humanDecisions')) { $legacy.Remove($field) }
        $legacy.immutableContractSha256 = Get-ImmutableWorksetContractSha256 -Workset $legacy
        $legacy | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $fixture.OutputPath -NoNewline
        $before = (Get-FileHash -LiteralPath $fixture.OutputPath -Algorithm SHA256).Hash

        $stdout = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId legacy-contract
        $result = $stdout | ConvertFrom-Json

        $result.idempotent | Should -BeTrue
        $result.blockingContract | Should -BeExactly 'localization-blockers-v1'
        $result.outcome | Should -BeExactly 'ready'
        @($result.blockers).Count | Should -Be 0
        @($result.humanDecisions).Count | Should -Be 0
        (Get-FileHash -LiteralPath $fixture.OutputPath -Algorithm SHA256).Hash | Should -BeExactly $before
        $null = & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath -PassThru
        (& (Join-Path $scriptRoot 'Test-LocalizationWorksetReceipt.ps1') `
                -WorksetPath $fixture.OutputPath -NewPath $rawNewPath `
                -MergedPath (Join-Path $fixture.StagingModPath 'Example_localization.lua') `
                -RepositoryRoot $fixture.RepositoryRoot -ExpectedBaseOid $fixture.BaseOid `
                -ExpectedModRelativePath $fixture.ModRelativePath -PassThru).result | Should -BeExactly 'passed'
    }

    # Scenario: A pre-contract blocked workset contains source gaps without key paths.
    # Purpose: Preserve its immutable bytes while reporting the freshly scanned full blocker path.
    It 'InterT90_ResumesLegacyBlockedSourceGapsWithFullBlockerPaths' {
        $lua = 'return { a = { en = "A", ["zh-tw"] = "甲", metadata = f() } }'
        $fixture = New-TestWorksetFixture -OldLua $lua -NewLua $lua
        $null = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId legacy-gap -PassThru
        $legacy = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $legacy.status | Should -BeExactly 'blocked'
        foreach ($field in @('blockingContract', 'outcome', 'blockers', 'humanDecisions')) { $legacy.Remove($field) }
        foreach ($side in @('old', 'new')) {
            @($legacy[$side].coverage.unprovenFields).Count | Should -BeGreaterThan 0
            foreach ($gap in $legacy[$side].coverage.unprovenFields) { $gap.Remove('keyPath') }
        }
        $legacy.immutableContractSha256 = Get-ImmutableWorksetContractSha256 -Workset $legacy
        $legacy | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $fixture.OutputPath -NoNewline
        $before = (Get-FileHash -LiteralPath $fixture.OutputPath -Algorithm SHA256).Hash

        $result = (& (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId legacy-gap) | ConvertFrom-Json

        $result.idempotent | Should -BeTrue
        $result.status | Should -BeExactly 'blocked'
        @($result.blockers | Where-Object { $_.key -ceq 'a.metadata' }).Count | Should -BeGreaterThan 0
        (Get-FileHash -LiteralPath $fixture.OutputPath -Algorithm SHA256).Hash | Should -BeExactly $before
    }

    # Scenario: A post-contract blocked workset loses a source-gap key path.
    # Purpose: Reject the changed immutable contract rather than applying the legacy projection.
    It 'InterT91_RejectsMissingPostContractSourceGapKeyPath' {
        $lua = 'return { a = { en = "A", ["zh-tw"] = "甲", metadata = f() } }'
        $fixture = New-TestWorksetFixture -OldLua $lua -NewLua $lua
        $null = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId current-gap -PassThru
        $workset = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $workset.blockingContract | Should -BeExactly 'localization-blockers-v1'
        @($workset.old.coverage.unprovenFields).Count | Should -BeGreaterThan 0
        $workset.old.coverage.unprovenFields[0].Remove('keyPath')
        $workset.immutableContractSha256 = Get-ImmutableWorksetContractSha256 -Workset $workset
        $workset | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $fixture.OutputPath -NoNewline

        { & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId current-gap -PassThru } |
            Should -Throw '*immutable contract changed*'
    }

    # Scenario: A blocked workset has a unit blocker, a document blocker, and one corresponding human decision emitted through stdout.
    # Purpose: Keep collection fields as JSON arrays and optional blocker members as JSON null across initial and idempotent output.
    It 'InterT07_EmitsBlockedStdoutWithStableArraysAndNulls' {
        $fixture = New-TestWorksetFixture `
            -OldLua 'return { legacy = { en = "English", ["zh-tw"] = "Existing TW" } }' `
            -NewLua 'return { legacy = {} }'

        $firstStdout = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId blocked-json
        $firstDocument = [Text.Json.JsonDocument]::Parse([string]$firstStdout)
        try {
            $root = $firstDocument.RootElement
            $root.GetProperty('blockers').ValueKind | Should -Be ([Text.Json.JsonValueKind]::Array)
            $root.GetProperty('humanDecisions').ValueKind | Should -Be ([Text.Json.JsonValueKind]::Array)
            $root.GetProperty('blockers').GetArrayLength() | Should -Be 2
            $root.GetProperty('humanDecisions').GetArrayLength() | Should -Be 1
            $unitBlocker = $root.GetProperty('blockers')[0]
            $unitBlocker.GetProperty('code').GetString() | Should -BeExactly 'localization_key_no_longer_unit'
            $unitBlocker.GetProperty('scope').GetString() | Should -BeExactly 'unit'
            $unitBlocker.GetProperty('side').GetString() | Should -BeExactly 'old-new'
            $unitBlocker.GetProperty('key').GetString() | Should -BeExactly 'legacy'
            $unitBlocker.GetProperty('detailCode').ValueKind | Should -Be ([Text.Json.JsonValueKind]::Null)
            $unitBlocker.GetProperty('expression').ValueKind | Should -Be ([Text.Json.JsonValueKind]::Null)
            $unitBlocker.GetProperty('humanDecision').ValueKind | Should -Be ([Text.Json.JsonValueKind]::Object)
            $documentBlocker = $root.GetProperty('blockers')[1]
            $documentBlocker.GetProperty('code').GetString() | Should -BeExactly 'no_proven_localization_units'
            $documentBlocker.GetProperty('scope').GetString() | Should -BeExactly 'document'
            $documentBlocker.GetProperty('side').GetString() | Should -BeExactly 'new'
            $documentBlocker.GetProperty('key').ValueKind | Should -Be ([Text.Json.JsonValueKind]::Null)
            $documentBlocker.GetProperty('detailCode').ValueKind | Should -Be ([Text.Json.JsonValueKind]::Null)
            $documentBlocker.GetProperty('expression').ValueKind | Should -Be ([Text.Json.JsonValueKind]::Null)
            $documentBlocker.GetProperty('humanDecision').ValueKind | Should -Be ([Text.Json.JsonValueKind]::Null)
        }
        finally { $firstDocument.Dispose() }

        $secondStdout = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId blocked-json
        ($secondStdout | ConvertFrom-Json).idempotent | Should -BeTrue
    }

    # Scenario: A blocked workset emits Traditional Chinese missing-evidence text through stdout on a non-UTF-8-capable host.
    # Purpose: Keep the stdout JSON byte-safe for UTF-8 consumers by escaping every non-ASCII character without losing its value.
    It 'InterT08_EmitsBlockedStdoutAsAsciiJsonWithoutLosingTraditionalChinese' {
        $fixture = New-TestWorksetFixture `
            -OldLua 'return { legacy = { en = "English", ["zh-tw"] = "Existing TW" } }' `
            -NewLua 'return { legacy = {} }'

        $stdout = [string](& (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId ascii-blocked-json)
        $stdoutBytes = [Text.UTF8Encoding]::new($false, $true).GetBytes($stdout)

        @($stdout.ToCharArray() | Where-Object { [int]$_ -ge 0x80 }).Count | Should -Be 0
        @($stdoutBytes | Where-Object { $_ -ge 0x80 }).Count | Should -Be 0
        $decoded = [Text.UTF8Encoding]::new($false, $true).GetString($stdoutBytes)
        $document = [Text.Json.JsonDocument]::Parse($decoded)
        try {
            $document.RootElement.GetProperty('blockers')[0].GetProperty('missingEvidence').GetString() |
                Should -BeExactly '需確認該鍵在 NEW 中不再是本地化單元，並決定是否放棄既有繁中。'
        }
        finally { $document.Dispose() }
    }

    # Scenario: OLD or NEW resolves to more than one localization entry before scanning begins.
    # Purpose: Identify the failing locate branch with the matching side.
    It 'InterT09_ReportsTheSideOfNonUniqueLocalizationEntries' {
        $lua = 'return { stable = { en = "Same", ["zh-tw"] = "TW" } }'
        $oldFixture = New-TestWorksetFixture -OldLua $lua -NewLua $lua
        [IO.File]::WriteAllText((Join-Path $oldFixture.RepositoryRoot 'mods/Example/Extra_localization.lua'), $lua)
        & git -C $oldFixture.RepositoryRoot add -- mods/Example
        & git -C $oldFixture.RepositoryRoot commit --quiet -m second-old-entry
        $oldFixture.BaseOid = (& git -C $oldFixture.RepositoryRoot rev-parse HEAD).Trim()

        $oldResult = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @oldFixture -SourceId old-locate -PassThru
        $oldResult.blockers[0].stage | Should -BeExactly 'locate'
        $oldResult.blockers[0].side | Should -BeExactly 'old'

        $newFixture = New-TestWorksetFixture -OldLua $lua -NewLua $lua
        [IO.File]::WriteAllText((Join-Path $newFixture.StagingModPath 'Extra_localization.lua'), $lua)
        $newResult = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @newFixture -SourceId new-locate -PassThru
        $newResult.blockers[0].stage | Should -BeExactly 'locate'
        $newResult.blockers[0].side | Should -BeExactly 'new'
    }

    # Scenario: An approved expression changes Lua tokens, game references, format arguments, or ordinary text.
    # Purpose: Allow literal translation while protecting runtime references and format arguments.
    foreach ($testCase in @(
        @{ label = 'added function call'; source = '"a"'; target = '"a" .. example.call("x") .. "b"'; expected = $false }
        @{ label = 'added Localize call'; source = '"a"'; target = '"a" .. Localize("key")'; expected = $false }
        @{ label = 'removed concatenation'; source = '"a" .. "b"'; target = '"c"'; expected = $false }
        @{ label = 'renamed function'; source = 'string.format("%s old", x)'; target = 'string.gsub("%s new", x)'; expected = $false }
        @{ label = 'added concatenation and string'; source = '"a" .. x'; target = '"甲" .. x .. "乙"'; expected = $false }
        @{ label = 'added format argument'; source = 'string.format("%s", x)'; target = 'string.format("%s", x, "多")'; expected = $false }
        @{ label = 'moved string'; source = '"a" .. x'; target = 'x .. "甲"'; expected = $false }
        @{ label = 'added string with the same non-string sequence'; source = 'f("a")'; target = 'f("甲") "乙"'; expected = $false }
        @{ label = 'moved string with the same non-string sequence'; source = 'f "a" .. x'; target = 'f .. x "甲"'; expected = $false }
        @{ label = 'string replacement'; source = '"a" .. x'; target = '"甲" .. x'; expected = $true }
        @{ label = 'plain long string replacement'; source = '[[English]]'; target = '"譯文"'; expected = $true }
        @{ label = 'changed Localize key'; source = 'Localize("key")'; target = 'Localize("other")'; expected = $false }
        @{ label = 'same Localize key with different quotes'; source = 'Localize("loc_key")'; target = "Localize('loc_key')"; expected = $true }
        @{ label = 'changed composed Localize key'; source = 'Localize("loc_key") .. ": %s"'; target = 'Localize("loc_other") .. ": %s"'; expected = $false }
        @{ label = 'changed format type'; source = 'Localize("loc_key") .. ": %s"'; target = 'Localize("loc_key") .. ": %d"'; expected = $false }
        @{ label = 'reordered format arguments'; source = '"Run: %s %d"'; target = '"執行：%d %s"'; expected = $false }
        @{ label = 'changed escaped format'; source = '"\x25s"'; target = '"%d"'; expected = $false }
        @{ label = 'same format arguments in a literal chain'; source = 'format(("a %s" .. " b %d"), name, count)'; target = 'format(("甲" .. " %s %d"), name, count)'; expected = $true }
        @{ label = 'format arguments move into a parenthesized literal'; source = 'format("a %s" .. (" b %d"), name, count)'; target = 'format("甲" .. (" %s %d"), name, count)'; expected = $true }
        @{ label = 'format arguments reorder in a parenthesized literal'; source = 'format("a %s" .. (" b %d"), name, count)'; target = 'format("甲" .. (" %d %s"), name, count)'; expected = $false }
        @{ label = 'format arguments move to a value argument'; source = 'string.format("a %s" .. (" b %d"), "name", count)'; target = 'string.format("甲" .. (" %s"), "name %d", count)'; expected = $false }
        @{ label = 'format arguments stay within a parenthesized receiver'; source = '(("a %s") .. " b %d"):format(name, count)'; target = '(("甲") .. " %s %d"):format(name, count)'; expected = $true }
        @{ label = 'format arguments stay within a nested format call'; source = 'format(format("a %s", name) .. (" b %d"), count)'; target = 'format(format("甲", name) .. (" %s %d"), count)'; expected = $false }
        @{ label = 'non-format call keeps format arguments in their literal'; source = 'other.format("a %s" .. " b %d", name, count)'; target = 'other.format("甲" .. " %s %d", name, count)'; expected = $false }
        @{ label = 'format moves arguments between calls'; source = 'format("%s", name) .. format("%d", count)'; target = 'format("%d", name) .. format("%s", count)'; expected = $false }
        @{ label = 'literal quoting'; source = '"English"'; target = '[=[譯文]=]'; expected = $true }
        @{ label = 'format string'; source = 'string.format("%s old", x)'; target = "string.format('%s 新', x)"; expected = $true }
    )) {
        $testCaseNumber++
        It "UnitT${testCaseNumber}_OnlyChangesUnprotectedLuaStringContent: $($testCase.label)" -ForEach @($testCase) {
            Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
            Test-LuaNonStringTokenSequence -Source $source -Translation $target | Should -Be $expected
        }
    }

    It 'UnitT12_HashesByteExactTranslationBindingVector' {
        Import-Module (Join-Path $scriptRoot 'LocalizationWorksetContract.psm1') -Force
        $skillRoot = Join-Path $TestDrive 'fixed-binding'
        New-Item -Path (Join-Path $skillRoot 'assets') -ItemType Directory -Force | Out-Null
        '{"manifestVersion":1,"files":[{"repo":"mods","path":"Rules/a.md","modes":["update"],"modFilter":null},{"repo":"mods","path":"excluded","modes":["improve"],"modFilter":null}]}' |
            Set-Content -LiteralPath (Join-Path $skillRoot 'assets/api-rules-manifest.json')
        '{"model":"fixed-model"}' | Set-Content -LiteralPath (Join-Path $skillRoot 'assets/api-translation.json')
        Mock Get-LocalizationGitBlobBytes -ModuleName LocalizationWorksetContract {
            switch -CaseSensitive ($Object.Split(':', 2)[1]) {
                'Rules/a.md' { return ,[Convert]::FromHexString('efbbbf610d0a') }
                'Referneces/Translation.md' { return ,[Text.Encoding]::UTF8.GetBytes("test`n") }
                default { throw "Unexpected blob: $Object" }
            }
        }
        $binding = Get-LocalizationTranslationBinding -SkillRoot $skillRoot -RepositoryRoot $TestDrive `
            -BaseOid ('1' * 40) -Mode update -ModRelativePath 'mods/Example'
        $binding.modelId | Should -BeExactly 'fixed-model'
        $binding.rulesManifest[0].sha256 | Should -BeExactly 'ea3948106c12d96eaf84d4bb8be214b194c3442acb99a3005251960b0ec2ba63'
        $binding.rulesSha256 | Should -BeExactly 'c97468ce076ff86d35ca1841979eeb80a8927b2ee0682968e828cfe88c6581d2'
        $binding.glossarySha256 | Should -BeExactly 'f2ca1bb6c7e907d06dafe4687e579fce76b37e4e93b7605022da52e6ccc26fd2'
    }

    # Scenario: Two blockers have the same identity, but only the later blocker requires a human decision.
    # Purpose: Merge the duplicate into the first position while retaining the required human decision.
    It 'UnitT13_DeduplicatesOnlyIdenticalHumanDecisionBlockers' {
        Import-Module (Join-Path $scriptRoot 'LocalizationWorksetContract.psm1') -Force
        $records = @(
            [ordered]@{
                blockedReason = 'localization_key_no_longer_unit'; containerPath = '$'; key = 'legacy'
                old = [ordered]@{ zhTwExpression = $null }
            },
            [ordered]@{
                blockedReason = 'localization_key_no_longer_unit'; containerPath = '$'; key = 'legacy'
                old = [ordered]@{ zhTwExpression = [ordered]@{ canonical = '"Existing TW"' } }
            }
        )

        $firstDescriptor = Get-LocalizationBlockerDescriptor `
            -Code 'localization_key_no_longer_unit' -Key 'legacy' -Scope unit -OldHasZhTw $false
        $report = Get-LocalizationBlockingReport -Status blocked -Records $records

        $report.outcome | Should -BeExactly 'needs-human-decision'
        @($report.blockers).Count | Should -Be 1
        @($report.humanDecisions).Count | Should -Be 1
        $report.blockers[0].stage | Should -BeExactly $firstDescriptor.stage
        $report.blockers[0].missingEvidence | Should -BeExactly $firstDescriptor.missingEvidence
        $report.blockers[0].humanDecision.required | Should -BeTrue
        $report.blockers[0].humanDecision.decision | Should -BeExactly $report.humanDecisions[0]
    }

    # Scenario: The scanner reports a lexical failure as a code followed by an offset sentence without a colon.
    # Purpose: Preserve the stable lexical code and its diagnostic expression instead of treating the offset as part of the code.
    It 'UnitT14_SplitsScannerLexicalReasonsWithoutAColon' {
        $blocker = @(ConvertTo-LocalizationBlockers `
            -Reason 'lexical_error_unterminated_quoted_string at character 42.' -Scope document -Side new)[0]

        $blocker.code | Should -BeExactly 'lexical_error_unterminated_quoted_string'
        $blocker.expression | Should -BeExactly 'at character 42.'
        $blocker.stage | Should -BeExactly 'scan'
    }

    # Scenario: Structured blocked units omit paths while same-side workset records retain unit identities and paths.
    # Purpose: Recover duplicate nested blocker paths from records and keep a root-level blocker bare.
    It 'UnitT16_UsesFullPathsForStructuredBlockedUnits' {
        Import-Module (Join-Path $scriptRoot 'LocalizationWorksetContract.psm1') -Force
        $records = @(
            [ordered]@{ blockedReason = $null; new = [ordered]@{ unitId = 'mod :: $.section_b :: title :: 1'; containerPath = '$.section_b'; key = 'title'; blockedReason = 'missing_en_source_expression' } }
            [ordered]@{ blockedReason = $null; new = [ordered]@{ unitId = 'mod :: $.section_a :: title :: 1'; containerPath = '$.section_a'; key = 'title'; blockedReason = 'missing_en_source_expression' } }
            [ordered]@{ blockedReason = $null; new = [ordered]@{ unitId = 'mod :: $ :: root_title :: 1'; containerPath = '$'; key = 'root_title'; blockedReason = 'missing_en_source_expression' } }
        )
        $coverage = [ordered]@{
            unprovenFields = @()
            blockedUnits = @(
                [ordered]@{ unitId = 'mod :: $.section_a :: title :: 1'; key = 'title'; reason = 'missing_en_source_expression' }
                [ordered]@{ key = 'title'; reason = 'missing_en_source_expression' }
                [ordered]@{ key = 'root_title'; reason = 'missing_en_source_expression' }
            )
            blockedReasons = @('unproven_localization_units: title (missing_en_source_expression); title (missing_en_source_expression); root_title (missing_en_source_expression)')
        }

        $report = Get-LocalizationBlockingReport -Status blocked -Records $records -NewCoverage $coverage
        $blockers = @($report.blockers | Where-Object code -CEQ 'unproven_localization_units')

        $blockers.Count | Should -Be 3
        @($blockers.key) | Should -Be @('section_a.title', 'section_b.title', 'root_title')
    }

    # Scenario: A translated OLD root unit remains in NEW only as an empty table with no other proven units.
    # Purpose: Merge the unit record and coverage path for the same code and unit without dropping a distinct document-level reason.
    It 'UnitT17_MergesLostRootUnitCoverageWithItsUnitRecord' {
        Import-Module (Join-Path $scriptRoot 'LocalizationWorksetContract.psm1') -Force
        $records = @([ordered]@{
            blockedReason = 'localization_key_no_longer_unit'; containerPath = '$'; key = 'legacy'
            old = [ordered]@{ zhTwExpression = [ordered]@{ text = 'Existing TW' } }; new = $null
        })
        $coverage = [ordered]@{
            unprovenFields = @(); blockedUnits = @()
            blockedReasons = @('no_proven_localization_units', 'localization_key_no_longer_unit: $.legacy')
        }

        $report = Get-LocalizationBlockingReport -Status blocked -Records $records -NewCoverage $coverage

        @($report.blockers).Count | Should -Be 2
        $report.blockers[0].code | Should -BeExactly 'localization_key_no_longer_unit'
        $report.blockers[0].scope | Should -BeExactly 'unit'
        $report.blockers[0].side | Should -BeExactly 'old-new'
        $report.blockers[0].key | Should -BeExactly 'legacy'
        $report.blockers[0].humanDecision.required | Should -BeTrue
        $report.blockers[1].code | Should -BeExactly 'no_proven_localization_units'
        $report.blockers[1].scope | Should -BeExactly 'document'
        $report.blockers[1].side | Should -BeExactly 'new'
        $report.blockers[1].key | Should -BeNullOrEmpty
        $report.blockers[1].humanDecision | Should -BeNullOrEmpty
        @($report.humanDecisions).Count | Should -Be 1
    }

    # Scenario: Coverage exposes multiple blocked reason codes, including a document-level reason beside a unit-level reason.
    # Purpose: Require every reason code to retain at least one corresponding structured blocker.
    It 'UnitT18_MapsEveryCoverageReasonCodeToABlocker' {
        Import-Module (Join-Path $scriptRoot 'LocalizationWorksetContract.psm1') -Force
        $records = @([ordered]@{
            blockedReason = 'localization_key_no_longer_unit'; containerPath = '$'; key = 'legacy'
            old = [ordered]@{ zhTwExpression = [ordered]@{ text = 'Existing TW' } }; new = $null
        })
        $coverage = [ordered]@{
            unprovenFields = @(); blockedUnits = @()
            blockedReasons = @('no_proven_localization_units', 'localization_key_no_longer_unit: $.legacy')
        }

        $report = Get-LocalizationBlockingReport -Status blocked -Records $records -NewCoverage $coverage
        $reasonCodes = @($coverage.blockedReasons | ForEach-Object { ([string]$_).Split(':', 2)[0].Trim() })

        foreach ($reasonCode in $reasonCodes) {
            @($report.blockers | Where-Object code -CEQ $reasonCode).Count | Should -BeGreaterOrEqual 1
        }
    }

    # The consumer gate requires every discovered test to run.
    if (-not [string]::IsNullOrWhiteSpace($env:SYP419_PYTHON)) {
        It 'InterT13_MatchesPythonTranslationBinding' {
            $repository = Join-Path $TestDrive 'binding-cross-check'
            New-Item -Path $repository -ItemType Directory | Out-Null
            & git -C $repository init --quiet
            Add-TestTranslationRules -RepositoryRoot $repository
            $baseTree = (& git -C $repository write-tree).Trim()
            $LASTEXITCODE | Should -Be 0
            'changed working tree glossary' | Set-Content -LiteralPath (Join-Path $repository 'Referneces/Translation.md')
            Import-Module (Join-Path $scriptRoot 'LocalizationWorksetContract.psm1') -Force
            $skillRoot = Split-Path -Parent $scriptRoot
            foreach ($mode in @('update', 'improve')) {
                $modPath = 'mods/enhanced_DESCRIPTIONS'
                $powershell = Get-LocalizationTranslationBinding -SkillRoot $skillRoot -RepositoryRoot $repository `
                    -BaseOid $baseTree -Mode $mode -ModRelativePath $modPath
                $lines = & $env:SYP419_PYTHON -B (Join-Path $repoRoot 'packages/darktide-translate/darktide_translate.py') binding `
                    --mods-root $repository --mode $mode --mod-relative-path $modPath --base-oid $baseTree
                $LASTEXITCODE | Should -Be 0
                $python = ($lines -join "`n") | ConvertFrom-Json -AsHashtable
                $powershell.rulesSha256 | Should -BeExactly $python.rulesSha256
                $powershell.glossarySha256 | Should -BeExactly $python.glossarySha256
            }
        }
    }

    # Scenario: A localization file uses duplicate keys, bracketed language names, dynamic keys, comments, and multiline expressions.
    # Purpose: Produce stable unit identities and raw expression spans without executing Lua or losing BOM/newline information.
    It 'UnitT20_StaticallyScansComplexLuaLocalizationUnits' {
        $path = Join-Path $TestDrive 'complex_localization.lua'
        $lua = @'
return {
    duplicate = { en = "One", ["zh-tw"] = "壹" }, -- first occurrence
    duplicate = {
        ["en"] = string.format("Two %s", value),
        ['zh-tw'] = cf("貳")
    },
    [SettingNames.Enable] = {en=Localize("enabled"),["zh-tw"]="啟用"}
}
'@ -replace "`n", "`r`n"
        [IO.File]::WriteAllText($path, $lua, [Text.UTF8Encoding]::new($true))
        Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force

        $document = Get-LuaLocalizationDocument -Path $path -SourceId 'example'

        $document.bom | Should -Be $true
        $document.newline | Should -Be 'crlf'
        @($document.units).Count | Should -Be 3
        $document.units[0].unitId | Should -Be 'example :: $ :: duplicate :: 1'
        $document.units[1].unitId | Should -Be 'example :: $ :: duplicate :: 2'
        $document.units[2].key | Should -Be '[SettingNames.Enable]'
        $document.units[1].sourceExpression.raw | Should -Be 'string.format("Two %s", value)'
        $document.units[1].zhTwExpression.raw | Should -Be 'cf("貳")'
        $document.units[1].sourceExpression.isDirectLocalizeCall | Should -BeFalse
        $document.units[2].sourceExpression.isDirectLocalizeCall | Should -BeTrue
        $document.units[2].sourceExpression.startByte | Should -BeGreaterThan 0
        $document.units[2].zhTwExpression.lengthByte | Should -BeGreaterThan 0
    }

    # Scenario: Localization expressions use global Localize or a verified TextUtils module binding, combine neutral separators, or contain shadowing and dynamic inputs.
    # Purpose: Reserve localized_source for expressions whose visible text is fully locale-resolved without accepting altered bindings, extra arguments, or literal text.
    It 'UnitT22_RecognizesOnlyVerifiedLocaleResolvedCallsAndNeutralSeparators' {
        Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
        $globalLua = 'return { key = { en = Localize("loc_social_menu_leave_party") } }'
        $contentlessLua = 'return { key = { en = (Localize("loc_weapon_special_defensive_stance") .. " - " .. Localize("loc_weapon_family_ogryn_powermaul_slabshield_p1_m1")) } }'
        $contentfulLua = 'return { key = { en = Localize("loc_social_menu_leave_party") .. " now" } }'
        $shadowedLua = 'local Localize = function(value) return value end; return { key = { en = Localize("plain English") } }'
        $textUtilsLua = @'
local TextUtils = require("scripts/utilities/ui/text")
return {
    upper = { en = TextUtils.localize_to_upper("loc_eor_card_base_xp") },
    joined = { en = TextUtils.localize_to_upper("loc_group_finder_category_option_difficulty") .. ": " }
}
'@
        $negativeTextUtilsLua = @(
            'local TextUtils = require("scripts/utilities/ui/text"); TextUtils = TextUtils; return { key = { en = TextUtils.localize_to_upper("loc_a") } }',
            'local TextUtils = require("other/module"); return { key = { en = TextUtils.localize_to_upper("loc_a") } }',
            'local TextUtils = require("scripts/utilities/ui/text"); return { key = { en = TextUtils.localize_to_upper("loc_a", nil) } }',
            'local TextUtils = require("scripts/utilities/ui/text"); local key = "loc_a"; return { key = { en = TextUtils.localize_to_upper(key) } }',
            'local TextUtils = require("scripts/utilities/ui/text"); return { key = { en = TextUtils.localize_to_upper("loc_a") .. " difficulty" } }',
            'if true then local TextUtils = require("scripts/utilities/ui/text") end; return { key = { en = TextUtils.localize_to_upper("loc_a") } }',
            'local TextUtils = require("scripts/utilities/ui/text"); do local TextUtils = TextUtils end; return { key = { en = TextUtils.localize_to_upper("loc_a") } }'
        )

        $globalDocument = Get-LuaLocalizationDocument `
            -Bytes ([Text.UTF8Encoding]::new($false).GetBytes($globalLua)) `
            -DisplayPath '<global-localize>' -SourceId 'global-localize'
        $shadowedDocument = Get-LuaLocalizationDocument `
            -Bytes ([Text.UTF8Encoding]::new($false).GetBytes($shadowedLua)) `
            -DisplayPath '<shadowed-localize>' -SourceId 'shadowed-localize'
        $contentlessDocument = Get-LuaLocalizationDocument `
            -Bytes ([Text.UTF8Encoding]::new($false).GetBytes($contentlessLua)) `
            -DisplayPath '<contentless-localize>' -SourceId 'contentless-localize'
        $contentfulDocument = Get-LuaLocalizationDocument `
            -Bytes ([Text.UTF8Encoding]::new($false).GetBytes($contentfulLua)) `
            -DisplayPath '<contentful-localize>' -SourceId 'contentful-localize'
        $textUtilsDocument = Get-LuaLocalizationDocument `
            -Bytes ([Text.UTF8Encoding]::new($false).GetBytes($textUtilsLua)) `
            -DisplayPath '<text-utils-localize-to-upper>' -SourceId 'text-utils-localize-to-upper'

        $globalDocument.units[0].sourceExpression.isDirectLocalizeCall | Should -BeTrue
        $shadowedDocument.units[0].sourceExpression.isDirectLocalizeCall | Should -BeFalse
        $globalDocument.units[0].sourceExpression.isFullyLocaleResolvedExpression | Should -BeTrue
        $contentlessDocument.units[0].sourceExpression.isFullyLocaleResolvedExpression | Should -BeTrue
        $contentfulDocument.units[0].sourceExpression.isFullyLocaleResolvedExpression | Should -BeFalse
        $shadowedDocument.units[0].sourceExpression.isFullyLocaleResolvedExpression | Should -BeFalse
        @($textUtilsDocument.units | Where-Object { -not $_.sourceExpression.isFullyLocaleResolvedExpression }).Count | Should -Be 0
        foreach ($lua in $negativeTextUtilsLua) {
            $document = Get-LuaLocalizationDocument `
                -Bytes ([Text.UTF8Encoding]::new($false).GetBytes($lua)) `
                -DisplayPath '<unproven-text-utils>' -SourceId 'unproven-text-utils'
            $document.units[0].sourceExpression.isFullyLocaleResolvedExpression | Should -BeFalse
        }
    }

    # Scenario: A bracketed zh-tw language key uses a valid Lua hexadecimal escape for the hyphen.
    # Purpose: Decode the key to its Lua value so automation cannot insert a duplicate semantic zh-tw field.
    It 'UnitT23_DecodesEscapesInBracketedLanguageKeys' {
        Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
        foreach ($escapedKey in @('zh\x2dtw', 'zh\45tw', 'zh\u{2D}tw', 'zh\z  -tw')) {
            $lua = 'return {{ escaped = {{ ["en"] = "Hello", ["{0}"] = "哈囉" }} }}' -f $escapedKey
            $document = Get-LuaLocalizationDocument `
                -Bytes ([Text.UTF8Encoding]::new($false).GetBytes($lua)) `
                -DisplayPath '<escaped-language-key>' `
                -SourceId 'escaped-language-key'

            @($document.units).Count | Should -Be 1
            $document.units[0].key | Should -Be 'escaped'
            $document.units[0].zhTwExpression.raw | Should -Be '"哈囉"'
        }
    }

    # Scenario: A bracketed zh-tw language key uses basic or equals-delimited Lua long strings, including an opening LF, CRLF, or CR.
    # Purpose: Decode the key to its Lua value so long-string syntax cannot hide an existing semantic zh-tw field.
    It 'UnitT24_DecodesLongStringsInBracketedLanguageKeys' {
        Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
        $openingNewlines = @([string][char]10, ([string][char]13 + [string][char]10), [string][char]13)
        $longKeys = @('[[zh-tw]]', '[=[zh-tw]=]') + @($openingNewlines | ForEach-Object {
            '[[' + $_ + 'zh-tw]]'
            '[=[' + $_ + 'zh-tw]=]'
        })
        foreach ($longKey in $longKeys) {
            $lua = 'return {{ escaped = {{ ["en"] = "Hello", [ {0} ] = "哈囉" }} }}' -f $longKey
            $document = Get-LuaLocalizationDocument `
                -Bytes ([Text.UTF8Encoding]::new($false).GetBytes($lua)) `
                -DisplayPath '<long-string-language-key>' `
                -SourceId 'long-string-language-key'

            @($document.units).Count | Should -Be 1
            $document.units[0].key | Should -Be 'escaped'
            $document.units[0].zhTwExpression.raw | Should -Be '"哈囉"'
        }
    }

    # Scenario: Comments and quoted strings mention the loader call syntax while executable code may contain the real call.
    # Purpose: Detect only lexical mod:io_dofile calls so untrusted text cannot falsely exclude a MOD from automation.
    It 'UnitT25_IgnoresLoaderSyntaxInsideCommentsAndStrings' {
        Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
        $textOnly = @'
-- mod:io_dofile("comment-only")
local note = "mod:io_dofile('string-only')"
'@
        $actualCall = 'mod:io_dofile("actual-loader")'
        $loaderWithSideEffect = @'
mod:io_dofile("actual-loader")
local side_effect = os.time()
'@

        $textDocument = Get-LuaLocalizationDocument -Bytes ([Text.UTF8Encoding]::new($false).GetBytes($textOnly)) -DisplayPath '<text-only>' -SourceId 'text-only'
        $callDocument = Get-LuaLocalizationDocument -Bytes ([Text.UTF8Encoding]::new($false).GetBytes($actualCall)) -DisplayPath '<actual-call>' -SourceId 'actual-call'
        $sideEffectDocument = Get-LuaLocalizationDocument -Bytes ([Text.UTF8Encoding]::new($false).GetBytes($loaderWithSideEffect)) -DisplayPath '<side-effect>' -SourceId 'side-effect'

        $textDocument.ioDofileLoaderCallCount | Should -Be 0
        $callDocument.ioDofileLoaderCallCount | Should -Be 1
        $callDocument.isIoDofileOnlyLoader | Should -Be $true
        $sideEffectDocument.ioDofileLoaderCallCount | Should -Be 1
        $sideEffectDocument.isIoDofileOnlyLoader | Should -Be $false
    }

    # Scenario: A quoted expression crosses scanner progress intervals, and a long comment spans multiple hash chunks.
    # Purpose: Keep the immutable MOD reservation fresh during CPU-bound Lua scanning, not only file and child-process waits.
    It 'UnitT26_HeartbeatsDuringLargeCpuBoundLuaScans' {
        Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
        $counter = [Runtime.CompilerServices.StrongBox[int]]::new(0)
        $tokenizerCounter = [Runtime.CompilerServices.StrongBox[int]]::new(0)
        $heartbeat = {
            $counter.Value++
            if ((Get-PSCallStack).FunctionName -contains 'Get-LuaTokens') { $tokenizerCounter.Value++ }
            'heartbeat-noise-must-not-escape'
        }.GetNewClosure()
        # Keep three hash chunks while using a bulk-scanned comment for padding.
        # The quoted expression still crosses four tokenizer progress intervals.
        $padding = [char]::ConvertFromUtf32(0x1F642) * (512KB + 1)
        $lua = '--[[' + $padding + "]]`n" +
            'return { key = { en = "' + [string]::new('a', 64KB) + '", ["zh-tw"] = "保留" } }'
        $bytes = [Text.UTF8Encoding]::new($false).GetBytes($lua)

        $document = Get-LuaLocalizationDocument -Bytes $bytes -DisplayPath '<large-heartbeat>' `
            -SourceId 'large-heartbeat' -HeartbeatAction $heartbeat

        ($document -is [Collections.IDictionary]) | Should -BeTrue
        @($document.units).Count | Should -Be 1
        $counter.Value | Should -BeGreaterThan 4
        # One comment delimiter heartbeat cannot satisfy this on its own.
        $tokenizerCounter.Value | Should -BeGreaterThan 1
    }

    # Scenario: The staging file changes after its physical-path check and first byte read.
    # Purpose: Parse only the verified byte snapshot so generation has no second path-based TOCTOU read.
    It 'UnitT27_ParsesTheVerifiedNewByteSnapshot' {
        $generator = Get-Content -LiteralPath (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') -Raw
        $applier = Get-Content -LiteralPath (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -Raw

        $generator | Should -Match 'Get-LuaLocalizationDocument\s+-Bytes\s+\$newBytes\s+-DisplayPath\s+\$newPath'
        $generator | Should -Not -Match 'Get-LuaLocalizationDocument\s+-Path\s+\$newPath'
        $applier | Should -Match '(?s)\$currentBytes = Read-FileBytesWithHeartbeat -Path \$stagedPath.*\$currentSha = Get-Sha256Bytes -Bytes \$currentBytes.*\$originalBytes = \$currentBytes'
        $applier | Should -Match '(?s)\$originalBytes = Read-FileBytesWithHeartbeat -Path \$rawNewFull.*Get-Sha256Bytes -Bytes \$originalBytes.*Get-LuaLocalizationDocument -Bytes \$originalBytes'
        $applier | Should -Not -Match 'Get-LuaLocalizationDocument\s+-Path\s+\$(stagedPath|rawNewFull)'
    }

    # Scenario: A literal locale list and an invoked translation generator populate a returned accumulator.
    # Purpose: Pair a flattened output key with the original UTF-8 translations and exclude unrelated inputs.
    It 'UnitT28_ResolvesPositionalGeneratorOutputKeysAndByteSpans' {
        Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
        $lua = Get-TestPositionalGeneratorLua
        $bytes = [Text.Encoding]::UTF8.GetBytes($lua)
        $document = Get-LuaLocalizationDocument -Bytes $bytes -SourceId 'generated'

        @($document.units).Count | Should -Be 2
        $direct = $document.units | Where-Object key -CEQ 'pre_direct-key'
        $direct.containerPath | Should -BeExactly '$'
        $direct.sourceExpression.raw | Should -BeExactly '"English"'
        $span = $direct.zhTwExpression
        [Text.Encoding]::UTF8.GetString($bytes, $span.startByte, $span.lengthByte) | Should -BeExactly '"繁體"'
        ($document.units | Where-Object key -CEQ 'pre_short').blockedReason | Should -BeExactly 'generated_locale_length_mismatch'
    }

    # Scenario: A local binding shadows one Lua primitive required by the positional helper.
    # Purpose: Block a helper whose source body matches but whose runtime key generation cannot be proven.
    foreach ($testCase in @(
        @{ Primitive = 'pairs'; Prelude = 'local pairs = function() return next, {} end' }
        @{ Primitive = 'type'; Prelude = 'local type = function() return "string" end' }
    )) {
        $testCaseNumber++
        It "UnitT${testCaseNumber}_BlocksPositionalGeneratorWithShadowedPrimitive: $($testCase.Primitive)" -ForEach @($testCase) {
            Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
            $lua = $Prelude + [Environment]::NewLine + (Get-TestPositionalGeneratorLua)
            $document = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($lua)) -SourceId 'generated'

            @($document.units | Where-Object { -not $_.blockedReason }).Count | Should -Be 0
            @($document.units | Where-Object blockedReason -CEQ 'generated_helper_binding_unproven').Count | Should -BeGreaterThan 0
        }
    }

    # Scenario: A finite numeric loop writes a shared localization table with a literal format.
    # Purpose: Give every real output key a stable identity while retaining the shared physical byte range.
    It 'UnitT900_ExpandsFiniteFormattedAccumulatorKeys' {
        Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
        $lua = @'
local output = {}
local unrelated = {}
for i = 1,4 do
    unrelated[string.format("ignore_%s",i)] = { en = "Ignored" }
end
for i = 1,4 do
    output[string.format("slot_%s",i)] = {
        en = "Slot: "..tostring(i),
        ["zh-tw"] = "欄位："..tostring(i),
    }
end
return output
'@
        $document = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($lua)) -SourceId 'generated'

        ($document.units.key -join ',') | Should -BeExactly 'slot_1,slot_2,slot_3,slot_4'
        @($document.units.tableCloseByte | Sort-Object -Unique).Count | Should -Be 1
        @($document.units | Where-Object blockedReason).Count | Should -Be 0
    }

    # Scenario: A finite generated-key loop projects one physical template table to multiple output keys.
    # Purpose: Keep a shared template source gap unkeyed instead of exposing or colliding on the internal template path.
    It 'UnitT29_LeavesSharedTemplateSourceGapPathsUnkeyed' {
        Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
        $lua = 'local output={}; for i=1,2 do output[string.format("group_%s",i)]={en="G",["zh-tw"]="群",metadata=f()} end; return output'

        $document = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($lua)) -SourceId 'generated'
        $sourceGaps = @($document.sourceInventory.unprovenFields | Where-Object reason -CEQ 'unproven_source_field')

        $sourceGaps.Count | Should -Be 1
        $sourceGaps[0].key | Should -BeExactly 'metadata'
        $sourceGaps[0].keyPath | Should -Be $null
    }

    # Scenario: Direct assignments and finite literal helper calls extend a returned localization table.
    # Purpose: Protect their real output keys and surface a runtime-only generator as blocked evidence.
    It 'UnitT901_ResolvesLiteralAssignmentsAndFunctionTemplates' {
        Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
        $lua = @'
local output = { original = { en = "Original" } }
local function label(target, suffix)
    target["font_"..suffix] = { en = "Font", ["zh-tw"] = "字體" }
end
label(output, "light")
label(output, "regular")
output.warning = { en = "Warning", ["zh-tw"] = "警告" }
output["more-warning"] = { en = "More", ["zh-tw"] = "更多" }
for _, color in ipairs(Color.list) do
    output[color] = { en = color }
end
return output
'@
        $document = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($lua)) -SourceId 'generated'

        $keys = @($document.units | Where-Object { -not $_.blockedReason } | ForEach-Object { $_.key })
        $keys -join ',' | Should -BeExactly 'original,font_light,font_regular,warning,more-warning'
        @($document.units | Where-Object blockedReason).Count | Should -Be 1
        ($document.units | Where-Object blockedReason).blockedReason | Should -BeExactly 'unsupported_generated_localization_key'
    }


    # Scenario: Several emitted keys share the same physical Lua table or use positional languages.
    # Purpose: Admit a byte-identical preserved expression and prevent unsafe edits through the current applier.
    It 'UnitT902_BlocksEditsToSharedOrPositionalLanguageFields' {
        Import-Module (Join-Path $scriptRoot 'LocalizationWorksetContract.psm1') -Force
        $ordinary = [ordered]@{ key = 'slot_1' }
        $positional = [ordered]@{ key = 'position'; positionalLocale = $true }
        Get-LocalizationWorksetWriteBlockReason -Action 'NONE' -NewUnit $ordinary -SharedNewTable | Should -BeNullOrEmpty
        Get-LocalizationWorksetWriteBlockReason -Action 'AI_REQUIRED' -NewUnit $ordinary -SharedNewTable |
            Should -BeExactly 'generated_shared_translation_span_requires_review'
        Get-LocalizationWorksetWriteBlockReason -Action 'RESTORE_OLD_ZH_TW' -NewUnit $positional |
            Should -BeExactly 'generated_positional_locale_requires_review'

        $oldShared = [ordered]@{ sourceExpression = @{raw = '"Slot" .. text and label'}; zhTwExpression = @{raw = '"欄位" .. text and label'} }
        $newShared = [ordered]@{ sourceExpression = @{raw = '"Slot" .. textandlabel'}; zhTwExpression = @{raw = '"欄位" .. textandlabel'} }
        Get-LocalizationWorksetWriteBlockReason -Action 'NONE' -OldUnit $oldShared -NewUnit $newShared -SharedNewTable |
            Should -BeExactly 'generated_shared_translation_span_requires_review'
    }

    # Scenario: Two literal pairs outputs share one source table and restore OLD zh-tw.
    # Purpose: Admit the restore only as one consistent write to the shared zh-tw field.
    It 'UnitT7490_SharedLiteralRestore: <Case>' -ForEach @(
        @{ Case = 'positive'; Mutate = ''; Ok = $true }
        @{ Case = 'old unit blocked'; Mutate = 'oldBlocked'; Ok = $false }
        @{ Case = 'new unit blocked'; Mutate = 'newBlocked'; Ok = $false }
        @{ Case = 'old zh-tw missing'; Mutate = 'oldZhMissing'; Ok = $false }
        @{ Case = 'new zh-tw missing'; Mutate = 'newZhMissing'; Ok = $false }
        @{ Case = 'binding kind'; Mutate = 'kind'; Ok = $false }
        @{ Case = 'binding changed'; Mutate = 'binding'; Ok = $false }
        @{ Case = 'source changed'; Mutate = 'source'; Ok = $false }
        @{ Case = 'field before table'; Mutate = 'fieldBefore'; Ok = $false }
        @{ Case = 'field after table'; Mutate = 'fieldAfter'; Ok = $false }
        @{ Case = 'old zh-tw not a plain literal'; Mutate = 'concat'; Ok = $false }
    ) {
        Import-Module (Join-Path $scriptRoot 'LocalizationWorksetContract.psm1') -Force
        $old = [ordered]@{ blockedReason = $null; sourceExpression = @{ raw = '"Stimm"' }; zhTwExpression = @{ raw = '"興奮劑"' }
            generatedBinding = [ordered]@{ kind = 'literal-pairs-loop'; prefix = 'p_'; sourceKey = 'stimm' } }
        $new = [ordered]@{ blockedReason = $null; sourceExpression = @{ raw = '"Stimm"' }; tableOpenByte = 100; tableCloseByte = 200
            zhTwExpression = @{ raw = '"刺激劑"'; startByte = 150; lengthByte = 11; fieldStartByte = 140; fieldLengthByte = 21 }
            generatedBinding = [ordered]@{ kind = 'literal-pairs-loop'; prefix = 'p_'; sourceKey = 'stimm' } }
        switch ($Mutate) {
            'oldBlocked' { $old.blockedReason = 'x' }
            'newBlocked' { $new.blockedReason = 'x' }
            'oldZhMissing' { $old.zhTwExpression = $null }
            'newZhMissing' { $new.zhTwExpression = $null }
            'kind' { $new.generatedBinding = [ordered]@{ kind = 'literal-list-loop'; prefix = 'p_'; sourceKey = 'stimm' }; $old.generatedBinding = $new.generatedBinding }
            'binding' { $new.generatedBinding = [ordered]@{ kind = 'literal-pairs-loop'; prefix = 'q_'; sourceKey = 'stimm' } }
            'source' { $old.sourceExpression = @{ raw = '"Stimms"' } }
            'fieldBefore' { $new.zhTwExpression.fieldStartByte = 100 }
            'fieldAfter' { $new.zhTwExpression.fieldLengthByte = 61 }
            'concat' { $old.zhTwExpression = @{ raw = '"興奮" .. "劑"' } }
        }

        Test-LocalizationWorksetSharedLiteralRestore $old $new | Should -Be $Ok
        $reason = Get-LocalizationWorksetWriteBlockReason -Action 'RESTORE_OLD_ZH_TW' -OldUnit $old -NewUnit $new -SharedNewTable
        if ($Ok) { $reason | Should -BeNullOrEmpty } else { $reason | Should -Not -BeNullOrEmpty }
    }

    # Scenario: Every output of a shared table is checked as one group.
    # Purpose: Block the group unless all outputs restore the same OLD literal into the same field.
    It 'UnitT7491_SharedLiteralRestoreGroup: <Case>' -ForEach @(
        @{ Case = 'positive'; Mutate = ''; Ok = $true }
        @{ Case = 'sibling not restored'; Mutate = 'action'; Ok = $false }
        @{ Case = 'sibling has a different OLD zh-tw'; Mutate = 'raw'; Ok = $false }
        @{ Case = 'sibling reads another field'; Mutate = 'field'; Ok = $false }
        @{ Case = 'sibling missing from review'; Mutate = 'missing'; Ok = $false }
        @{ Case = 'sibling fails the unit proof'; Mutate = 'proof'; Ok = $false }
        @{ Case = 'single output table'; Mutate = 'single'; Ok = $true }
        @{ Case = 'sibling not restored with an equal count'; Mutate = 'actionPadded'; Ok = $false }
        @{ Case = 'extra review entry outside the parsed table'; Mutate = 'extra'; Ok = $false }
        @{ Case = 'sibling fails the unit proof with an equal count'; Mutate = 'proofPadded'; Ok = $false }
    ) {
        Import-Module (Join-Path $scriptRoot 'LocalizationWorksetContract.psm1') -Force
        $make = {
            param([string] $Id, [string] $Prefix)
            $binding = [ordered]@{ kind = 'literal-pairs-loop'; prefix = $Prefix; sourceKey = 'stimm' }
            $new = [ordered]@{ unitId = $Id; blockedReason = $null; sourceExpression = @{ raw = '"Stimm"' }; tableOpenByte = 100; tableCloseByte = 200
                zhTwExpression = @{ raw = '"刺激劑"'; startByte = 150; lengthByte = 11; fieldStartByte = 140; fieldLengthByte = 21 }; generatedBinding = $binding }
            $old = [ordered]@{ blockedReason = $null; sourceExpression = @{ raw = '"Stimm"' }; zhTwExpression = @{ raw = '"興奮劑"' }; generatedBinding = $binding }
            [ordered]@{ unitId = $Id; action = 'RESTORE_OLD_ZH_TW'; old = $old; new = $new }
        }
        $a = & $make 'a' 'p_'
        $b = & $make 'b' 't_'
        $other = [ordered]@{ unitId = 'c'; tableOpenByte = 300 }
        $parsed = @($a.new, $b.new, $other)
        $reviewed = @($a, $b)
        switch ($Mutate) {
            'action' { $b.action = 'NONE' }
            'raw' { $b.old.zhTwExpression = @{ raw = '"其他"' } }
            'field' { $b.new.zhTwExpression = @{ raw = '"刺激劑"'; startByte = 170; lengthByte = 11; fieldStartByte = 160; fieldLengthByte = 21 } }
            'missing' { $reviewed = @($a) }
            'proof' { $b.old.sourceExpression = @{ raw = '"Other"' } }
            'single' { $parsed = @($a.new, $other); $reviewed = @($a) }
            'actionPadded' { $b.action = 'NONE'; $reviewed = @($a, $b, (& $make 'd' 'd_')) }
            'extra' { $reviewed = @($a, $b, (& $make 'd' 'd_')) }
            'proofPadded' { $b.old.sourceExpression = @{ raw = '"Other"' }; $reviewed = @($a, $b, (& $make 'd' 'd_')) }
        }

        $violations = Get-LocalizationWorksetSharedLiteralRestoreViolations -ParsedUnits $parsed -ReviewedUnits $reviewed
        if ($Ok) {
            $violations.Count | Should -Be 0
            { Assert-LocalizationWorksetSharedRestorationCoverage -ParsedUnits $parsed -ReviewedUnits $reviewed } | Should -Not -Throw
        }
        else {
            # Every restoring member of the inconsistent group is blocked.
            foreach ($entry in @($reviewed | Where-Object { [string]$_.action -ceq 'RESTORE_OLD_ZH_TW' -and (Test-LocalizationWorksetSharedLiteralRestore $_.old $_.new) })) {
                $violations.Contains([string]$entry.unitId) | Should -BeTrue
            }
            $violations.Contains('a') | Should -BeTrue
            { Assert-LocalizationWorksetSharedRestorationCoverage -ParsedUnits $parsed -ReviewedUnits $reviewed } | Should -Throw '*Shared literal*'
        }
    }

    # Scenario: A zh-tw sidecar returns literal values in groups passed to the proven generator.
    # Purpose: Resolve the sidecar's keys using the loader prefixes and reject ambiguous or dynamic values.
    It 'UnitT903_ReadsOnlyLiteralZhTwSidecarValues' {
        Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
        $valid = 'return { talents = { ["some-talent"] = "原文" }, notable = { example = "重點" } }'
        $ambiguous = 'return { talents = { duplicate = "舊", duplicate = get_value() } }'

        $document = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($valid)) -SourceId 'sidecar' -ZhTwSidecar
        $document.blockedReason | Should -BeNullOrEmpty
        $document.values['def_some-talent'] | Should -BeExactly '原文'
        $document.values['highlight_example'] | Should -BeExactly '重點'
        $unproven = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($ambiguous)) -SourceId 'sidecar' -ZhTwSidecar
        $unproven.blockedReason | Should -BeExactly 'generated_sidecar_structure_unproven'
    }

    # Scenario: A literal assignment overrides an existing key with a table without any recognized language field.
    # Purpose: Keep the old translation visible as blocked evidence when a later write could remove it.
    It 'UnitT904_BlocksKnownKeysWithUnprovenReplacementTables' {
        Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
        $lua = 'local output = { key = { en = "Old", ["zh-tw"] = "舊" } } output["key"] = { unknown = "Unknown" } return output'
        $document = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($lua)) -SourceId 'generated'

        @($document.units | Where-Object blockedReason).Count | Should -Be 2
        $document.units[0].blockedReason | Should -BeExactly 'duplicate_generated_localization_key'
        $document.units[1].blockedReason | Should -BeExactly 'generated_output_language_fields_unproven'
    }

    # Scenario: A bracket assignment rebinds the string formatter before the numeric generator runs.
    # Purpose: Require proof of the formatter before expanding any generated key.
    It 'UnitT905_BlocksFormattedKeysWhenTheFormatterMayBeRebound' {
        Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
        $lua = @'
local output = {}
string["format"] = replacement
for i = 1,4 do
    output[string.format("slot_%s",i)] = { en = "Slot", ["zh-tw"] = "欄位" }
end
return output
'@
        $document = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($lua)) -SourceId 'generated'

        @($document.units).Count | Should -Be 1
        $document.units[0].blockedReason | Should -BeExactly 'unsupported_generated_localization_key'
    }

    # Scenario: A helper and its call change together to keep the same key while changing the bound translation value.
    # Purpose: Require evidence of the effective binding before preserving a generated expression.
    It 'UnitT906_BlocksChangedBindingsForTheSameGeneratedKey' {
        Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
        Import-Module (Join-Path $scriptRoot 'LocalizationWorksetContract.psm1') -Force
        $lua = @'
local output = {}
local function label(target, part)
    target["slot_"..part] = { en = "Slot: "..part, ["zh-tw"] = "欄位："..part }
end
label(output, "2")
return output
'@
        $old = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($lua)) -SourceId 'generated'
        $newLua = $lua.Replace('"slot_"', '"slot_2"').Replace('label(output, "2")', 'label(output, "")')
        $new = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($newLua)) -SourceId 'generated'

        $old.units[0].key | Should -BeExactly 'slot_2'
        $new.units[0].key | Should -BeExactly 'slot_2'
        $old.units[0].zhTwExpression.raw | Should -BeExactly $new.units[0].zhTwExpression.raw
        Get-LocalizationWorksetWriteBlockReason -Action 'NONE' -OldUnit $old.units[0] -NewUnit $new.units[0] |
            Should -BeExactly 'generated_binding_changed_requires_review'
    }

    # Scenario: A chunk can return before later assignments populate the named localization accumulator.
    # Purpose: Keep assignments with unproven execution from being represented as actual emitted localization keys.
    It 'UnitT907_BlocksGeneratedOutputAfterAnEarlyReturn' {
        Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
        $lua = 'local output = {} if true then return output end output.slot = { en = "Never", ["zh-tw"] = "不會出現" } return output'
        $document = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($lua)) -SourceId 'generated'

        @($document.units | Where-Object key -CEQ 'slot').Count | Should -Be 0
        $document.units[0].blockedReason | Should -BeExactly 'generated_control_flow_unproven'
    }

    # Scenario: Other tables look like localization data or contain members named after the returned accumulator.
    # Purpose: Restrict output records to the actual returned table and accept its explicit deferred initialization.
    foreach ($testCase in @(
        @{ Scenario = 'unused localization-shaped table'; Lua = 'local output={}; local debug={unused={en="Debug"}}; output.live={en="Live"}; return output'; Key = 'live' }
        @{ Scenario = 'unrelated field with the same name'; Lua = 'local unrelated={output={}}; local output={actual={en="A"}}; unrelated.output.helper={en="irrelevant"}; return output'; Key = 'actual' }
        @{ Scenario = 'deferred initialization'; Lua = 'local output; output={}; output.actual={en="A"}; return output'; Key = 'actual' }
    )) {
        $testCaseNumber++
        It "UnitT${testCaseNumber}_ReadsOnlyTheReturnedNamedAccumulator: $($testCase.Scenario)" -ForEach @($testCase) {
            Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
            $document = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($Lua)) -SourceId 'generated'

            @($document.units).Count | Should -Be 1
            $document.units[0].key | Should -BeExactly $Key
            $document.units[0].blockedReason | Should -BeNullOrEmpty
        }
    }

    # Scenario: The returned accumulator is named like a local variable of the recognized positional helper.
    # Purpose: Refuse a token-matching helper that writes through a shadowed binding.
    It 'UnitT908_BlocksPositionalHelperWithAShadowedAccumulator' {
        Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
        $lua = (Get-TestPositionalGeneratorLua).Replace('output', 'prefix')
        $document = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($lua)) -SourceId 'generated'

        @($document.units | Where-Object { -not $_.blockedReason }).Count | Should -Be 0
        @($document.units | Where-Object blockedReason -CEQ 'generated_helper_binding_unproven').Count | Should -BeGreaterThan 0
    }

    # Scenario: A goto can bypass an assignment before the named accumulator is returned.
    # Purpose: Block named generators in chunks with control transfers the scanner cannot prove.
    It 'UnitT909_BlocksGeneratedOutputWhenGotoCanSkipIt' {
        Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
        $lua = 'local output={}; goto finish; output.foo={en="English",["zh-tw"]="繁體"}; ::finish:: return output'
        $document = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($lua)) -SourceId 'generated'

        @($document.units | Where-Object key -CEQ 'foo').Count | Should -Be 0
        $document.units[0].blockedReason | Should -BeExactly 'generated_control_flow_unproven'
    }

    # Scenario: An escaped binary value and a UTF-8 string collide under the scanner's legacy key display.
    # Purpose: Preserve type-safe sidecar evidence without changing existing binary key identities.
    It 'UnitT910_DoesNotTreatBinaryValuesAsSidecarText' {
        Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
        $binary = 'return { talents = { sample = "\xff" } }'
        $text = 'return { talents = { sample = "@bytes:ff" } }'
        $binaryDoc = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($binary)) -SourceId 'sidecar' -ZhTwSidecar
        $textDoc = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($text)) -SourceId 'sidecar' -ZhTwSidecar

        $binaryDoc.blockedReason | Should -BeExactly 'generated_sidecar_literal_value_unproven'
        $textDoc.values['def_sample'] | Should -BeExactly '@bytes:ff'
        $main = (Get-TestPositionalGeneratorLua).Replace('"繁體"', '"\xff"')
        $mainDoc = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($main)) -SourceId 'generated'
        ($mainDoc.units | Where-Object key -CEQ 'pre_direct-key').blockedReason | Should -BeExactly 'generated_positional_literal_value_unproven'
    }

    # Scenario: Two literal groups share an upstream two-language list and receive approved Traditional Chinese.
    # Purpose: Workset application must append the language and every row together, with independent receipt verification.
    It 'InterT28_AppendsReviewedPositionalRowsAndVerifiesTheReceipt' {
        $repository = Join-Path $TestDrive 'positional-writeback'
        $oldMod = Join-Path $repository 'mods/PositionMod'
        $run = Join-Path $repository 'runs/positional'
        $staging = Join-Path $run 'staging/localization-workset-input/PositionMod'
        $artifacts = Join-Path $run 'review-artifacts'
        New-Item -ItemType Directory -Path $oldMod, $staging, $artifacts -Force | Out-Null
        & git -C $repository init --quiet
        & git -C $repository config user.name 'Workset Fixture'
        & git -C $repository config user.email 'workset-fixture@example.invalid'
        & git -C $repository config core.autocrlf false
        $main = (Get-TestPositionalGeneratorLua).Replace('{"zh-cn", "en", "zh-tw"}', '{"en", "zh-cn"}').
            Replace('{"简体", "English", "繁體"}', '{"English %s", "简体 %s",}').
            Replace('short = {"短", "Short"}', 'short = {"Short", "短"}').
            Replace('return output', ('local second = { next_row = {"Next", "下一个"} }' + [char]10 +
                'generate_translation(second, "other_", nil, locale_order)' + [char]10 + 'return output'))
        $loop = 'for i = 1,2 do output[string.format("slot_%s",i)] = {en = "Slot: "..tostring(i),["zh-cn"] = "槽位："..tostring(i),} end'
        $main = $main.Replace('return output', $loop + [char]10 + 'return output')
        $old = $main.Replace('{"en", "zh-cn"}', '{"en", "zh-cn", "zh-tw"}').
            Replace('{"English %s", "简体 %s",}', '{"English %s", "旧简体 %s", "舊字 %s",}').
            Replace('{"Short", "短"}', '{"Short", "短", ''短''}').
            Replace('{"Next", "下一个"}', '{"Old Next", "下一个", "下一個"}').
            Replace('["zh-cn"] = "槽位："..tostring(i),', '["zh-cn"] = "槽位："..tostring(i),["zh-tw"] = "欄位："..tostring(i),')
        $oldFile = Join-Path $oldMod 'PositionMod_localization.lua'
        $newFile = Join-Path $staging 'PositionMod_localization.lua'
        $rawArtifact = Join-Path $artifacts 'new.lua'
        $mergedArtifact = Join-Path $artifacts 'merged.lua'
        $worksetPath = Join-Path $artifacts 'localization-workset.json'
        [IO.File]::WriteAllText($oldFile, $old, [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText($newFile, $main, [Text.UTF8Encoding]::new($false))
        Copy-Item -LiteralPath $newFile -Destination $rawArtifact
        Add-TestTranslationRules -RepositoryRoot $repository
        & git -C $repository add --all
        & git -C $repository commit -m fixture --quiet
        $LASTEXITCODE | Should -Be 0
        $base = (& git -C $repository rev-parse HEAD).Trim()
        $generator = Join-Path $scriptRoot 'New-LocalizationWorkset.ps1'
        $defaultPath = Join-Path $repository 'runs/default/review-artifacts/localization-workset.json'
        $null = & $generator -RepositoryRoot $repository -BaseOid $base -ModRelativePath 'mods/PositionMod' `
            -StagingModPath $staging -OutputPath $defaultPath -PassThru
        $default = Get-Content -LiteralPath $defaultPath -Raw | ConvertFrom-Json -AsHashtable
        @($default.units | Where-Object key -CEQ 'pre_direct-key')[0].action | Should -BeExactly 'RESTORE_OLD_ZH_TW'
        $result = & $generator -RepositoryRoot $repository -BaseOid $base `
            -ModRelativePath 'mods/PositionMod' -StagingModPath $staging -OutputPath $worksetPath -ReviewPositionalLabelChanges -PassThru
        $result.status | Should -BeExactly 'ready'
        $workset = Get-Content -LiteralPath $worksetPath -Raw | ConvertFrom-Json -AsHashtable
        $targets = [ordered]@{'pre_direct-key'='"新詞 %s"'; pre_short='''短'''; other_next_row='"下一個"'}
        @($workset.units).Count | Should -Be 5
        @($workset.units | Where-Object action -CEQ 'RESTORE_OLD_ZH_TW').Count | Should -Be 3
        foreach ($unit in @($workset.units | Where-Object action -CEQ 'AI_REQUIRED')) {
            $unit.action | Should -BeExactly 'AI_REQUIRED'
            $unit.reviewStatus = 'approved'
            $unit.suggestedZhTwExpression = $targets[$unit.key]
        }
        $partial = @($workset.units | Where-Object key -CEQ 'other_next_row')[0]
        $partial.reviewStatus = 'preserved'
        $partial.suggestedZhTwExpression = $null
        $workset | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $worksetPath
        { & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $worksetPath -PassThru } |
            Should -Throw '*every row*'
        (Get-FileHash -LiteralPath $newFile).Hash | Should -BeExactly (Get-FileHash -LiteralPath $rawArtifact).Hash
        $partial.reviewStatus = 'approved'
        $partial.suggestedZhTwExpression = $targets[$partial.key]
        $formatted = @($workset.units | Where-Object key -CEQ 'pre_direct-key')[0]
        $formatted.suggestedZhTwExpression = '"新詞"'
        $workset | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $worksetPath
        { & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $worksetPath -PassThru } |
            Should -Throw '*token or format structure*'
        (Get-FileHash -LiteralPath $newFile).Hash | Should -BeExactly (Get-FileHash -LiteralPath $rawArtifact).Hash
        $formatted.suggestedZhTwExpression = $targets[$formatted.key]
        $workset | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $worksetPath
        $applied = & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $worksetPath -PassThru
        $applied.editCount | Should -Be 5
        Copy-Item -LiteralPath $newFile -Destination $mergedArtifact
        $receipt = & (Join-Path $scriptRoot 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $worksetPath `
            -NewPath $rawArtifact -MergedPath $mergedArtifact -RepositoryRoot $repository -ExpectedBaseOid $base `
            -ExpectedModRelativePath 'mods/PositionMod' -PassThru
        $receipt.result | Should -BeExactly 'passed'
        Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
        $doc = Get-LuaLocalizationDocument -Path $newFile -SourceId 'position'
        foreach ($unit in $doc.units) {
            $expected = if ($targets.Contains([string]$unit.key)) { $targets[$unit.key] } else { '"欄位："..tostring(i)' }
            $unit.zhTwExpression.raw | Should -BeExactly $expected
        }
    }



    foreach ($testCase in @(
        @{ Case = 'changed'; OldLiteral = '"旧简体"'; Action = 'AI_REQUIRED'; Reason = $null }
        @{ Case = 'unchanged'; OldLiteral = '"简体"'; Action = 'RESTORE_OLD_ZH_TW'; Reason = $null }
        @{ Case = 'unproven'; OldLiteral = '"\xff"'; Action = 'BLOCKED'; Reason = 'generated_positional_zh_cn_value_unproven' }
    )) {
        $testCaseNumber++
        It "InterT${testCaseNumber}_ReviewsSimplifiedChineseIndependentlyOfPositionalWriteOrder: $($testCase.Case)" -ForEach @($testCase) {
            # Given an old locale order of zh-cn, en, zh-tw and unchanged English in the new en, zh-cn order.
            $old = (Get-TestPositionalGeneratorLua).Replace('"简体", "English", "繁體"', "$OldLiteral, `"English`", `"繁體`"").
                Replace(', short = {"短", "Short"}', '')
            $new = $old.Replace('{"zh-cn", "en", "zh-tw"}', '{"en", "zh-cn"}').
                Replace("$OldLiteral, `"English`", `"繁體`"", '"English", "简体"')
            $fixture = New-TestWorksetFixture -OldLua $old -NewLua $new

            # When the workset is generated with Simplified Chinese review enabled.
            $result = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -ReviewPositionalLabelChanges -PassThru
            $workset = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            $unit = @($workset.units | Where-Object key -CEQ 'pre_direct-key')[0]

            # Then the old zh-tw can be restored only with proven equivalent Simplified Chinese.
            $unit.action | Should -BeExactly $Action
            if ($Action -ceq 'BLOCKED') {
                $unit.blockedReason | Should -BeExactly $Reason
                $result.status | Should -BeExactly 'blocked'
                { & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath -PassThru } |
                    Should -Throw '*Blocked localization workset*'
            }
            else {
                $unit.blockedReason | Should -BeNullOrEmpty
                $result.status | Should -BeExactly 'ready'
                if ($Action -ceq 'AI_REQUIRED') {
                    $unit.reviewStatus = 'approved'
                    $unit.suggestedZhTwExpression = '"新繁體"'
                    $workset | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $fixture.OutputPath
                }
                $newPath = Join-Path $fixture.StagingModPath 'Example_localization.lua'
                $rawPath = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
                Copy-Item -LiteralPath $newPath -Destination $rawPath
                $applied = & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath -PassThru
                $applied.editCount | Should -Be 2
                $receipt = & (Join-Path $scriptRoot 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $fixture.OutputPath `
                    -NewPath $rawPath -MergedPath $newPath -RepositoryRoot $fixture.RepositoryRoot -ExpectedBaseOid $fixture.BaseOid `
                    -ExpectedModRelativePath $fixture.ModRelativePath -PassThru
                $receipt.result | Should -BeExactly 'passed'
            }
        }
    }

    It 'InterT911_BlocksDescendantTranslationsOverwrittenByALaterRootAssignment' {
        # Given a localized descendant and a sibling root whose key starts with the same text.
        $old = @'
local output = {
    feature = { label = { en = "Label", ["zh-tw"] = "標籤" } },
    features = { label = { en = "Other", ["zh-tw"] = "其他" } }
}
return output
'@
        $new = $old.Replace('return output', 'output.feature = { en = "Feature", ["zh-tw"] = "功能" }' + "`nreturn output")
        $fixture = New-TestWorksetFixture -OldLua $old -NewLua $new

        # When the workset compares the returned accumulator before and after the overwrite.
        $result = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -PassThru
        $workset = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $descendant = @($workset.units | Where-Object { $_.containerPath -ceq '$.feature' -and $_.key -ceq 'label' })[0]

        # Then the stale descendant blocks application and the unrelated sibling stays unchanged.
        $descendant.action | Should -BeExactly 'BLOCKED'
        $descendant.blockedReason | Should -BeExactly 'generated_root_assignment_overwrites_descendant'
        ($workset.units | Where-Object containerPath -CEQ '$.features').action | Should -BeExactly 'NONE'
        $result.status | Should -BeExactly 'blocked'
        { & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath -PassThru } |
            Should -Throw '*Blocked localization workset*'

        # A workset from the previous scanner still has a valid hash for its stale NONE decision.
        $descendant.changeType = 'unchanged'
        $descendant.action = 'NONE'
        $descendant.blockedReason = $null
        $descendant.new.blockedReason = $null
        $workset.counts.blocked--
        $workset.counts.unchanged++
        $workset.status = 'ready'
        $workset.immutableContractSha256 = Get-TestImmutableWorksetContractSha256 -Workset $workset
        $workset | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $fixture.OutputPath
        { & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath -PassThru } |
            Should -Throw '*generated_root_assignment_overwrites_descendant*'
        [IO.File]::ReadAllText((Join-Path $fixture.StagingModPath 'Example_localization.lua')) | Should -BeExactly $new
    }

    # Scenario: A canonical MOD directory contains an internal double dot that is part of its legal single-directory name.
    # Purpose: Reject traversal path components without excluding safe identities already accepted by acquisition and claim.
    It 'InterT29_AcceptsInternalDoubleDotsInASafeModDirectoryName' {
        $repository = Join-Path $TestDrive 'double-dot-workset-repository'
        $oldModRoot = Join-Path $repository 'mods/Foo..Bar'
        New-Item -ItemType Directory -Path $oldModRoot -Force | Out-Null
        & git -C $repository init --quiet
        & git -C $repository config core.longpaths true
        if ($LASTEXITCODE -ne 0) { throw 'Failed to enable long paths for the localization Git fixture.' }
        & git -C $repository config user.name 'Double Dot Workset Test'
        & git -C $repository config user.email 'double-dot-workset@example.invalid'
        $localization = 'return { key = { en = "Stable", ["zh-tw"] = "穩定" } }'
        $oldPath = Join-Path $oldModRoot 'Foo..Bar_localization.lua'
        [IO.File]::WriteAllText($oldPath, $localization, [Text.UTF8Encoding]::new($false))
        & git -C $repository add mods/Foo..Bar/Foo..Bar_localization.lua
        Add-TestTranslationRules -RepositoryRoot $repository
        & git -C $repository commit --quiet -m 'base localization'
        $baseOid = (& git -C $repository rev-parse HEAD).Trim()

        $staging = Join-Path $TestDrive 'double-dot-staging/Foo..Bar'
        New-Item -ItemType Directory -Path $staging -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $staging 'Foo..Bar_localization.lua'), $localization, [Text.UTF8Encoding]::new($false))
        $outputPath = Join-Path $repository 'AI Auto Update/In Progress/double-dot/review-artifacts/localization-workset.json'

        $result = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') `
            -RepositoryRoot $repository -BaseOid $baseOid -ModRelativePath 'mods/Foo..Bar' `
            -StagingModPath $staging -OutputPath $outputPath -SourceId 'foo-double-dot-bar' -PassThru

        $result.result | Should -Be 'passed'
        $result.status | Should -Be 'ready'
        Test-Path -LiteralPath $outputPath -PathType Leaf | Should -Be $true
        { & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') `
                -RepositoryRoot $repository -BaseOid $baseOid -ModRelativePath 'mods/../Escape' `
                -StagingModPath $staging -OutputPath (Join-Path $repository 'AI Auto Update/In Progress/traversal/review-artifacts/localization-workset.json') `
                -SourceId 'escape' -PassThru } | Should -Throw '*ModRelativePath is invalid*'
    }

    # Scenario: One localization table contains two distinct Lua string keys whose only difference is letter casing.
    # Purpose: Preserve Lua's case-sensitive identity semantics through generation, apply, and independent receipt verification.
    It 'InterT29A_PreservesCaseDistinctLuaLocalizationUnitIdentities' {
        $repository = Join-Path $TestDrive 'case-distinct-workset-repository'
        $oldModRoot = Join-Path $repository 'mods/CaseMod'
        New-Item -ItemType Directory -Path $oldModRoot -Force | Out-Null
        & git -C $repository init --quiet
        & git -C $repository config core.longpaths true
        if ($LASTEXITCODE -ne 0) { throw 'Failed to enable long paths for the localization Git fixture.' }
        & git -C $repository config user.name 'Case Distinct Workset Test'
        & git -C $repository config user.email 'case-distinct-workset@example.invalid'
        $oldPath = Join-Path $oldModRoot 'CaseMod_localization.lua'
        @'
return {
    Label = { en = "Upper old", ["zh-tw"] = "大寫" },
    label = { en = "Lower stable", ["zh-tw"] = "小寫" }
}
'@ | Set-Content -LiteralPath $oldPath -NoNewline
        & git -C $repository add mods/CaseMod/CaseMod_localization.lua
        Add-TestTranslationRules -RepositoryRoot $repository
        & git -C $repository commit --quiet -m 'base localization'
        $baseOid = (& git -C $repository rev-parse HEAD).Trim()

        $runRoot = Join-Path $repository 'AI Auto Update/In Progress/case-distinct'
        $staging = Join-Path $runRoot 'staging/localization-workset-input/CaseMod'
        New-Item -ItemType Directory -Path $staging -Force | Out-Null
        $newPath = Join-Path $staging 'CaseMod_localization.lua'
        @'
return {
    Label = { en = "Upper new", ["zh-tw"] = "大寫" },
    label = { en = "Lower stable", ["zh-tw"] = "小寫" }
}
'@ | Set-Content -LiteralPath $newPath -NoNewline
        $rawNewPath = Join-Path $TestDrive 'case-distinct-raw-new.lua'
        [IO.File]::WriteAllBytes($rawNewPath, [IO.File]::ReadAllBytes($newPath))
        $outputPath = Join-Path $runRoot 'review-artifacts/localization-workset.json'

        $generation = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') `
            -RepositoryRoot $repository -BaseOid $baseOid -ModRelativePath 'mods/CaseMod' `
            -StagingModPath $staging -OutputPath $outputPath -SourceId 'case-mod' -PassThru
        $generation.result | Should -Be 'passed'
        $workset = Get-Content -LiteralPath $outputPath -Raw | ConvertFrom-Json
        @($workset.units).Count | Should -Be 2
        $upper = @($workset.units | Where-Object { $_.key -ceq 'Label' })[0]
        $lower = @($workset.units | Where-Object { $_.key -ceq 'label' })[0]
        $upper.occurrence | Should -Be 1
        $lower.occurrence | Should -Be 1
        $upper.unitId | Should -BeExactly 'case-mod :: $ :: Label :: 1'
        $lower.unitId | Should -BeExactly 'case-mod :: $ :: label :: 1'
        $upper.old.key | Should -BeExactly 'Label'
        $upper.changeType | Should -Be 'source_changed_translation_unchanged'
        $upper.action | Should -Be 'AI_REQUIRED'
        $lower.old.key | Should -BeExactly 'label'
        $lower.changeType | Should -Be 'unchanged'
        $upper.reviewStatus = 'approved'
        $upper.suggestedZhTwExpression = '"大寫新譯"'
        $workset | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $outputPath -NoNewline

        (& (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $outputPath -PassThru).result | Should -Be 'passed'
        (& (Join-Path $scriptRoot 'Test-LocalizationWorksetReceipt.ps1') `
                -WorksetPath $outputPath -NewPath $rawNewPath -MergedPath $newPath `
                -RepositoryRoot $repository -ExpectedBaseOid $baseOid -ExpectedModRelativePath 'mods/CaseMod' -PassThru).result |
            Should -Be 'passed'
    }

    # Scenario: Upstream changes include unchanged entries, zh-tw-only drift, changed English, a new key, and a deleted key.
    # Purpose: Build one deterministic workset from an immutable base OID and staging bytes with no AI classification step.
    It 'InterT30_ClassifiesACompleteLocalizationWorksetDeterministically' {
        $repository = Join-Path $TestDrive 'workset-repository'
        $oldModRoot = Join-Path $repository 'mods/ExampleMod'
        New-Item -ItemType Directory -Path $oldModRoot -Force | Out-Null
        & git -C $repository init --quiet
        & git -C $repository config core.longpaths true
        if ($LASTEXITCODE -ne 0) { throw 'Failed to enable long paths for the localization Git fixture.' }
        & git -C $repository config user.name 'Workset Test'
        & git -C $repository config user.email 'workset@example.invalid'
        $oldPath = Join-Path $oldModRoot 'ExampleMod_localization.lua'
        @'
return {
    unchanged = { en = "Same", ["zh-tw"] = "相同" },
    missing_both = { en = "Needs translation" },
    zh_only = { en = "Stable", ["zh-tw"] = "舊翻譯" },
    remove_upstream_zh = { en = "No old translation" },
    source_change = { en = "Old source", ["zh-tw"] = "原翻譯" },
    deleted = { en = "Deleted", ["zh-tw"] = "刪除" }
}
'@ | Set-Content -LiteralPath $oldPath -NoNewline
        & git -C $repository add mods/ExampleMod/ExampleMod_localization.lua
        Add-TestTranslationRules -RepositoryRoot $repository
        & git -C $repository commit --quiet -m 'base localization'
        $baseOid = (& git -C $repository rev-parse HEAD).Trim()

        $runRoot = Join-Path $repository 'AI Auto Update/In Progress/example-test'
        $glossaryPath = Join-Path $repository 'Referneces/Translation.md'
        $committedGlossaryHash = (Get-FileHash -LiteralPath $glossaryPath).Hash.ToLowerInvariant()
        'changed working tree glossary' | Set-Content -LiteralPath $glossaryPath
        $staging = Join-Path $runRoot 'staging/localization-workset-input/ExampleMod'
        New-Item -ItemType Directory -Path $staging -Force | Out-Null
        $newPath = Join-Path $staging 'ExampleMod_localization.lua'
        @'
return {
    unchanged = { en = "Same", ["zh-tw"] = "相同" },
    missing_both = { en = "Needs translation" },
    zh_only = { en = "Stable", ["zh-tw"] = "上游改動" },
    remove_upstream_zh = { en = "No old translation", ["zh-tw"] = "不應新增" },
    source_change = { en = "New source", ["zh-tw"] = "原翻譯" },
    new_key = { en = "New source" }
}
'@ | Set-Content -LiteralPath $newPath -NoNewline
        $outputPath = Join-Path $runRoot 'review-artifacts/localization-workset.json'

        $first = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') `
            -RepositoryRoot $repository `
            -BaseOid $baseOid `
            -ModRelativePath 'mods/ExampleMod' `
            -StagingModPath $staging `
            -OutputPath $outputPath `
            -SourceId 'example' `
            -PassThru
        $second = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') `
            -RepositoryRoot $repository `
            -BaseOid $baseOid `
            -ModRelativePath 'mods/ExampleMod' `
            -StagingModPath $staging `
            -OutputPath $outputPath `
            -SourceId 'example' `
            -PassThru

        $first.result | Should -Be 'passed'
        $first.sha256 | Should -Be $second.sha256
        $workset = Get-Content -LiteralPath $outputPath -Raw | ConvertFrom-Json
        $workset.workflowSchemaVersion | Should -Be 15
        $workset.generatorVersion | Should -Be 2
        $workset.translationBinding.mode | Should -BeExactly 'update'
        $workset.translationBinding.glossarySha256 | Should -BeExactly $committedGlossaryHash
        { & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') `
                -RepositoryRoot $repository -BaseOid $baseOid -ModRelativePath 'mods/ExampleMod' `
                -StagingModPath $staging -OutputPath $outputPath -SourceId 'example' -TranslationMode improve } |
            Should -Throw '*translation binding differs from the requested mode or model*'
        $workset.baseOid | Should -Be $baseOid
        @($workset.units).Count | Should -Be 7
        (@($workset.units | Where-Object key -eq 'unchanged')).changeType | Should -Be 'unchanged'
        (@($workset.units | Where-Object key -eq 'missing_both')).changeType | Should -Be 'missing_zh_tw'
        (@($workset.units | Where-Object key -eq 'missing_both')).action | Should -Be 'AI_REQUIRED'
        (@($workset.units | Where-Object key -eq 'zh_only')).changeType | Should -Be 'zh_tw_only_changed'
        (@($workset.units | Where-Object key -eq 'zh_only')).action | Should -Be 'RESTORE_OLD_ZH_TW'
        (@($workset.units | Where-Object key -eq 'remove_upstream_zh')).action | Should -Be 'RESTORE_OLD_ZH_TW'
        (@($workset.units | Where-Object key -eq 'source_change')).changeType | Should -Be 'source_changed_translation_unchanged'
        (@($workset.units | Where-Object key -eq 'source_change')).action | Should -Be 'AI_REQUIRED'
        (@($workset.units | Where-Object key -eq 'new_key')).changeType | Should -Be 'new_key'
        (@($workset.units | Where-Object key -eq 'deleted')).action | Should -Be 'ACCEPT_REMOVAL'

        $tamperedPath = Join-Path $repository 'AI Auto Update/In Progress/tampered-test/review-artifacts/localization-workset.json'
        New-Item -ItemType Directory -Path (Split-Path -Parent $tamperedPath) -Force | Out-Null
        Copy-Item -LiteralPath $outputPath -Destination $tamperedPath
        $tampered = Get-Content -LiteralPath $tamperedPath -Raw | ConvertFrom-Json
        (@($tampered.units | Where-Object key -eq 'source_change'))[0].action = 'NONE'
        $tampered | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $tamperedPath -NoNewline
        { & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $tamperedPath -PassThru } |
            Should -Throw '*immutable contract*'

        $nonAiTamperedPath = Join-Path $repository 'AI Auto Update/In Progress/non-ai-tampered/review-artifacts/localization-workset.json'
        New-Item -ItemType Directory -Path (Split-Path -Parent $nonAiTamperedPath) -Force | Out-Null
        Copy-Item -LiteralPath $outputPath -Destination $nonAiTamperedPath
        $nonAiTampered = Get-Content -LiteralPath $nonAiTamperedPath -Raw | ConvertFrom-Json
        (@($nonAiTampered.units | Where-Object key -eq 'unchanged'))[0].reviewStatus = 'approved'
        $nonAiTampered | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $nonAiTamperedPath -NoNewline
        { & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $nonAiTamperedPath -PassThru } |
            Should -Throw '*outside AI_REQUIRED*'

        # Scenario: Untrusted workset JSON supplies an array identity with a matching immutable contract.
        # Purpose: Preserve the diagnostic for all identity values while rejecting edits outside AI_REQUIRED.
        $arrayIdentityPath = Join-Path $repository 'AI Auto Update/In Progress/array-identity/review-artifacts/localization-workset.json'
        New-Item -ItemType Directory -Path (Split-Path -Parent $arrayIdentityPath) -Force | Out-Null
        $arrayIdentity = Get-Content -LiteralPath $outputPath -Raw | ConvertFrom-Json -AsHashtable
        $arrayIdentityUnit = @($arrayIdentity.units | Where-Object key -eq 'unchanged')[0]
        $arrayIdentityUnit.unitId = @('first', 'second')
        $arrayIdentityUnit.reviewStatus = 'approved'
        $arrayIdentity.immutableContractSha256 = Get-TestImmutableWorksetContractSha256 -Workset $arrayIdentity
        $arrayIdentity | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $arrayIdentityPath -NoNewline
        { & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $arrayIdentityPath -PassThru } |
            Should -Throw '*outside AI_REQUIRED: first second'

        $missingTarget = @($workset.units | Where-Object key -eq 'missing_both')[0]
        $missingTarget.reviewStatus = 'approved'
        $missingTarget.suggestedZhTwExpression = '"補譯"'
        $sourceChange = @($workset.units | Where-Object key -eq 'source_change')[0]
        $sourceChange.reviewStatus = 'approved'
        $sourceChange.suggestedZhTwExpression = '"新翻譯"'
        $newKey = @($workset.units | Where-Object key -eq 'new_key')[0]
        $newKey.reviewStatus = 'approved'
        $newKey.suggestedZhTwExpression = '"新增翻譯"'
        $approvedExpression = $newKey.suggestedZhTwExpression
        $newKey.suggestedZhTwExpression = '"新增" .. example.call("key")'
        $workset | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $outputPath -NoNewline
        { & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $outputPath -PassThru } |
            Should -Throw '*token structure*'
        $newKey.suggestedZhTwExpression = $approvedExpression
        $workset | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $outputPath -NoNewline

        $rawNewPath = Join-Path $repository 'AI Auto Update/In Progress/example-test/review-artifacts/new.lua'
        [IO.File]::WriteAllBytes($rawNewPath, [IO.File]::ReadAllBytes($newPath))
        $apply = & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $outputPath -PassThru
        $applyAgain = & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $outputPath -PassThru
        $generationAfterApply = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') `
            -RepositoryRoot $repository -BaseOid $baseOid -ModRelativePath 'mods/ExampleMod' `
            -StagingModPath $staging -OutputPath $outputPath -SourceId 'example' -PassThru
        $apply.result | Should -Be 'passed'
        $applyAgain.idempotent | Should -Be $true
        $generationAfterApply.status | Should -Be 'applied'
        $generationAfterApply.idempotent | Should -Be $true
        Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
        $applied = Get-LuaLocalizationDocument -Path $newPath -SourceId 'example'
        (@($applied.units | Where-Object key -eq 'unchanged')).zhTwExpression.raw | Should -Be '"相同"'
        (@($applied.units | Where-Object key -eq 'missing_both')).zhTwExpression.raw | Should -Be '"補譯"'
        (@($applied.units | Where-Object key -eq 'zh_only')).zhTwExpression.raw | Should -Be '"舊翻譯"'
        (@($applied.units | Where-Object key -eq 'remove_upstream_zh')).zhTwExpression | Should -BeNullOrEmpty
        (@($applied.units | Where-Object key -eq 'source_change')).sourceExpression.raw | Should -Be '"New source"'
        (@($applied.units | Where-Object key -eq 'source_change')).zhTwExpression.raw | Should -Be '"新翻譯"'
        (@($applied.units | Where-Object key -eq 'new_key')).zhTwExpression.raw | Should -Be '"新增翻譯"'
        @($applied.units | Where-Object key -eq 'deleted').Count | Should -Be 0

        $receiptVerification = & (Join-Path $scriptRoot 'Test-LocalizationWorksetReceipt.ps1') `
            -WorksetPath $outputPath -NewPath $rawNewPath -MergedPath $newPath `
            -RepositoryRoot $repository -ExpectedBaseOid $baseOid -ExpectedModRelativePath 'mods/ExampleMod' -PassThru
        $receiptVerification.result | Should -Be 'passed'
        $bindingTamperedPath = Join-Path $repository 'AI Auto Update/In Progress/binding-tampered/review-artifacts/localization-workset.json'
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $bindingTamperedPath) -Force
        $receiptScript = Join-Path $scriptRoot 'Test-LocalizationWorksetReceipt.ps1'
        $receiptInputs = @{
            WorksetPath = $bindingTamperedPath; NewPath = $rawNewPath; MergedPath = $newPath
            RepositoryRoot = $repository; ExpectedBaseOid = $baseOid; ExpectedModRelativePath = 'mods/ExampleMod'
        }
        foreach ($field in @('bindingVersion', 'mode', 'modelId', 'rulesSha256', 'glossarySha256', 'rulesManifest')) {
            $tamperedBindingWorkset = Get-Content -LiteralPath $outputPath -Raw | ConvertFrom-Json -AsHashtable
            $tamperedBindingWorkset.translationBinding[$field] = switch ($field) {
                'bindingVersion' { 2 }
                'mode' { 'improve' }
                'modelId' { 'changed-model' }
                'rulesManifest' { ,@() }
                default { '0' * 64 }
            }
            $tamperedBindingWorkset | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $bindingTamperedPath -NoNewline
            { & $receiptScript @receiptInputs } | Should -Throw '*immutable contract*'
            if ($field -in @('rulesSha256', 'glossarySha256', 'rulesManifest')) {
                $tamperedBindingWorkset.immutableContractSha256 = Get-TestImmutableWorksetContractSha256 -Workset $tamperedBindingWorkset
                $tamperedBindingWorkset | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $bindingTamperedPath -NoNewline
                { & $receiptScript @receiptInputs } | Should -Throw '*differs from the immutable rules or glossary*'
            }
        }
        $missingBindingWorkset = Get-Content -LiteralPath $outputPath -Raw | ConvertFrom-Json -AsHashtable
        $null = $missingBindingWorkset.Remove('translationBinding')
        $missingBindingWorkset | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $bindingTamperedPath -NoNewline
        { & $receiptScript @receiptInputs } | Should -Throw '*requires a valid translation binding*'
        $unsafeReview = Get-Content -LiteralPath $outputPath -Raw | ConvertFrom-Json -AsHashtable
        (@($unsafeReview.units | Where-Object key -eq 'new_key'))[0].suggestedZhTwExpression = '"新增" .. example.call("key")'
        $unsafeReview.apply.reviewContractSha256 = Get-TestReviewWorksetContractSha256 -Workset $unsafeReview
        $unsafeReview | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $bindingTamperedPath -NoNewline
        { & $receiptScript @receiptInputs } | Should -Throw '*token structure*'
        $legacyWorkset = Get-Content -LiteralPath $outputPath -Raw | ConvertFrom-Json -AsHashtable
        $legacyWorkset.generatorVersion = 1
        $null = $legacyWorkset.Remove('translationBinding')
        $legacyWorkset.immutableContractSha256 = Get-TestImmutableWorksetContractSha256 -Workset $legacyWorkset
        $legacyWorkset | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $bindingTamperedPath -NoNewline
        (& $receiptScript @receiptInputs -PassThru).result | Should -Be 'passed'
        $inventoryTamperedPath = Join-Path $repository 'AI Auto Update/In Progress/inventory-tampered/review-artifacts/localization-workset.json'
        New-Item -ItemType Directory -Path (Split-Path -Parent $inventoryTamperedPath) -Force | Out-Null
        Copy-Item -LiteralPath $outputPath -Destination $inventoryTamperedPath
        $inventoryTampered = Get-Content -LiteralPath $inventoryTamperedPath -Raw | ConvertFrom-Json -AsHashtable
        $unchangedUnit = @($inventoryTampered.units | Where-Object { $_.key -ceq 'unchanged' })[0]
        for ($index = 0; $index -lt @($inventoryTampered.units).Count; $index++) {
            if ([string]$inventoryTampered.units[$index].key -ceq 'deleted') {
                $inventoryTampered.units[$index] = ($unchangedUnit | ConvertTo-Json -Depth 20 | ConvertFrom-Json -AsHashtable)
                break
            }
        }
        $inventoryTampered.counts.unchanged = [int]$inventoryTampered.counts.unchanged + 1
        $inventoryTampered.counts.deleted_key = [int]$inventoryTampered.counts.deleted_key - 1
        $inventoryTampered.immutableContractSha256 = Get-TestImmutableWorksetContractSha256 -Workset $inventoryTampered
        $inventoryTampered.apply.reviewContractSha256 = Get-TestReviewWorksetContractSha256 -Workset $inventoryTampered
        [IO.File]::WriteAllText($inventoryTamperedPath, ($inventoryTampered | ConvertTo-Json -Depth 40), [Text.UTF8Encoding]::new($false))
        { & (Join-Path $scriptRoot 'Test-LocalizationWorksetReceipt.ps1') `
                -WorksetPath $inventoryTamperedPath -NewPath $rawNewPath -MergedPath $newPath `
                -RepositoryRoot $repository -ExpectedBaseOid $baseOid -ExpectedModRelativePath 'mods/ExampleMod' -PassThru } |
            Should -Throw '*unit inventory*'
        $classificationTamperedPath = Join-Path $repository 'AI Auto Update/In Progress/classification-tampered/review-artifacts/localization-workset.json'
        New-Item -ItemType Directory -Path (Split-Path -Parent $classificationTamperedPath) -Force | Out-Null
        Copy-Item -LiteralPath $outputPath -Destination $classificationTamperedPath
        $classificationTampered = Get-Content -LiteralPath $classificationTamperedPath -Raw | ConvertFrom-Json -AsHashtable
        $classificationTamperedUnit = @($classificationTampered.units | Where-Object { $_.key -ceq 'unchanged' })[0]
        $classificationTamperedUnit.action = 'ACCEPT_REMOVAL'
        $classificationTampered.immutableContractSha256 = Get-TestImmutableWorksetContractSha256 -Workset $classificationTampered
        [IO.File]::WriteAllText($classificationTamperedPath, ($classificationTampered | ConvertTo-Json -Depth 40), [Text.UTF8Encoding]::new($false))
        { & (Join-Path $scriptRoot 'Test-LocalizationWorksetReceipt.ps1') `
                -WorksetPath $classificationTamperedPath -NewPath $rawNewPath -MergedPath $newPath `
                -RepositoryRoot $repository -ExpectedBaseOid $baseOid -ExpectedModRelativePath 'mods/ExampleMod' -PassThru } |
            Should -Throw '*classification*'
        $appliedReviewTamperedPath = Join-Path $repository 'AI Auto Update/In Progress/applied-review-tampered/review-artifacts/localization-workset.json'
        New-Item -ItemType Directory -Path (Split-Path -Parent $appliedReviewTamperedPath) -Force | Out-Null
        Copy-Item -LiteralPath $outputPath -Destination $appliedReviewTamperedPath
        $appliedReviewTampered = Get-Content -LiteralPath $appliedReviewTamperedPath -Raw | ConvertFrom-Json
        (@($appliedReviewTampered.units | Where-Object key -eq 'unchanged'))[0].reviewStatus = 'approved'
        $appliedReviewTampered | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $appliedReviewTamperedPath -NoNewline
        { & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $appliedReviewTamperedPath -PassThru } |
            Should -Throw '*outside AI_REQUIRED*'
        $appliedAiTamperedPath = Join-Path $repository 'AI Auto Update/In Progress/applied-ai-tampered/review-artifacts/localization-workset.json'
        New-Item -ItemType Directory -Path (Split-Path -Parent $appliedAiTamperedPath) -Force | Out-Null
        Copy-Item -LiteralPath $outputPath -Destination $appliedAiTamperedPath
        $appliedWorksetBytes = [IO.File]::ReadAllBytes($outputPath)
        $appliedAiTampered = Get-Content -LiteralPath $appliedAiTamperedPath -Raw | ConvertFrom-Json
        (@($appliedAiTampered.units | Where-Object key -eq 'missing_both'))[0].suggestedZhTwExpression = '"收據後竄改"'
        $appliedAiTampered | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $appliedAiTamperedPath -NoNewline
        $appliedAiTampered | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $outputPath -NoNewline
        { & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $outputPath -PassThru } |
            Should -Throw '*receipt is malformed*'
        [IO.File]::WriteAllBytes($outputPath, $appliedWorksetBytes)
        { & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') `
                -RepositoryRoot $repository -BaseOid $baseOid -ModRelativePath 'mods/ExampleMod' `
                -StagingModPath $staging -OutputPath $appliedAiTamperedPath -SourceId 'example' -PassThru } |
            Should -Throw '*review contract*'
        $receiptTamperedPath = Join-Path $repository 'AI Auto Update/In Progress/receipt-tampered/review-artifacts/localization-workset.json'
        New-Item -ItemType Directory -Path (Split-Path -Parent $receiptTamperedPath) -Force | Out-Null
        Copy-Item -LiteralPath $outputPath -Destination $receiptTamperedPath
        $receiptTampered = Get-Content -LiteralPath $receiptTamperedPath -Raw | ConvertFrom-Json
        $receiptTampered.apply.edits[0].operation = 'UNAUTHORIZED'
        $receiptTampered | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $receiptTamperedPath -NoNewline
        { & (Join-Path $scriptRoot 'Test-LocalizationWorksetReceipt.ps1') `
                -WorksetPath $receiptTamperedPath -NewPath $rawNewPath -MergedPath $newPath `
                -RepositoryRoot $repository -ExpectedBaseOid $baseOid -ExpectedModRelativePath 'mods/ExampleMod' -PassThru } |
            Should -Throw '*deterministic edit plan*'
    }

    # Scenario: A missing zh-tw field follows a final source field with no separator and a trailing Lua comment.
    # Purpose: Insert the approved translation without placing a required separator inside comment trivia.
    It 'InterT31_InsertsBeforeTrailingCommentsAndASeparatorlessFinalField' {
        $repository = Join-Path $TestDrive 'comment-insertion-repository'
        $oldModRoot = Join-Path $repository 'mods/ExampleMod'
        New-Item -ItemType Directory -Path $oldModRoot -Force | Out-Null
        & git -C $repository init --quiet
        & git -C $repository config core.longpaths true
        if ($LASTEXITCODE -ne 0) { throw 'Failed to enable long paths for the localization Git fixture.' }
        & git -C $repository config user.name 'Workset Comment Test'
        & git -C $repository config user.email 'workset-comment@example.invalid'
        $oldPath = Join-Path $oldModRoot 'ExampleMod_localization.lua'
        $lua = @'
return {
    key = {
        en = "Hello" -- retained final-field comment
    }
}
'@
        [IO.File]::WriteAllText($oldPath, $lua, [Text.UTF8Encoding]::new($false))
        & git -C $repository add mods/ExampleMod/ExampleMod_localization.lua
        Add-TestTranslationRules -RepositoryRoot $repository
        & git -C $repository commit --quiet -m 'base localization'
        $baseOid = (& git -C $repository rev-parse HEAD).Trim()

        $runRoot = Join-Path $repository 'AI Auto Update/In Progress/comment-insertion'
        $staging = Join-Path $runRoot 'staging/localization-workset-input/ExampleMod'
        New-Item -ItemType Directory -Path $staging -Force | Out-Null
        $newPath = Join-Path $staging 'ExampleMod_localization.lua'
        [IO.File]::WriteAllText($newPath, $lua, [Text.UTF8Encoding]::new($false))
        $rawNewPath = Join-Path $runRoot 'review-artifacts/raw-new.lua'
        New-Item -ItemType Directory -Path (Split-Path -Parent $rawNewPath) -Force | Out-Null
        [IO.File]::WriteAllBytes($rawNewPath, [IO.File]::ReadAllBytes($newPath))
        $outputPath = Join-Path $runRoot 'review-artifacts/localization-workset.json'

        $null = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') `
            -RepositoryRoot $repository -BaseOid $baseOid -ModRelativePath 'mods/ExampleMod' `
            -StagingModPath $staging -OutputPath $outputPath -SourceId 'comment-insertion' -PassThru
        $workset = Get-Content -LiteralPath $outputPath -Raw | ConvertFrom-Json
        $unit = @($workset.units | Where-Object key -eq 'key')[0]
        $unit.action | Should -Be 'AI_REQUIRED'
        $unit.reviewStatus = 'approved'
        $unit.suggestedZhTwExpression = '"註解安全"'
        $workset | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $outputPath -NoNewline

        (& (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $outputPath -PassThru).result | Should -Be 'passed'
        Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
        $document = Get-LuaLocalizationDocument -Path $newPath -SourceId 'comment-insertion'
        (@($document.units | Where-Object key -eq 'key'))[0].zhTwExpression.raw | Should -Be '"註解安全"'
        (Get-Content -LiteralPath $newPath -Raw) | Should -Match 'retained final-field comment'
        (& (Join-Path $scriptRoot 'Test-LocalizationWorksetReceipt.ps1') `
                -WorksetPath $outputPath -NewPath $rawNewPath -MergedPath $newPath `
                -RepositoryRoot $repository -ExpectedBaseOid $baseOid -ExpectedModRelativePath 'mods/ExampleMod' -PassThru).result |
            Should -Be 'passed'
    }

    # Scenario: OLD uses CRLF and an AI expression also contains CRLF, while immutable NEW uses LF without a BOM.
    # Purpose: Keep the NEW file's BOM/newline contract when restoring or inserting approved multi-line zh-tw expressions.
    It 'InterT32_PreservesTheNewLocalizationBomAndNewlineStyle' {
        $repository = Join-Path $TestDrive 'newline-workset-repository'
        $oldModRoot = Join-Path $repository 'mods/ExampleMod'
        New-Item -ItemType Directory -Path $oldModRoot -Force | Out-Null
        & git -C $repository init --quiet
        & git -C $repository config core.longpaths true
        if ($LASTEXITCODE -ne 0) { throw 'Failed to enable long paths for the localization Git fixture.' }
        & git -C $repository config user.name 'Workset Newline Test'
        & git -C $repository config user.email 'workset-newline@example.invalid'
        & git -C $repository config core.autocrlf false
        $oldPath = Join-Path $oldModRoot 'ExampleMod_localization.lua'
        $oldText = (@'
return {
    restore = { en = "Stable", ["zh-tw"] = "舊" ..
        "翻譯" },
    ai = { en = "Old", ["zh-tw"] = "原文" }
}
'@) -replace "`r?`n", "`r`n"
        [IO.File]::WriteAllText($oldPath, $oldText, [Text.UTF8Encoding]::new($false))
        & git -C $repository -c core.autocrlf=false add mods/ExampleMod/ExampleMod_localization.lua
        Add-TestTranslationRules -RepositoryRoot $repository
        & git -C $repository commit --quiet -m 'base localization'
        $baseOid = (& git -C $repository rev-parse HEAD).Trim()

        $runRoot = Join-Path $repository 'AI Auto Update/In Progress/newline-test'
        $staging = Join-Path $runRoot 'staging/localization-workset-input/ExampleMod'
        New-Item -ItemType Directory -Path $staging -Force | Out-Null
        $newPath = Join-Path $staging 'ExampleMod_localization.lua'
        $newText = (@'
return {
    restore = { en = "Stable", ["zh-tw"] = "upstream drift" },
    ai = { en = "New" ..
        " text", ["zh-tw"] = "原文" }
}
'@) -replace "`r?`n", "`n"
        [IO.File]::WriteAllText($newPath, $newText, [Text.UTF8Encoding]::new($false))
        $outputPath = Join-Path $runRoot 'review-artifacts/localization-workset.json'

        $null = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') `
            -RepositoryRoot $repository -BaseOid $baseOid -ModRelativePath 'mods/ExampleMod' `
            -StagingModPath $staging -OutputPath $outputPath -SourceId 'example' -PassThru
        $workset = Get-Content -LiteralPath $outputPath -Raw | ConvertFrom-Json
        $aiUnit = @($workset.units | Where-Object key -eq 'ai')[0]
        $aiUnit.reviewStatus = 'approved'
        $aiUnit.suggestedZhTwExpression = '"新" ..' + "`r`n" + '        "翻譯"'
        $workset | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $outputPath -NoNewline

        $null = & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $outputPath -PassThru
        $appliedBytes = [IO.File]::ReadAllBytes($newPath)
        $appliedText = [Text.UTF8Encoding]::new($false, $true).GetString($appliedBytes)
        $document = Get-LuaLocalizationDocument -Path $newPath -SourceId 'example'

        $document.bom | Should -Be $false
        $document.newline | Should -Be 'lf'
        $appliedText.Contains("`r", [StringComparison]::Ordinal) | Should -Be $false
    }

    # Scenario: A reviewed workset is rewritten to name a regular localization file outside its fixed run-local staging tree.
    # Purpose: Prevent mutable workset metadata from authorizing an out-of-run write before the independent Candidate Gate.
    It 'InterT33_RejectsAWorksetNewPathOutsideTheFixedRunRoot' {
        $repository = Join-Path $TestDrive 'workset-path-escape-repository'
        $oldModRoot = Join-Path $repository 'mods/ExampleMod'
        New-Item -ItemType Directory -Path $oldModRoot -Force | Out-Null
        & git -C $repository init --quiet
        & git -C $repository config core.longpaths true
        if ($LASTEXITCODE -ne 0) { throw 'Failed to enable long paths for the localization Git fixture.' }
        & git -C $repository config user.name 'Workset Path Escape Test'
        & git -C $repository config user.email 'workset-path-escape@example.invalid'
        $oldPath = Join-Path $oldModRoot 'ExampleMod_localization.lua'
        'return { key = { en = "Stable", ["zh-tw"] = "舊翻譯" } }' | Set-Content -LiteralPath $oldPath -NoNewline
        & git -C $repository add mods/ExampleMod/ExampleMod_localization.lua
        Add-TestTranslationRules -RepositoryRoot $repository
        & git -C $repository commit --quiet -m 'base localization'
        $baseOid = (& git -C $repository rev-parse HEAD).Trim()

        $runRoot = Join-Path $repository 'AI Auto Update/In Progress/path-escape'
        $staging = Join-Path $runRoot 'staging/localization-workset-input/ExampleMod'
        New-Item -ItemType Directory -Path $staging -Force | Out-Null
        $newPath = Join-Path $staging 'ExampleMod_localization.lua'
        'return { key = { en = "Stable", ["zh-tw"] = "upstream drift" } }' | Set-Content -LiteralPath $newPath -NoNewline
        $outputPath = Join-Path $runRoot 'review-artifacts/localization-workset.json'
        $null = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') `
            -RepositoryRoot $repository -BaseOid $baseOid -ModRelativePath 'mods/ExampleMod' `
            -StagingModPath $staging -OutputPath $outputPath -SourceId 'example' -PassThru

        $outsideRoot = Join-Path $TestDrive 'workset-path-escape-outside'
        New-Item -ItemType Directory -Path $outsideRoot -Force | Out-Null
        $outsidePath = Join-Path $outsideRoot 'ExampleMod_localization.lua'
        [IO.File]::WriteAllBytes($outsidePath, [IO.File]::ReadAllBytes($newPath))
        $outsideShaBefore = (Get-FileHash -LiteralPath $outsidePath -Algorithm SHA256).Hash
        $workset = Get-Content -LiteralPath $outputPath -Raw | ConvertFrom-Json -AsHashtable
        $workset.new.root = [IO.Path]::GetFullPath($outsideRoot)
        $workset.new.path = [IO.Path]::GetFullPath($outsidePath)
        $workset.immutableContractSha256 = Get-TestImmutableWorksetContractSha256 -Workset $workset
        $workset | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $outputPath -NoNewline

        { & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $outputPath -PassThru } |
            Should -Throw '*fixed run-local staging*'
        (Get-FileHash -LiteralPath $outsidePath -Algorithm SHA256).Hash | Should -Be $outsideShaBefore
    }

    # Scenario: A nested staging directory is swapped for a junction after workset generation but before apply.
    # Purpose: Re-check every NEW path component at the write boundary so a resume cannot write outside physical staging.
    It 'InterT34_RejectsAReparseParentIntroducedBeforeWorksetApply' {
        $repository = Join-Path $TestDrive 'reparse-workset-repository'
        $oldModRoot = Join-Path $repository 'mods/ExampleMod/nested'
        New-Item -ItemType Directory -Path $oldModRoot -Force | Out-Null
        & git -C $repository init --quiet
        & git -C $repository config core.longpaths true
        if ($LASTEXITCODE -ne 0) { throw 'Failed to enable long paths for the localization Git fixture.' }
        & git -C $repository config user.name 'Workset Reparse Test'
        & git -C $repository config user.email 'workset-reparse@example.invalid'
        $oldPath = Join-Path $oldModRoot 'ExampleMod_localization.lua'
        'return { key = { en = "Stable", ["zh-tw"] = "舊翻譯" } }' | Set-Content -LiteralPath $oldPath -NoNewline
        & git -C $repository add mods/ExampleMod/nested/ExampleMod_localization.lua
        Add-TestTranslationRules -RepositoryRoot $repository
        & git -C $repository commit --quiet -m 'base localization'
        $baseOid = (& git -C $repository rev-parse HEAD).Trim()

        $runRoot = Join-Path $repository 'AI Auto Update/In Progress/reparse-test'
        $staging = Join-Path $runRoot 'staging/localization-workset-input/ExampleMod'
        $nested = Join-Path $staging 'nested'
        New-Item -ItemType Directory -Path $nested -Force | Out-Null
        $newPath = Join-Path $nested 'ExampleMod_localization.lua'
        'return { key = { en = "Stable", ["zh-tw"] = "upstream drift" } }' | Set-Content -LiteralPath $newPath -NoNewline
        $outputPath = Join-Path $runRoot 'review-artifacts/localization-workset.json'
        $null = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') `
            -RepositoryRoot $repository -BaseOid $baseOid -ModRelativePath 'mods/ExampleMod' `
            -StagingModPath $staging -OutputPath $outputPath -SourceId 'example' -PassThru

        $outsideWorkset = Join-Path $TestDrive 'workset-output-reparse-target'
        $linkedReviewArtifacts = Join-Path $repository 'AI Auto Update/In Progress/output-reparse/review-artifacts'
        New-Item -ItemType Directory -Path (Split-Path -Parent $linkedReviewArtifacts), $outsideWorkset -Force | Out-Null
        New-TestReparsePoint -Path $linkedReviewArtifacts -Target $outsideWorkset | Out-Null
        { & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') `
                -RepositoryRoot $repository -BaseOid $baseOid -ModRelativePath 'mods/ExampleMod' `
                -StagingModPath $staging -OutputPath (Join-Path $linkedReviewArtifacts 'localization-workset.json') `
                -SourceId 'example' -PassThru } | Should -Throw '*reparse*'

        $outside = Join-Path $TestDrive 'reparse-outside'
        Move-Item -LiteralPath $nested -Destination $outside
        New-TestReparsePoint -Path $nested -Target $outside | Out-Null

        { & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $outputPath -PassThru } |
            Should -Throw '*reparse*'
    }

    # Scenario: Uptime's Localize alias precedes direct, punctuation and format expressions alongside SoloPlay's format.
    # Purpose: Avoid redundant zh-tw fields and validate translation of contentful Localize expressions through Apply and Receipt.
    It 'InterT35_ClassifiesGameLocalizedFormatsAndAppliesReviewedExpressions' {
        $repository = Join-Path $TestDrive 'direct-localize-repo'
        $oldModRoot = Join-Path $repository 'mods/ExampleMod'
        New-Item -ItemType Directory -Path $oldModRoot -Force | Out-Null
        & git -C $repository init --quiet
        & git -C $repository config core.longpaths true
        if ($LASTEXITCODE -ne 0) { throw 'Failed to enable long paths for the localization Git fixture.' }
        & git -C $repository config user.name 'Direct Localize Workset Test'
        & git -C $repository config user.email 'direct-localize-workset@example.invalid'
        $oldPath = Join-Path $oldModRoot 'ExampleMod_localization.lua'
        @'
local mod = get_mod("uptime"); if not mod then return end
local Localize = Localize
return {
    existing_localized = { en = Localize("loc_social_menu_leave_party") },
    existing_translated = { en = Localize("loc_social_menu_leave_party"), ["zh-tw"] = "保留既有翻譯" },
    contentful_composed = { en = Localize("loc_social_menu_leave_party") .. " now" }
}
'@ | Set-Content -LiteralPath $oldPath -NoNewline
        & git -C $repository add mods/ExampleMod/ExampleMod_localization.lua
        Add-TestTranslationRules -RepositoryRoot $repository
        & git -C $repository commit --quiet -m 'base localization'
        $baseOid = (& git -C $repository rev-parse HEAD).Trim()

        $runRoot = Join-Path $repository 'AI Auto Update/In Progress/direct-localize'
        $staging = Join-Path $runRoot 'staging/localization-workset-input/ExampleMod'
        New-Item -ItemType Directory -Path $staging -Force | Out-Null
        $newPath = Join-Path $staging 'ExampleMod_localization.lua'
        $directKeys = @(1..28 | ForEach-Object { "uptime_direct_$_" })
        $directEntries = $directKeys | ForEach-Object { '    {0} = {{ en = Localize("loc_confirm") }},' -f $_ }
        $newLua = @'
local mod = get_mod("uptime"); if not mod then return end
local Localize = Localize
return {
    existing_localized = { en = Localize("loc_social_menu_leave_party") },
    existing_translated = { en = Localize("loc_social_menu_leave_party") },
    new_localized = { en = Localize("loc_item_type_end_of_round") },
    contentless_composed = { en = Localize("loc_weapon_special_defensive_stance") .. " - " .. Localize("loc_weapon_family_ogryn_powermaul_slabshield_p1_m1") },
    parenthesized_contentless = { en = (Localize("loc_weapon_special_defensive_stance") .. " / " .. Localize("loc_weapon_family_ogryn_powermaul_slabshield_p1_m1")) },
    loc_track_damage_view_and_tactical = { en = Localize("loc_achievement_mission_scripture_recovery_name") .. " + " .. Localize("loc_keyboard_input_tab") },
    loc_track_damage_view_end = { en = Localize("loc_achievement_mission_scripture_recovery_name") .. " + " .. Localize("loc_hud_presence_end_of_round") },
    loc_track_damage_view_tactical_end = { en = Localize("loc_achievement_mission_scripture_recovery_name") .. " + " .. Localize("loc_keyboard_input_tab") .. " + " .. Localize("loc_hud_presence_end_of_round") },
    end_view_scoreboard_position = { en = Localize("loc_hud_presence_end_of_round") .. ": " .. Localize("loc_setting_com_wheel_tap_ping") },
    mission_duration = { en = Localize("loc_interface_setting_chat_bubbles_lifetime_multiplier") ..
        Localize("loc_hud_presence_mission") .. " %s - " .. Localize("loc_keybind_category_combat") .. " %s (%s)" },
    loc_havoc_rank = { en = Localize("loc_havoc_name") .. " %d" },
    format_expedition = { en = Localize("loc_zone_expeditions") .. ": %s" },
    contentful_composed = { en = Localize("loc_social_menu_leave_party") .. " now" },
    DIRECT_ENTRIES
}
'@
        $newLua = $newLua.Replace("`r`n", "`n")
        $newLua.Replace('    DIRECT_ENTRIES', ($directEntries -join "`n")) |
            Set-Content -LiteralPath $newPath -NoNewline
        $rawNewPath = Join-Path $runRoot 'review-artifacts/new.lua'
        New-Item -ItemType Directory -Path (Split-Path -Parent $rawNewPath) -Force | Out-Null
        [IO.File]::WriteAllBytes($rawNewPath, [IO.File]::ReadAllBytes($newPath))
        $outputPath = Join-Path $runRoot 'review-artifacts/localization-workset.json'

        (& (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') `
                -RepositoryRoot $repository -BaseOid $baseOid -ModRelativePath 'mods/ExampleMod' `
                -StagingModPath $staging -OutputPath $outputPath -SourceId 'example' -PassThru).result |
            Should -Be 'passed'
        $workset = Get-Content -LiteralPath $outputPath -Raw | ConvertFrom-Json
        $localizedKeys = $directKeys + @('existing_localized', 'new_localized', 'contentless_composed',
            'parenthesized_contentless', 'loc_track_damage_view_and_tactical', 'loc_track_damage_view_end',
            'loc_track_damage_view_tactical_end', 'end_view_scoreboard_position', 'mission_duration',
            'loc_havoc_rank', 'format_expedition')
        foreach ($key in $localizedKeys) {
            $unit = @($workset.units | Where-Object key -eq $key)[0]
            $unit.changeType | Should -Be 'localized_source'
            $unit.action | Should -Be 'NONE'
            $unit.reviewStatus | Should -Be 'not-required'
        }
        $existingTranslated = @($workset.units | Where-Object key -eq 'existing_translated')[0]
        $existingTranslated.changeType | Should -Be 'zh_tw_only_changed'
        $existingTranslated.action | Should -Be 'RESTORE_OLD_ZH_TW'
        $existingTranslated.reviewStatus | Should -Be 'not-required'
        $composed = @($workset.units | Where-Object key -eq 'contentful_composed')[0]
        $composed.changeType | Should -Be 'missing_zh_tw'
        $composed.action | Should -Be 'AI_REQUIRED'
        $composed.reviewStatus = 'approved'
        $composed.suggestedZhTwExpression = 'Localize("loc_other") .. " 現在"'
        $workset | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $outputPath -NoNewline
        { & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $outputPath -PassThru } |
            Should -Throw '*token structure differs*'
        $composed.suggestedZhTwExpression = 'Localize("loc_social_menu_leave_party") .. " 現在"'
        $workset | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $outputPath -NoNewline

        (& (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $outputPath -PassThru).result | Should -Be 'passed'
        Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
        $applied = Get-LuaLocalizationDocument -Path $newPath -SourceId 'example'
        foreach ($key in $localizedKeys) {
            (@($applied.units | Where-Object key -eq $key)[0]).zhTwExpression | Should -BeNullOrEmpty
        }
        (@($applied.units | Where-Object key -eq 'existing_translated')[0]).zhTwExpression.raw |
            Should -Be '"保留既有翻譯"'
        (@($applied.units | Where-Object key -eq 'contentful_composed')[0]).zhTwExpression.raw |
            Should -Be 'Localize("loc_social_menu_leave_party") .. " 現在"'
        (& (Join-Path $scriptRoot 'Test-LocalizationWorksetReceipt.ps1') `
                -WorksetPath $outputPath -NewPath $rawNewPath -MergedPath $newPath `
                -RepositoryRoot $repository -ExpectedBaseOid $baseOid -ExpectedModRelativePath 'mods/ExampleMod' -PassThru).result |
            Should -Be 'passed'
    }

    # Scenario: Apply has persisted its deterministic edit plan, then the process stops either before or after replacing NEW bytes.
    # Purpose: Recover both sides of the target-write crash window and persist one finalized applied receipt.
    It 'InterT36_RecoversAPendingLocalizationApplyBeforeAndAfterTargetWrite' {
        $repository = Join-Path $TestDrive 'pending-apply-repository'
        $oldModRoot = Join-Path $repository 'mods/ExampleMod'
        New-Item -ItemType Directory -Path $oldModRoot -Force | Out-Null
        & git -C $repository init --quiet
        & git -C $repository config core.longpaths true
        if ($LASTEXITCODE -ne 0) { throw 'Failed to enable long paths for the localization Git fixture.' }
        & git -C $repository config user.name 'Pending Apply Test'
        & git -C $repository config user.email 'pending-apply@example.invalid'
        $oldPath = Join-Path $oldModRoot 'ExampleMod_localization.lua'
        'return { key = { en = "Stable", ["zh-tw"] = "舊翻譯" } }' | Set-Content -LiteralPath $oldPath -NoNewline
        & git -C $repository add mods/ExampleMod/ExampleMod_localization.lua
        Add-TestTranslationRules -RepositoryRoot $repository
        & git -C $repository commit --quiet -m 'base localization'
        $baseOid = (& git -C $repository rev-parse HEAD).Trim()

        $runRoot = Join-Path $repository 'AI Auto Update/In Progress/pending-apply'
        $staging = Join-Path $runRoot 'staging/localization-workset-input/ExampleMod'
        New-Item -ItemType Directory -Path $staging -Force | Out-Null
        $newPath = Join-Path $staging 'ExampleMod_localization.lua'
        'return { key = { en = "Stable", ["zh-tw"] = "upstream drift" } }' | Set-Content -LiteralPath $newPath -NoNewline
        $inputBytes = [IO.File]::ReadAllBytes($newPath)
        $outputPath = Join-Path $runRoot 'review-artifacts/localization-workset.json'
        $null = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') `
            -RepositoryRoot $repository -BaseOid $baseOid -ModRelativePath 'mods/ExampleMod' `
            -StagingModPath $staging -OutputPath $outputPath -SourceId 'example' -PassThru
        $null = & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $outputPath -PassThru
        $outputBytes = [IO.File]::ReadAllBytes($newPath)
        $pending = Get-Content -LiteralPath $outputPath -Raw | ConvertFrom-Json -AsHashtable
        $pending.status = 'applying'
        $pending.apply.status = 'pending'

        [IO.File]::WriteAllBytes($newPath, $inputBytes)
        $pending | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $outputPath -NoNewline
        $beforeWriteGeneration = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') `
            -RepositoryRoot $repository -BaseOid $baseOid -ModRelativePath 'mods/ExampleMod' `
            -StagingModPath $staging -OutputPath $outputPath -SourceId 'example' -PassThru
        $beforeWriteRecovery = & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $outputPath -PassThru
        $beforeWriteWorkset = Get-Content -LiteralPath $outputPath -Raw | ConvertFrom-Json -AsHashtable
        $beforeWriteGeneration.status | Should -Be 'applying'
        $beforeWriteRecovery.result | Should -Be 'passed'
        $beforeWriteWorkset.status | Should -Be 'applied'
        $beforeWriteWorkset.apply.status | Should -Be 'applied'
        [IO.File]::ReadAllBytes($newPath) | Should -Be $outputBytes

        $pending | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $outputPath -NoNewline
        [IO.File]::WriteAllBytes($newPath, $outputBytes)
        $afterWriteGeneration = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') `
            -RepositoryRoot $repository -BaseOid $baseOid -ModRelativePath 'mods/ExampleMod' `
            -StagingModPath $staging -OutputPath $outputPath -SourceId 'example' -PassThru
        $afterWriteRecovery = & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $outputPath -PassThru
        $afterWriteWorkset = Get-Content -LiteralPath $outputPath -Raw | ConvertFrom-Json -AsHashtable
        $afterWriteGeneration.status | Should -Be 'applying'
        $afterWriteRecovery.result | Should -Be 'passed'
        $afterWriteWorkset.status | Should -Be 'applied'
        $afterWriteWorkset.apply.status | Should -Be 'applied'
    }

    # Scenario: The sole localization entry is only a TeamKills-style io_dofile loader.
    # Purpose: Exclude loader boundaries before creating a workset or update branch instead of treating referenced files as one localization source.
    It 'InterT40_ExcludesLocalizationLoadersBeforeWorksetCreation' {
        $repository = Join-Path $TestDrive 'loader-repository'
        $oldModRoot = Join-Path $repository 'mods/TeamKills'
        New-Item -ItemType Directory -Path $oldModRoot -Force | Out-Null
        & git -C $repository init --quiet
        & git -C $repository config core.longpaths true
        if ($LASTEXITCODE -ne 0) { throw 'Failed to enable long paths for the localization Git fixture.' }
        & git -C $repository config user.name 'Loader Test'
        & git -C $repository config user.email 'loader@example.invalid'
        $loader = @'
local localization = {}
mod:io_dofile("TeamKills/scripts/mods/TeamKills/localization/en")
mod:io_dofile("TeamKills/scripts/mods/TeamKills/localization/zh-tw")
return localization
'@
        $oldPath = Join-Path $oldModRoot 'TeamKills_localization.lua'
        $loader | Set-Content -LiteralPath $oldPath -NoNewline
        & git -C $repository add mods/TeamKills/TeamKills_localization.lua
        & git -C $repository commit --quiet -m 'loader localization'
        $baseOid = (& git -C $repository rev-parse HEAD).Trim()
        $staging = Join-Path $TestDrive 'loader-staging/TeamKills'
        New-Item -ItemType Directory -Path $staging -Force | Out-Null
        $loader | Set-Content -LiteralPath (Join-Path $staging 'TeamKills_localization.lua') -NoNewline
        $outputPath = Join-Path $repository 'AI Auto Update/In Progress/teamkills-test/review-artifacts/localization-workset.json'

        $result = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') `
            -RepositoryRoot $repository `
            -BaseOid $baseOid `
            -ModRelativePath 'mods/TeamKills' `
            -StagingModPath $staging `
            -OutputPath $outputPath `
            -SourceId 'teamkills' `
            -PassThru

        $result.status | Should -Be 'automation-excluded'
        $result.reason | Should -Be 'localization_entry_is_loader'
        $result.blockingContract | Should -BeExactly 'localization-blockers-v1'
        $result.outcome | Should -BeExactly 'automation-excluded'
        @($result.blockers).Count | Should -Be 0
        @($result.humanDecisions).Count | Should -Be 0
        Test-Path -LiteralPath $outputPath | Should -Be $false
    }

    # Scenario: A localization entry invokes io_dofile but also executes unrelated code and exposes no statically provable units.
    # Purpose: Exclude only pure loader routing; all other zero-unit structures must fail closed instead of silently passing.
    It 'InterT42_BlocksZeroUnitFilesThatAreNotPureLoaders' {
        $repository = Join-Path $TestDrive 'non-loader-repository'
        $oldModRoot = Join-Path $repository 'mods/SideEffectMod'
        New-Item -ItemType Directory -Path $oldModRoot -Force | Out-Null
        & git -C $repository init --quiet
        & git -C $repository config core.longpaths true
        if ($LASTEXITCODE -ne 0) { throw 'Failed to enable long paths for the localization Git fixture.' }
        & git -C $repository config user.name 'Non-loader Test'
        & git -C $repository config user.email 'non-loader@example.invalid'
        $content = "mod:io_dofile(`"SideEffectMod/localization/en`")`nlocal side_effect = os.time()"
        $oldPath = Join-Path $oldModRoot 'SideEffectMod_localization.lua'
        $content | Set-Content -LiteralPath $oldPath -NoNewline
        & git -C $repository add mods/SideEffectMod/SideEffectMod_localization.lua
        & git -C $repository commit --quiet -m 'non-loader localization'
        $baseOid = (& git -C $repository rev-parse HEAD).Trim()
        $staging = Join-Path $TestDrive 'non-loader-staging/SideEffectMod'
        New-Item -ItemType Directory -Path $staging -Force | Out-Null
        $content | Set-Content -LiteralPath (Join-Path $staging 'SideEffectMod_localization.lua') -NoNewline
        $outputPath = Join-Path $repository 'AI Auto Update/In Progress/non-loader-test/review-artifacts/localization-workset.json'

        $result = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') `
            -RepositoryRoot $repository -BaseOid $baseOid -ModRelativePath 'mods/SideEffectMod' `
            -StagingModPath $staging -OutputPath $outputPath -SourceId 'side-effect' -PassThru

        $result.status | Should -Be 'blocked'
        $result.reason | Should -Be 'localization_structure_not_static'
        $result.blockingContract | Should -BeExactly 'localization-blockers-v1'
        $result.outcome | Should -BeExactly 'technical-block'
        $result.blockers[0].stage | Should -BeExactly 'scan'
        Test-Path -LiteralPath $outputPath | Should -Be $false
    }

    # Scenario: The sole active localization file moves between OLD and NEW while a Schema 15 run resumes from a stale waiting reason.
    # Purpose: Keep both paths in the target allowlist and clear the resolved waiting reason after successful workset localization.
    It 'InterT45_PreservesMovedTargetsAndClearsTheResolvedWaitingReason' {
        $repository = Join-Path $TestDrive 'rename-runner-repository'
        $oldRoot = Join-Path $repository 'Warhammer 40,000 DARKTIDE/mods/RenameMod/old'
        New-Item -ItemType Directory -Path $oldRoot -Force | Out-Null
        & git -C $repository init --quiet
        & git -C $repository config core.longpaths true
        if ($LASTEXITCODE -ne 0) { throw 'Failed to enable long paths for the localization Git fixture.' }
        & git -C $repository config user.name 'Rename Runner Test'
        & git -C $repository config user.email 'rename-runner@example.invalid'
        'return { key = { en = "Stable", ["zh-tw"] = "穩定" } }' |
            Set-Content -LiteralPath (Join-Path $oldRoot 'RenameMod_localization.lua') -NoNewline
        & git -C $repository add .
        Add-TestTranslationRules -RepositoryRoot $repository
        & git -C $repository commit --quiet -m 'base localization'

        $runId = '55555555-6666-4777-8888-999999999999'
        $runRoot = Join-Path $repository 'AI Auto Update/In Progress/renamemod-55555555'
        $incoming = Join-Path $runRoot ".incoming-$runId"
        New-Item -ItemType Directory -Path $incoming -Force | Out-Null
        $downloadPath = Join-Path $incoming 'RenameMod.zip'
        $stream = [IO.File]::Open($downloadPath, [IO.FileMode]::CreateNew)
        $zip = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Create, $false)
        try {
            $entry = $zip.CreateEntry('RenameMod/new/RenameMod_localization.lua')
            $writer = [IO.StreamWriter]::new($entry.Open(), [Text.UTF8Encoding]::new($false))
            try { $writer.Write('return { key = { en = "Stable", ["zh-tw"] = "穩定" } }') } finally { $writer.Dispose() }
        }
        finally { $zip.Dispose(); $stream.Dispose() }
        $requestPath = Join-Path $TestDrive 'rename-source-request.json'
        [ordered]@{
            schemaVersion = 2; gameDomain = 'warhammer40kdarktide'; modId = 777; mainFileId = 888
            version = '2.0.0'; fileName = 'RenameMod.zip'; pageUrl = 'https://www.nexusmods.com/warhammer40kdarktide/mods/777'
            pageVersion = '2.0.0'; pageUpdatedAt = '2026-01-02T00:00:00.0000000+00:00'; mainFileUploadedAtUtc = '2026-01-01T00:00:00.0000000+00:00'
        } | ConvertTo-Json | Set-Content -LiteralPath $requestPath -NoNewline
        $runner = Join-Path $scriptRoot 'mod-update.ps1'

        $verified = & $runner run -RepositoryRoot $repository -ModDirectory 'RenameMod' -RunId $runId -WorktreeParent $TestDrive `
            -SourceRequestPath $requestPath -Provider browser -DownloadedFilePath $downloadPath `
            -SkillSourcePinPath $script:skillSourcePinPath -ObservationIntervalMilliseconds 0 -BaseRef HEAD -Until source-verified -PassThru
        $null = & $runner extract -RepositoryRoot $repository -StatePath $verified.statePath -PassThru
        $null = & $runner install -RepositoryRoot $repository -StatePath $verified.statePath -PassThru
        $waitingState = Get-Content -LiteralPath $verified.statePath -Raw | ConvertFrom-Json -AsHashtable
        $waitingState.status = 'waiting-input'
        $waitingState.waitingReason = [ordered]@{
            code = 'localization_workset_review_required'
            message = 'Resume localization after the workset review is complete.'
        }
        $waitingState | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $verified.statePath -NoNewline

        $localized = & $runner localization -RepositoryRoot $repository -StatePath $verified.statePath -PassThru
        $state = Get-Content -LiteralPath $verified.statePath -Raw | ConvertFrom-Json

        $localized.result | Should -Be 'passed'
        $state.waitingReason | Should -BeNullOrEmpty
        @($state.evidenceTargetPaths) | Should -Be @(
            'Warhammer 40,000 DARKTIDE/mods/RenameMod/new/RenameMod_localization.lua',
            'Warhammer 40,000 DARKTIDE/mods/RenameMod/old/RenameMod_localization.lua'
        )
    }

    # Scenario: A Schema 15 runner reaches localization after raw installation and may need AI decisions before evidence commits.
    # Purpose: Route Schema 15 through the single workset, preserve waiting-input resume, and require an independent workset byte boundary at the Gate.
    It 'UnitT50_RoutesSchema15LocalizationThroughTheWorksetBoundary' {
        $runner = Get-Content -LiteralPath (Join-Path $scriptRoot 'mod-update.ps1') -Raw
        $validator = Get-Content -LiteralPath (Join-Path $scriptRoot 'Test-ModUpdateCandidate.ps1') -Raw
        $runner | Should -Match 'function Invoke-LocalizationWorkset'
        $runner | Should -Match 'New-LocalizationWorkset\.ps1'
        $runner | Should -Match 'Apply-LocalizationWorkset\.ps1'
        $runner | Should -Not -Match 'Write-ByteFile\s+-Path\s+\$worktreeFile\s+-Bytes\s+\$mergedRawBytes'
        $runner | Should -Match 'Write-ByteFile\s+-Path\s+\$destination\s+-Bytes\s+\(Read-FileBytesWithHeartbeat -Path \$mergedPath\)'
        $runner | Should -Match '(?s)Suspend-Stage -State \$State -Context \$stage -Result ''waiting-input''.*?-OutputStage ''localization-workset'''
        $validator | Should -Match "Add-ValidationCheck -Name 'localization-workset-boundary'"
        $validator | Should -Match 'replacementBase64'
        $validator | Should -Match 'immutableContractSha256'
        $validator | Should -Match 'outside approved localization workset edits'
        $validator | Should -Match '-not \[string\]::Equals\(\[string\]\$workset\.apply\.status, ''applied''\)'
        $validator | Should -Match 'Test-LocalizationWorksetReceipt\.ps1'
        $runner | Should -Match 'Localization workset SHA-256'
        $runner | Should -Match 'Localization workset deletion receipt SHA-256'
        $runner | Should -Match 'restore the pinned validator before resuming'
    }

    # Scenario: Candidate validation passed, and the process may stop before, during, or after deleting the transient workset JSON.
    # Purpose: Finalize deletion with a recoverable receipt and bind that evidence into the validation report and completed-stage SHA.
    It 'UnitT55_FinalizesWorksetDeletionEvidenceIdempotently' {
        $finalizer = Join-Path $scriptRoot 'Finalize-LocalizationWorksetEvidence.ps1'
        Test-Path -LiteralPath $finalizer -PathType Leaf | Should -Be $true
        $runRoot = Join-Path $TestDrive 'workset-finalization'
        $artifacts = Join-Path $runRoot 'artifacts'
        $reviewArtifacts = Join-Path $runRoot 'review-artifacts'
        New-Item -ItemType Directory -Path $artifacts, $reviewArtifacts -Force | Out-Null
        $worksetPath = Join-Path $reviewArtifacts 'localization-workset.json'
        '{"schemaVersion":1}' | Set-Content -LiteralPath $worksetPath -NoNewline
        $worksetSha = (Get-FileHash -LiteralPath $worksetPath -Algorithm SHA256).Hash.ToLowerInvariant()
        $reportPath = Join-Path $artifacts 'validation-report.json'
        [ordered]@{ schemaVersion = 1; result = 'passed'; runId = 'finalization-run' } |
            ConvertTo-Json | Set-Content -LiteralPath $reportPath -NoNewline
        $reportSha = (Get-FileHash -LiteralPath $reportPath -Algorithm SHA256).Hash.ToLowerInvariant()
        $statePath = Join-Path $runRoot 'state.json'
        [ordered]@{
            schemaVersion = 15
            runId = 'finalization-run'
            repositoryRoot = $TestDrive
            statePath = $statePath
            runRoot = $runRoot
            artifactsRoot = $artifacts
            completedStages = @('validate')
            stageTimings = [ordered]@{ validate = [ordered]@{ artifactSha256 = $reportSha } }
            candidateGate = [ordered]@{ status = 'passed'; validationReportPath = $reportPath; validationReportSha256 = $reportSha }
            localizationWorkset = [ordered]@{
                status = 'applied'; path = $worksetPath; sha256 = $worksetSha
                counts = [ordered]@{ unchanged = 1; blocked = 0 }; unitCount = 1; editCount = 0
            }
        } | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $statePath -NoNewline

        $first = & $finalizer -StatePath $statePath -PassThru
        $second = & $finalizer -StatePath $statePath -PassThru
        $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        $report = Get-Content -LiteralPath $reportPath -Raw | ConvertFrom-Json
        $receipt = Get-Content -LiteralPath $first.receiptPath -Raw | ConvertFrom-Json

        $first.result | Should -Be 'passed'
        $second.idempotent | Should -Be $true
        Test-Path -LiteralPath $worksetPath | Should -Be $false
        $receipt.status | Should -Be 'deleted'
        $state.localizationWorkset.deletedBeforePublish | Should -Be $true
        $state.localizationWorkset.deletionReceiptSha256 | Should -Be $first.receiptSha256
        $report.worksetDeletion.receiptSha256 | Should -Be $first.receiptSha256
        $state.candidateGate.validationReportSha256 | Should -Be ((Get-FileHash -LiteralPath $reportPath -Algorithm SHA256).Hash.ToLowerInvariant())
        $state.stageTimings.validate.artifactSha256 | Should -Be $state.candidateGate.validationReportSha256
    }

    # Scenario: The process stops after deleting the workset with a pending receipt, then later stops again after updating the report but before saving state.
    # Purpose: Recover both destructive crash windows without recreating the transient workset or losing the Candidate Gate/report binding.
    It 'UnitT56_RecoversWorksetDeletionAcrossPendingReceiptAndStaleState' {
        $finalizer = Join-Path $scriptRoot 'Finalize-LocalizationWorksetEvidence.ps1'
        $runRoot = Join-Path $TestDrive 'workset-crash-recovery'
        $artifacts = Join-Path $runRoot 'artifacts'
        $reviewArtifacts = Join-Path $runRoot 'review-artifacts'
        New-Item -ItemType Directory -Path $artifacts, $reviewArtifacts -Force | Out-Null
        $worksetPath = Join-Path $reviewArtifacts 'localization-workset.json'
        '{"schemaVersion":1}' | Set-Content -LiteralPath $worksetPath -NoNewline
        $worksetSha = (Get-FileHash -LiteralPath $worksetPath -Algorithm SHA256).Hash.ToLowerInvariant()
        $reportPath = Join-Path $artifacts 'validation-report.json'
        [ordered]@{ schemaVersion = 1; result = 'passed'; runId = 'crash-recovery-run' } |
            ConvertTo-Json | Set-Content -LiteralPath $reportPath -NoNewline
        $reportSha = (Get-FileHash -LiteralPath $reportPath -Algorithm SHA256).Hash.ToLowerInvariant()
        $statePath = Join-Path $runRoot 'state.json'
        [ordered]@{
            schemaVersion = 15; runId = 'crash-recovery-run'; statePath = $statePath; runRoot = $runRoot; artifactsRoot = $artifacts
            completedStages = @('validate'); stageTimings = [ordered]@{ validate = [ordered]@{ artifactSha256 = $reportSha } }
            candidateGate = [ordered]@{ status = 'passed'; validationReportPath = $reportPath; validationReportSha256 = $reportSha }
            localizationWorkset = [ordered]@{ status = 'applied'; path = $worksetPath; sha256 = $worksetSha }
        } | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $statePath -NoNewline
        $receiptPath = Join-Path $artifacts 'localization-workset-deletion-receipt.json'
        [ordered]@{
            schemaVersion = 1; workflowSchemaVersion = 15; runId = 'crash-recovery-run'; status = 'pending'
            worksetPath = $worksetPath; worksetSha256 = $worksetSha
            validationReportPath = $reportPath; validationReportBeforeDeletionSha256 = $reportSha; createdAt = [DateTimeOffset]::UtcNow.ToString('o')
        } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $receiptPath -NoNewline

        $tamperedReceipt = Get-Content -LiteralPath $receiptPath -Raw | ConvertFrom-Json -AsHashtable
        $tamperedReceipt.validationReportBeforeDeletionSha256 = '0' * 64
        $tamperedReceipt | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $receiptPath -NoNewline
        { & $finalizer -StatePath $statePath -PassThru } | Should -Throw '*Candidate Gate report*'
        Test-Path -LiteralPath $worksetPath -PathType Leaf | Should -Be $true
        $tamperedReceipt.validationReportBeforeDeletionSha256 = $reportSha
        $tamperedReceipt | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $receiptPath -NoNewline
        [IO.File]::Delete($worksetPath)

        $pendingRecovery = & $finalizer -StatePath $statePath -PassThru
        $receipt = Get-Content -LiteralPath $receiptPath -Raw | ConvertFrom-Json -AsHashtable
        $pendingRecovery.result | Should -Be 'passed'
        $receipt.status | Should -Be 'deleted'

        $staleState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json -AsHashtable
        $null = $staleState.localizationWorkset.Remove('deletedBeforePublish')
        $null = $staleState.localizationWorkset.Remove('deletedSha256')
        $null = $staleState.localizationWorkset.Remove('deletionReceiptPath')
        $null = $staleState.localizationWorkset.Remove('deletionReceiptSha256')
        $null = $staleState.candidateGate.Remove('localizationWorksetDeletionReceiptSha256')
        $staleState.candidateGate.validationReportSha256 = $reportSha
        $staleState.stageTimings.validate.artifactSha256 = $reportSha
        $staleState | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $statePath -NoNewline

        $stateRecovery = & $finalizer -StatePath $statePath -PassThru
        $recoveredState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json -AsHashtable
        $stateRecovery.result | Should -Be 'passed'
        $recoveredState.localizationWorkset.deletedBeforePublish | Should -Be $true
        $recoveredState.candidateGate.validationReportSha256 | Should -Be ((Get-FileHash -LiteralPath $reportPath -Algorithm SHA256).Hash.ToLowerInvariant())
        $recoveredState.stageTimings.validate.artifactSha256 | Should -Be $recoveredState.candidateGate.validationReportSha256
    }

    # Scenario: StatePath or one of its parents is replaced by a reparse point before finalization starts.
    # Purpose: Reject physical indirection before the first state read and bind the state to its actual run-root tuple.
    It 'UnitT57_ValidatesThePhysicalStateTupleBeforeReadingIt' {
        $finalizer = Get-Content -LiteralPath (Join-Path $scriptRoot 'Finalize-LocalizationWorksetEvidence.ps1') -Raw

        $finalizer | Should -Match '(?s)\$stateFull = \[IO\.Path\]::GetFullPath\(\$StatePath\).*Assert-NoReparsePath -Path \$stateFull -Root \(\[IO\.Path\]::GetPathRoot\(\$stateFull\)\) -Label ''Schema 15 state''.*\$state = Get-Content'
        $expectedStateGuard = 'Assert-NoReparsePath -Path $stateFull -Root ([IO.Path]::GetPathRoot($stateFull)) -Label ''Schema 15 state'' -ComparisonRoot (Split-Path -Parent $stateFull)'
        $finalizer | Should -Match ([regex]::Escape($expectedStateGuard))
        $finalizer | Should -Match '(?s)GetFullPath\(\[string\]\$state\.runRoot\)\)\.Equals\(.*?Get-PortablePathComparison'
        $finalizer | Should -Match '(?s)GetFullPath\(\[string\]\$state\.statePath\)\)\.Equals\(.*?Get-PortablePathComparison'
    }

    # Scenario: a case-only path variant is tested on the current test volume.
    # Purpose: Treat aliases as identical on case-insensitive filesystems and distinct on case-sensitive filesystems.
    It 'UnitT59_UsesPlatformAppropriatePathContainmentComparison' {
        $finalizer = Get-Content -LiteralPath (Join-Path $scriptRoot 'Finalize-LocalizationWorksetEvidence.ps1') -Raw
        $pathSafety = Get-Content -LiteralPath (Join-Path $scriptRoot 'PathSafety.psm1') -Raw

        $finalizer | Should -Match '(?s)function Assert-ContainedPath.*?\$comparison = Get-PortablePathComparison.*?StartsWith\(\$rootFull \+ \[IO\.Path\]::DirectorySeparatorChar, \$comparison\)'
        $finalizer | Should -Match '(?s)function Assert-NoReparsePath.*?\$comparison = Get-PortablePathComparison.*?Equals\(\$rootFull, \$comparison\).*?StartsWith\(\$rootPrefix, \$comparison\)'
        Import-Module (Join-Path $scriptRoot 'PathSafety.psm1') -Force
        $probeParent = Join-Path $TestDrive 'filesystem-case-probe'
        $probeRoot = Join-Path $probeParent 'CaseRoot'
        [void][IO.Directory]::CreateDirectory($probeRoot)
        $caseVariant = Join-Path $probeParent 'caseRoot'
        $filesystemIsCaseInsensitive = [IO.Directory]::Exists($caseVariant)
        $comparison = Get-PortablePathComparison -Root $probeRoot -Purpose Containment
        $comparisonStart = $pathSafety.IndexOf('function Get-PortablePathComparison')
        $comparisonEnd = $pathSafety.IndexOf('function Resolve-PortableContainedPath', $comparisonStart)
        $comparisonStart | Should -BeGreaterOrEqual 0
        $comparisonEnd | Should -BeGreaterThan $comparisonStart
        $comparisonFunction = $pathSafety.Substring($comparisonStart, $comparisonEnd - $comparisonStart)

        $probeRoot.Equals($caseVariant, $comparison) | Should -Be $filesystemIsCaseInsensitive
        $comparison | Should -Be $(if ($filesystemIsCaseInsensitive) {
                [StringComparison]::OrdinalIgnoreCase
            }
            else {
                [StringComparison]::Ordinal
            })
        $comparisonFunction | Should -Match '\.casecheck-'
        $comparisonFunction | Should -Match '\[IO\.File\]::Delete'
        $comparisonFunction | Should -Match "ParameterSetName -ceq 'ExistingPaths'"
        $comparisonFunction | Should -Match 'GetFileSystemEntries'
        $comparisonFunction | Should -Not -Match 'while \(-not \[IO\.Directory\]::Exists\(\$candidate\)\)'
        $comparisonFunction | Should -Not -Match 'Get-PortablePlatformName'
    }

    It 'UnitT60_UsesPlatformAppropriatePathContainmentInTheApplier' {
        $applier = Get-Content -LiteralPath (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -Raw

        $applier | Should -Match '(?s)function Assert-ContainedPath.*?\$comparison = Get-PortablePathComparison.*?StartsWith\(\$rootFull \+ \[IO\.Path\]::DirectorySeparatorChar, \$comparison\)'
        $applier | Should -Match '(?s)function Assert-NoReparsePath.*?\$comparison = Get-PortablePathComparison.*?Equals\(\$rootFull, \$comparison\)'
    }

    It 'UnitT61_UsesPlatformAppropriatePathContainmentAcrossTheWorkflow' {
        foreach ($name in @(
            'New-LocalizationWorkset.ps1', 'Apply-LocalizationWorkset.ps1',
            'Test-LocalizationWorksetReceipt.ps1', 'Finalize-LocalizationWorksetEvidence.ps1',
            'Test-ModUpdateCandidate.ps1', 'Test-SourceReceipt.ps1',
            'Receive-NexusMainFile.ps1', 'Test-ReferenceIntegrity.ps1',
            'mod-update.ps1', 'Finalize-ModUpdateMerge.ps1', 'SharedCoordinationLock.psm1'
        )) {
            $content = Get-Content -LiteralPath (Join-Path $scriptRoot $name) -Raw
            $content | Should -Match 'Get-PortablePathComparison' -Because "$name must use the shared platform-aware physical path comparison."
        }

        $expander = Get-Content -LiteralPath (Join-Path $scriptRoot 'Expand-Schema14Reference.ps1') -Raw
        # The expander's outside-the-Skill check uses the Skill root's actual
        # filesystem semantics, so aliases cannot escape on case-insensitive volumes.
        $expander | Should -Match '\$pathComparison = Get-PortablePathComparison -Paths @\(\$resolvedSkillRoot, \$resolvedOutputRoot\) -Purpose Exclusion'
        $expander | Should -Not -Match 'exclusion always ignores case'
    }

    # Scenario: review-artifacts is swapped for a junction after validation and before transient workset deletion.
    # Purpose: Prevent finalization from deleting or writing through any reparse component outside the physical run root.
    It 'InterT58_RejectsAReparseParentBeforeWorksetDeletion' {
        $finalizer = Join-Path $scriptRoot 'Finalize-LocalizationWorksetEvidence.ps1'
        $runRoot = Join-Path $TestDrive 'workset-deletion-reparse'
        $artifacts = Join-Path $runRoot 'artifacts'
        $reviewArtifacts = Join-Path $runRoot 'review-artifacts'
        New-Item -ItemType Directory -Path $artifacts, $reviewArtifacts -Force | Out-Null
        $worksetPath = Join-Path $reviewArtifacts 'localization-workset.json'
        '{"schemaVersion":1}' | Set-Content -LiteralPath $worksetPath -NoNewline
        $worksetSha = (Get-FileHash -LiteralPath $worksetPath -Algorithm SHA256).Hash.ToLowerInvariant()
        $reportPath = Join-Path $artifacts 'validation-report.json'
        [ordered]@{ schemaVersion = 1; result = 'passed'; runId = 'deletion-reparse-run' } |
            ConvertTo-Json | Set-Content -LiteralPath $reportPath -NoNewline
        $reportSha = (Get-FileHash -LiteralPath $reportPath -Algorithm SHA256).Hash.ToLowerInvariant()
        $statePath = Join-Path $runRoot 'state.json'
        [ordered]@{
            schemaVersion = 15; runId = 'deletion-reparse-run'; statePath = $statePath; runRoot = $runRoot; artifactsRoot = $artifacts
            completedStages = @('validate'); stageTimings = [ordered]@{ validate = [ordered]@{ artifactSha256 = $reportSha } }
            candidateGate = [ordered]@{ status = 'passed'; validationReportPath = $reportPath; validationReportSha256 = $reportSha }
            localizationWorkset = [ordered]@{ status = 'applied'; path = $worksetPath; sha256 = $worksetSha }
        } | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $statePath -NoNewline

        $outside = Join-Path $TestDrive 'workset-deletion-outside'
        Move-Item -LiteralPath $reviewArtifacts -Destination $outside
        New-TestReparsePoint -Path $reviewArtifacts -Target $outside | Out-Null

        { & $finalizer -StatePath $statePath -PassThru } | Should -Throw '*reparse*'
        Test-Path -LiteralPath (Join-Path $outside 'localization-workset.json') -PathType Leaf | Should -Be $true
    }
}

Describe 'Localization sidecar directory identity' {
    It 'UnitT29_RejectsSidecarAbsenceInRedirectedDirectory' {
        Import-Module (Join-Path $PSScriptRoot '../skills/auto-update-darktide-mod/scripts/LocalizationWorksetContract.psm1') -Force
        $stage = Join-Path $TestDrive 'stage'
        $parent = Join-Path $stage 'scripts/mods'
        $outside = Join-Path $TestDrive 'outside'
        $null = New-Item -ItemType Directory -Path $parent, $outside -Force
        $relativeSidecar = 'scripts/mods/Example/Example_localization_zh-tw.lua'
        $linkType = if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }
        $null = New-Item -ItemType $linkType -Path (Join-Path $parent 'Example') -Target $outside
        Test-LocalizationWorksetStagedSidecarAbsent -StagingRoot $stage -RelativeSidecar $relativeSidecar |
            Should -BeFalse
    }
}

Describe 'Execution proof workset and independent receipt' -Tag 'ExecutionRuntime' {
    BeforeAll {
        . "$PSScriptRoot/LocalizationExecutionFixtureSupport.ps1"
        $runtime = @{}
        if ($ExecutionTestRuntime) {
            $runtime = $ExecutionTestRuntime.Clone()
        } else {
            $runtime.SyntaxCompilerForTest = { 'valid' }
        }
        $fixtureEngine = $null
        if (-not $ExecutionTestRuntime -or $null -ne $ExecutionFixtureRecords) {
            $fixtureEngine = New-LocalizationExecutionFixtureEngine -FixtureDirectory "$PSScriptRoot/fixtures/localization-execution" -Runtime $ExecutionTestRuntime -Records $ExecutionFixtureRecords
        }
        if ($runtime.ContainsKey('ExecutionEngineForTest')) { $runtime.Remove('ExecutionEngineForTest') }
        $scripts = "$PSScriptRoot/../skills/auto-update-darktide-mod/scripts"
        Import-Module "$scripts/LocalizationWorksetContract.psm1" -Force
        function New-ExecutionFixture([string] $OldSource, [string] $NewSource) {
            . "$PSScriptRoot/TestSupport.ps1"
            $repo = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            New-TestTranslationRepositoryTemplate -RepositoryRoot $repo
            $mod = Join-Path $repo 'mods/Spec'
            $stage = Join-Path $repo 'staging/localization-workset-input/Spec'
            $review = Join-Path $repo 'review-artifacts'
            $null = New-Item -Force -ItemType Directory -Path $mod,$stage,$review
            if ($PSBoundParameters.ContainsKey('OldSource')) {
                [IO.File]::WriteAllText("$mod/Spec_localization.lua", $OldSource)
                [IO.File]::WriteAllText("$stage/Spec_localization.lua", $NewSource)
            }
            else {
                Copy-Item "$PSScriptRoot/fixtures/localization-execution/old.lua" "$mod/Spec_localization.lua"
                Copy-Item "$PSScriptRoot/fixtures/localization-execution/new.lua" "$stage/Spec_localization.lua"
            }
            git -C $repo add mods
            git -C $repo commit --quiet -m base
            $path = "$review/localization-workset.json"
            @{ RepositoryRoot=$repo; BaseOid=(git -C $repo rev-parse HEAD); ModRelativePath='mods/Spec'; StagingModPath=$stage; OutputPath=$path }
        }
    }
    BeforeEach { Set-LocalizationExecutionTestContext -Engine $fixtureEngine -Pin $null }

    It 'InterT743Fix18_Shared approved text matches the legacy validated raw bytes: <Case>' -TestCases @(
        @{ Case='lf-mixed-leading-space'; Style='lf'; Expression=('  ("first" ..' + "`r`n" + '"second")' + "`n") }
        @{ Case='crlf-nbsp-mixed'; Style='crlf'; Expression=([string][char]0x00a0 + '("first" ..' + "`n" + '"second")' + "`r`n") }
        @{ Case='lf-tab-single-line'; Style='lf'; Expression=("`t" + '"單行"' + "`r`n") }
        @{ Case='crlf-literal'; Style='crlf'; Expression=('"literal"') }
    ) {
        $contract = Get-Module LocalizationWorksetContract | Select-Object -First 1
        $legacy = & $contract {
            param($Text, $Style)
            $normalized = ConvertTo-NewlineStyle -Text $Text -NewlineStyle $Style
            Test-SafeLuaExpression -Expression $normalized -SyntaxCompilerForTest { 'valid' }
        } $Expression $Style
        $shared = Get-LocalizationApprovedExpressionText -Text $Expression -NewlineStyle $Style
        $validated = & $contract {
            param($Text)
            Test-SafeLuaExpression -Expression $Text -SyntaxCompilerForTest { 'valid' }
        } $shared
        $utf8 = [Text.UTF8Encoding]::new($false, $true)
        [Convert]::ToBase64String($utf8.GetBytes($shared)) | Should -BeExactly ([Convert]::ToBase64String($utf8.GetBytes($legacy.raw)))
        [Convert]::ToBase64String($utf8.GetBytes($validated.raw)) | Should -BeExactly ([Convert]::ToBase64String($utf8.GetBytes($legacy.raw)))
        $validated.canonical | Should -BeExactly $legacy.canonical
    }

    It 'InterT743Fix17F1_Preserves execution-proven NEW bytes with <Translation>' -TestCases @(
        @{ Translation='an upstream translation'; ZhTw=', ["zh-tw"]="upstream"' }
        @{ Translation='no upstream translation'; ZhTw='' }
    ) {
        $old = 'return {entry={en="Old"}}'
        $new = 'local text=require("scripts/utilities/ui/text"); return {entry={en="New"' + $ZhTw + '}}'
        $fixture = New-ExecutionFixture -OldSource $old -NewSource $new
        (& "$scripts/New-LocalizationWorkset.ps1" @fixture @runtime -PassThru).outcome | Should -BeExactly 'ready'
        $work = Get-Content -Raw $fixture.OutputPath | ConvertFrom-Json -AsHashtable
        $work.new.coverage.executionProof.outputSha256 | Should -Match '^[a-f0-9]{64}$'
        $unit = $work.units | Where-Object key -CEQ entry
        $unit.action | Should -BeExactly 'AI_REQUIRED'
        $unit.reviewStatus = 'preserved'
        $unit.suggestedZhTwExpression = $null
        $work | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $fixture.OutputPath -Encoding utf8
        $merged = Join-Path $fixture.StagingModPath 'Spec_localization.lua'
        $raw = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
        Copy-Item -LiteralPath $merged -Destination $raw
        (& "$scripts/Apply-LocalizationWorkset.ps1" -WorksetPath $fixture.OutputPath @runtime -PassThru).result | Should -BeExactly 'passed'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($merged)) | Should -BeExactly ([Convert]::ToBase64String([IO.File]::ReadAllBytes($raw)))
        $receipt = @{ WorksetPath=$fixture.OutputPath; NewPath=$raw; MergedPath=$merged; RepositoryRoot=$fixture.RepositoryRoot
            ExpectedBaseOid=$fixture.BaseOid; ExpectedModRelativePath=$fixture.ModRelativePath }
        (& "$scripts/Test-LocalizationWorksetReceipt.ps1" @receipt @runtime -PassThru).result | Should -BeExactly 'passed'
    }

    It 'InterT743Fix17F1_Rejects preserved review with a non-null suggestion' {
        $old = 'return {entry={en="Old"}}'
        $new = 'local text=require("scripts/utilities/ui/text"); return {entry={en="New", ["zh-tw"]="upstream"}}'
        $fixture = New-ExecutionFixture -OldSource $old -NewSource $new
        (& "$scripts/New-LocalizationWorkset.ps1" @fixture @runtime -PassThru).outcome | Should -BeExactly 'ready'
        $work = Get-Content -Raw $fixture.OutputPath | ConvertFrom-Json -AsHashtable
        $unit = $work.units | Where-Object key -CEQ entry
        $unit.reviewStatus = 'preserved'
        $unit.suggestedZhTwExpression = '"replacement"'
        $work | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $fixture.OutputPath -Encoding utf8
        { & "$scripts/Apply-LocalizationWorkset.ps1" -WorksetPath $fixture.OutputPath @runtime -PassThru } |
            Should -Throw '*AI_REQUIRED localization unit is not approved*'
    }

    It 'InterT743Fix17F2_Normalizes <NewStyle> NEW with <SuggestionStyle> approved expression' -TestCases @(
        @{ NewStyle='crlf'; SuggestionStyle='lf'; Newline="`r`n"; SuggestionNewline="`n" }
        @{ NewStyle='lf'; SuggestionStyle='crlf'; Newline="`n"; SuggestionNewline="`r`n" }
        @{ NewStyle='crlf'; SuggestionStyle='single-line'; Newline="`r`n"; SuggestionNewline=' ' }
    ) {
        $old = 'return {entry={en="Old"}}'
        $new = ('local text=require("scripts/utilities/ui/text");' + "`n" + 'return {entry={en=("New " ..' + "`n" + '"source"), ["zh-tw"]="upstream"}}' + "`n").Replace("`n", $Newline)
        $expression = '("translated " ..' + $SuggestionNewline + '"text")'
        $fixture = New-ExecutionFixture -OldSource $old -NewSource $new
        (& "$scripts/New-LocalizationWorkset.ps1" @fixture @runtime -PassThru).outcome | Should -BeExactly 'ready'
        $work = Get-Content -Raw $fixture.OutputPath | ConvertFrom-Json -AsHashtable
        $work.new.newline | Should -BeExactly $NewStyle
        $work.new.coverage.executionProof.outputSha256 | Should -Match '^[a-f0-9]{64}$'
        $unit = $work.units | Where-Object key -CEQ entry
        $unit.action | Should -BeExactly 'AI_REQUIRED'
        $unit.reviewStatus = 'approved'
        $unit.suggestedZhTwExpression = $expression
        $work | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $fixture.OutputPath -Encoding utf8
        $merged = Join-Path $fixture.StagingModPath 'Spec_localization.lua'
        $raw = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
        Copy-Item -LiteralPath $merged -Destination $raw
        (& "$scripts/Apply-LocalizationWorkset.ps1" -WorksetPath $fixture.OutputPath @runtime -PassThru).result | Should -BeExactly 'passed'
        $expected = $expression.Replace("`r`n", "`n").Replace("`n", $Newline)
        [IO.File]::ReadAllText($merged).Contains($expected) | Should -BeTrue
        $receipt = @{ WorksetPath=$fixture.OutputPath; NewPath=$raw; MergedPath=$merged; RepositoryRoot=$fixture.RepositoryRoot
            ExpectedBaseOid=$fixture.BaseOid; ExpectedModRelativePath=$fixture.ModRelativePath }
        (& "$scripts/Test-LocalizationWorksetReceipt.ps1" @receipt @runtime -PassThru).result | Should -BeExactly 'passed'
        $executionRuntime = $runtime.Clone()
        if ($executionRuntime.ContainsKey('SyntaxCompilerForTest')) { $executionRuntime.Remove('SyntaxCompilerForTest') }
        $executed = Invoke-LuaLocalizationExecution -Bytes ([IO.File]::ReadAllBytes($merged)) @executionRuntime
        $executed.succeeded | Should -BeTrue
        $executed.output.units['return/entry']['zh-tw'] | Should -BeExactly 'translated text'
    }

    It 'InterT743Fix18_Trimmed <Whitespace> suggestion survives <NewStyle> NEW' -TestCases @(
        @{ NewStyle='lf'; Newline="`n"; Whitespace='trailing LF'; Prefix=''; Suffix="`n" }
        @{ NewStyle='lf'; Newline="`n"; Whitespace='leading space'; Prefix='  '; Suffix='' }
        @{ NewStyle='crlf'; Newline="`r`n"; Whitespace='trailing CRLF'; Prefix=''; Suffix="`r`n" }
        @{ NewStyle='crlf'; Newline="`r`n"; Whitespace='leading space'; Prefix='  '; Suffix='' }
    ) {
        $old = 'return {entry={en="Old"}}'
        $new = ('local text=require("scripts/utilities/ui/text");' + "`n" + 'return {entry={en=("New " ..' + "`n" + '"source"), ["zh-tw"]="upstream"}}' + "`n").Replace("`n", $Newline)
        $expression = $Prefix + '("translated " ..' + $Newline + '"text")' + $Suffix
        $fixture = New-ExecutionFixture -OldSource $old -NewSource $new
        (& "$scripts/New-LocalizationWorkset.ps1" @fixture @runtime -PassThru).outcome | Should -BeExactly 'ready'
        $work = Get-Content -Raw $fixture.OutputPath | ConvertFrom-Json -AsHashtable
        $work.new.newline | Should -BeExactly $NewStyle
        $unit = $work.units | Where-Object key -CEQ entry
        $unit.action | Should -BeExactly 'AI_REQUIRED'
        $unit.reviewStatus = 'approved'
        $unit.suggestedZhTwExpression = $expression
        $work | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $fixture.OutputPath -Encoding utf8
        $merged = Join-Path $fixture.StagingModPath 'Spec_localization.lua'
        $raw = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
        Copy-Item -LiteralPath $merged -Destination $raw
        (& "$scripts/Apply-LocalizationWorkset.ps1" -WorksetPath $fixture.OutputPath @runtime -PassThru).result | Should -BeExactly 'passed'
        [IO.File]::ReadAllText($merged).Contains($expression.Trim()) | Should -BeTrue
        $receipt = @{ WorksetPath=$fixture.OutputPath; NewPath=$raw; MergedPath=$merged; RepositoryRoot=$fixture.RepositoryRoot
            ExpectedBaseOid=$fixture.BaseOid; ExpectedModRelativePath=$fixture.ModRelativePath }
        (& "$scripts/Test-LocalizationWorksetReceipt.ps1" @receipt @runtime -PassThru).result | Should -BeExactly 'passed'
        $executionRuntime = $runtime.Clone()
        if ($executionRuntime.ContainsKey('SyntaxCompilerForTest')) { $executionRuntime.Remove('SyntaxCompilerForTest') }
        $executed = Invoke-LuaLocalizationExecution -Bytes ([IO.File]::ReadAllBytes($merged)) @executionRuntime
        $executed.succeeded | Should -BeTrue
        $executed.output.units['return/entry']['zh-tw'] | Should -BeExactly 'translated text'
    }

    It 'InterT743Fix9F3_Apply rejects a changed <Provider> key' -TestCases @(
        @{Provider='mod with whitespace'; Call='mod : localize("mod_key")'; Wrong='mod : localize("wrong_key")'}
        @{Provider='TextUtils'; Call='TextUtils.localize_to_upper("orbit")'; Wrong='TextUtils.localize_to_upper("wrong_key")'}
    ) {
        $prefix = 'local mod=get_mod("fixture"); if not mod then return end; local TextUtils=require("scripts/utilities/ui/text"); '
        $fixture = New-ExecutionFixture -OldSource ($prefix + 'return {entry={en="Old"}}') -NewSource ($prefix + 'return {entry={en=' + $Call + ' .. " source"}}')
        (& "$scripts/New-LocalizationWorkset.ps1" @fixture @runtime -PassThru).outcome | Should -BeExactly 'ready'
        $work = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $unit = $work.units | Where-Object key -CEQ entry
        $unit.reviewStatus = 'approved'
        $unit.suggestedZhTwExpression = $Wrong + ' .. "字面"'
        $work | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $fixture.OutputPath -Encoding utf8
        { & "$scripts/Apply-LocalizationWorkset.ps1" -WorksetPath $fixture.OutputPath @runtime -PassThru } |
            Should -Throw '*token structure differs*'
    }

    It 'InterT743Fix9F3_Receipt rejects a changed <Provider> key and accepts literal-only edits' -TestCases @(
        @{Provider='mod with whitespace'; Call='mod : localize("mod_key")'; Wrong='mod : localize("wrong_key")'}
        @{Provider='TextUtils'; Call='TextUtils.localize_to_upper("orbit")'; Wrong='TextUtils.localize_to_upper("wrong_key")'}
    ) {
        $prefix = 'local mod=get_mod("fixture"); if not mod then return end; local TextUtils=require("scripts/utilities/ui/text"); '
        $fixture = New-ExecutionFixture -OldSource ($prefix + 'return {entry={en="Old"}}') -NewSource ($prefix + 'return {entry={en=' + $Call + ' .. " source"}}')
        (& "$scripts/New-LocalizationWorkset.ps1" @fixture @runtime -PassThru).outcome | Should -BeExactly 'ready'
        $work = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $unit = $work.units | Where-Object key -CEQ entry
        $unit.reviewStatus = 'approved'
        $unit.suggestedZhTwExpression = $Call + ' .. "字面"'
        $work | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $fixture.OutputPath -Encoding utf8
        $merged = Join-Path $fixture.StagingModPath 'Spec_localization.lua'
        $raw = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
        Copy-Item -LiteralPath $merged -Destination $raw
        (& "$scripts/Apply-LocalizationWorkset.ps1" -WorksetPath $fixture.OutputPath @runtime -PassThru).result | Should -BeExactly 'passed'
        $receipt = @{ WorksetPath=$fixture.OutputPath; NewPath=$raw; MergedPath=$merged; RepositoryRoot=$fixture.RepositoryRoot
            ExpectedBaseOid=$fixture.BaseOid; ExpectedModRelativePath=$fixture.ModRelativePath }
        (& "$scripts/Test-LocalizationWorksetReceipt.ps1" @receipt @runtime -PassThru).result | Should -BeExactly 'passed'
        $work = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        ($work.units | Where-Object key -CEQ entry).suggestedZhTwExpression = $Wrong + ' .. "字面"'
        # Forge a self-consistent receipt and OUTPUT, so rejection cannot be due
        # merely to an obsolete output hash or a mismatched edit receipt.
        $text = [IO.File]::ReadAllText($merged).Replace($Call + ' .. "字面"', $Wrong + ' .. "字面"')
        $outputBytes = [Text.UTF8Encoding]::new($false).GetBytes($text)
        [IO.File]::WriteAllBytes($merged, $outputBytes)
        $work.apply.outputSize = $outputBytes.Length
        $work.apply.outputSha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($outputBytes)).ToLowerInvariant()
        foreach ($edit in $work.apply.edits) {
            $replacement = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($edit.replacementBase64))
            $replacementBytes = [Text.Encoding]::UTF8.GetBytes($replacement.Replace($Call, $Wrong))
            $edit.replacementBase64 = [Convert]::ToBase64String($replacementBytes)
            $edit.replacementSha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($replacementBytes)).ToLowerInvariant()
        }
        $review = @($work.units | ForEach-Object { [ordered]@{unitId=$_.unitId; reviewStatus=$_.reviewStatus; suggestedZhTwExpression=$_.suggestedZhTwExpression} })
        $bytes = [Text.UTF8Encoding]::new($false, $true).GetBytes(($review | ConvertTo-Json -Depth 10 -Compress))
        $work.apply.reviewContractSha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        $work | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $fixture.OutputPath -Encoding utf8
        { & "$scripts/Test-LocalizationWorksetReceipt.ps1" @receipt @runtime -PassThru } | Should -Throw '*token structure differs*'
    }

    It 'InterT743Fix9F1_New blocks a replaced mod and an unprovable nested lookup (<Binding>)' -TestCases @(
        @{Binding='table'}, @{Binding='metatable'}
    ) {
        $replacement = if ($Binding -ceq 'table') { 'mod={localize=function(self,k) return "BAD" end}; ' }
            else { 'mod=setmetatable({}, {__index=function(t,k) return function(self,key) return "BAD" end end}); ' }
        $source = 'local mod=get_mod("fixture"); if not mod then return end; ' + $replacement +
            'return {entry={en=string.upper(mod:localize("loc_x")) .. " english"}}'
        $fixture = New-ExecutionFixture -OldSource $source -NewSource $source
        $created = & "$scripts/New-LocalizationWorkset.ps1" @fixture @runtime -PassThru
        $created.outcome | Should -BeExactly 'technical-block'
    }

    It 'InterT743Fix9F1_Apply rejects an unprovable approved mod expression' {
        $prefix = 'local mod=get_mod("fixture"); if not mod then return end; '
        $fixture = New-ExecutionFixture -OldSource ($prefix + 'return {entry={en="old"}}') -NewSource ($prefix + 'return {entry={en=mod:localize("loc_x") .. " source"}}')
        (& "$scripts/New-LocalizationWorkset.ps1" @fixture @runtime -PassThru).outcome | Should -BeExactly 'ready'
        $work = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $unit = $work.units | Where-Object key -CEQ entry
        $unit.reviewStatus = 'approved'
        $unit.suggestedZhTwExpression = 'string.upper(mod:localize("loc_x")) .. " translated"'
        $work | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $fixture.OutputPath -Encoding utf8
        { & "$scripts/Apply-LocalizationWorkset.ps1" -WorksetPath $fixture.OutputPath @runtime -PassThru } |
            Should -Throw '*unproven mod:localize*'
    }

    It 'InterT743Fix9F1_Receipt rejects a forged mod lookup with a structured reason (<Binding>)' -TestCases @(
        @{Binding='table'}, @{Binding='metatable'}
    ) {
        $prefix = 'local mod=get_mod("fixture"); if not mod then return end; local text=require("scripts/utilities/ui/text"); '
        $source = $prefix + 'return {entry={en="source"}}'
        $fixture = New-ExecutionFixture -OldSource $source -NewSource $source
        (& "$scripts/New-LocalizationWorkset.ps1" @fixture @runtime -PassThru).outcome | Should -BeExactly 'ready'
        $work = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $unit = $work.units | Where-Object key -CEQ entry
        $unit.reviewStatus = 'approved'
        $unit.suggestedZhTwExpression = '"translated"'
        $work | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $fixture.OutputPath -Encoding utf8
        $merged = Join-Path $fixture.StagingModPath 'Spec_localization.lua'
        $raw = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
        Copy-Item -LiteralPath $merged -Destination $raw
        (& "$scripts/Apply-LocalizationWorkset.ps1" -WorksetPath $fixture.OutputPath @runtime -PassThru).result | Should -BeExactly 'passed'
        $work = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $malicious = 'string.upper(mod:localize("loc_x")) .. " translated"'
        ($work.units | Where-Object key -CEQ entry).suggestedZhTwExpression = $malicious
        $replacement = if ($Binding -ceq 'table') { 'mod={localize=function(self,k) return "BAD" end}; ' }
            else { 'mod=setmetatable({}, {__index=function(t,k) return function(self,key) return "BAD" end end}); ' }
        $text = [IO.File]::ReadAllText($merged).Replace('return {entry=', $replacement + 'return {entry=').Replace('"translated"', $malicious)
        [IO.File]::WriteAllText($merged, $text, [Text.UTF8Encoding]::new($false))
        $review = @($work.units | ForEach-Object { [ordered]@{unitId=$_.unitId; reviewStatus=$_.reviewStatus; suggestedZhTwExpression=$_.suggestedZhTwExpression} })
        $bytes = [Text.UTF8Encoding]::new($false, $true).GetBytes(($review | ConvertTo-Json -Depth 10 -Compress))
        $work.apply.reviewContractSha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        $work | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $fixture.OutputPath -Encoding utf8
        $receipt = @{ WorksetPath=$fixture.OutputPath; NewPath=$raw; MergedPath=$merged; RepositoryRoot=$fixture.RepositoryRoot
            ExpectedBaseOid=$fixture.BaseOid; ExpectedModRelativePath=$fixture.ModRelativePath }
        { & "$scripts/Test-LocalizationWorksetReceipt.ps1" @receipt @runtime -PassThru } | Should -Throw '*execution_survival_failed:entry*'
    }

    It 'InterT743Fix9F1_Apply plan rejects an unprovable approved mod lookup' {
        $source = 'local mod=get_mod("fixture"); if not mod then return end; mod={localize=function(self,k) return "BAD" end}; ' +
            'return {entry={en=string.upper(mod:localize("loc_x")) .. " english"}}'
        $bytes = [Text.Encoding]::UTF8.GetBytes($source)
        $document = Get-LuaLocalizationDocument -SourceId 'test' -Bytes $bytes @runtime
        $unit = $document.units[0]
        $unit.blockedReason = $null
        $workset = [ordered]@{ new=[ordered]@{newline=$document.newline}; units=@([ordered]@{
            unitId=$unit.unitId; action='AI_REQUIRED'; reviewStatus='approved'; old=$null; new=$unit
            suggestedZhTwExpression='string.upper(mod:localize("loc_x")) .. " translated"'
        }) }
        { Get-LocalizationWorksetApplyPlan -Workset $workset -Before $document -OriginalBytes $bytes @runtime } |
            Should -Throw '*unprov*mod*'
    }

    # Scenario: A static workset unit receives the outer position fields reserved for generated rows.
    # Purpose: Keep the static immutable-hash projection identical to its existing contract.
    It 'InterT74300_Leaves static immutable hashes independent of generated positions' {
        $static = [ordered]@{
            schemaVersion=1; workflowSchemaVersion=15; generatorVersion=2; baseOid=('a' * 40)
            sourceId='Spec'; modRelativePath='mods/Spec'; old=[ordered]@{}; new=[ordered]@{}; counts=[ordered]@{}
            translationBinding=[ordered]@{
                bindingVersion=1; mode='update'; modelId='fixture-model'; rulesSha256=('a' * 64)
                glossarySha256=('b' * 64); rulesManifest=[object[]]@()
            }
            units=@([ordered]@{
                unitId='static-unit'; sourceId='Spec'; containerPath='$'; key='entry'; occurrence=1
                old=[ordered]@{}; new=[ordered]@{}; changeType='unchanged'; action='NONE'; blockedReason=$null
            })
        }
        $before = Get-ImmutableWorksetContractSha256 $static
        foreach ($field in @('tableOpenByte','tableCloseByte','startByte','lengthByte','fieldStartByte',
                'fieldLengthByte','separatorStartByte','separatorLengthByte')) { $static.units[0][$field] = $null }
        (Get-ImmutableWorksetContractSha256 $static) | Should -BeExactly $before
    }

    # Scenario: Given a symbolic OLD unit and new registration, build a workset.
    # Purpose: Preserve verified originals, request translation for changed English, and exempt new game-localized keys.
    It 'InterT10_Classifies verified rows and writable global translations' {
        $fixture = New-ExecutionFixture
        $result = & "$scripts/New-LocalizationWorkset.ps1" @fixture @runtime -PassThru
        $result.outcome | Should -BeExactly ready
        $work = Get-Content -Raw $fixture.OutputPath | ConvertFrom-Json -AsHashtable
        $work.new.coverage.executionProof.outputSha256 | Should -Match '^[a-f0-9]{64}$'
        ($work.units | Where-Object key -eq button).changeType | Should -BeExactly unchanged
        ($work.units | Where-Object key -eq age).action | Should -BeExactly AI_REQUIRED
        ($work.units | Where-Object key -eq extra).changeType | Should -BeExactly new_key
        ($work.units | Where-Object key -eq extra).action | Should -BeExactly AI_REQUIRED
        ($work.units | Where-Object key -eq planet).action | Should -BeExactly RESTORE_OLD_ZH_TW
    }
    # Scenario: NEW adds a whitelisted require while OLD and NEW keep equal English and both omit zh-tw.
    # Purpose: Execution evidence must retain static missing_zh_tw classification and route the unit through Apply.
    It 'InterT15_Routes execution-proven missing zh-tw through translation' {
        $fixture = New-ExecutionFixture -OldSource 'return { pending={en="Same"} }' `
            -NewSource 'local text=require("scripts/utilities/ui/text"); return { pending={en="Same"} }'
        $result = & "$scripts/New-LocalizationWorkset.ps1" @fixture @runtime -PassThru
        $result.outcome | Should -BeExactly ready
        $work = Get-Content -Raw $fixture.OutputPath | ConvertFrom-Json -AsHashtable
        $work.new.coverage.executionProof.outputSha256 | Should -Match '^[a-f0-9]{64}$'
        $pending = $work.units | Where-Object key -eq pending
        $pending.changeType | Should -BeExactly missing_zh_tw
        $pending.action | Should -BeExactly AI_REQUIRED
        $pending.reviewStatus = 'approved'
        $pending.suggestedZhTwExpression = '"translated"'
        $work | ConvertTo-Json -Depth 40 | Set-Content $fixture.OutputPath -Encoding utf8
        (& "$scripts/Apply-LocalizationWorkset.ps1" -WorksetPath $fixture.OutputPath @runtime -PassThru).result |
            Should -BeExactly passed
        Get-Content (Join-Path $fixture.StagingModPath 'Spec_localization.lua') -Raw | Should -Match '\["zh-tw"\]\s*=\s*"translated"'
    }
    # Scenario: Given a verified pair, replace the required module with an unknown module.
    # Purpose: Retain the original coverage reasons and report the failing execution side.
    It 'InterT20_Reports the unsupported NEW dependency' {
        $fixture = New-ExecutionFixture
        $file = Join-Path $fixture.StagingModPath 'Spec_localization.lua'
        [IO.File]::WriteAllText($file, [IO.File]::ReadAllText($file).Replace('scripts/utilities/ui/text','test/unknown'))
        $result = & "$scripts/New-LocalizationWorkset.ps1" @fixture @runtime -PassThru
        $result.outcome | Should -BeExactly 'technical-block'
        $result.blockers.code | Should -Contain execution_unsupported_require
        $result.blockers.code | Should -Contain document_prelude_unproven
    }
    # Scenario: Given an applied workset, rehash the immutable contract after changing a proof hash.
    # Purpose: Verify independent reconstruction even when the enclosing workset hash is consistent.
    It 'InterT30_Replays OLD NEW and OUTPUT before accepting a receipt' {
        $oldSource = 'local Localize=Localize; return {stable={en=Localize("loc_stable"),["zh-tw"]="saved"},extra={en="Old " .. "extra",["zh-tw"]="舊"}}'
        $newSource = 'local text=require("scripts/utilities/ui/text"); local Localize=Localize; return {stable={en=Localize("loc_stable"),["zh-tw"]="saved"},extra={en="New " .. "extra"}}'
        $fixture = New-ExecutionFixture -OldSource $oldSource -NewSource $newSource
        $null = & "$scripts/New-LocalizationWorkset.ps1" @fixture @runtime -PassThru
        $path = $fixture.OutputPath
        $work = Get-Content -Raw $path | ConvertFrom-Json -AsHashtable
        foreach ($unit in $work.units | Where-Object action -eq AI_REQUIRED) {
            $unit.reviewStatus = 'approved'
            $unit.suggestedZhTwExpression = '"新" .. "額外"'
        }
        $work | ConvertTo-Json -Depth 40 | Set-Content $path -Encoding utf8
        $merged = Join-Path $fixture.StagingModPath 'Spec_localization.lua'
        $raw = Join-Path (Split-Path $path) 'new.lua'
        Copy-Item $merged $raw
        $null = & "$scripts/Apply-LocalizationWorkset.ps1" -WorksetPath $path @runtime -PassThru
        $argsReceipt = @{ WorksetPath=$path; NewPath=$raw; MergedPath=$merged; RepositoryRoot=$fixture.RepositoryRoot
            ExpectedBaseOid=$fixture.BaseOid; ExpectedModRelativePath=$fixture.ModRelativePath }
        (& "$scripts/Test-LocalizationWorksetReceipt.ps1" @argsReceipt @runtime -PassThru).result | Should -BeExactly passed
        $work = Get-Content -Raw $path | ConvertFrom-Json -AsHashtable
        # A pending receipt may exist before its planned OUTPUT reaches staging.
        $work.status = 'applying'
        $work.apply.status = 'pending'
        $work | ConvertTo-Json -Depth 40 | Set-Content $path -Encoding utf8
        Copy-Item $raw $merged -Force
        (& "$scripts/New-LocalizationWorkset.ps1" @fixture @runtime -PassThru).status | Should -BeExactly applying
        (& "$scripts/Apply-LocalizationWorkset.ps1" -WorksetPath $path @runtime -PassThru).result | Should -BeExactly passed
        (& "$scripts/New-LocalizationWorkset.ps1" @fixture @runtime -PassThru).idempotent | Should -BeTrue
        $work = Get-Content -Raw $path | ConvertFrom-Json -AsHashtable
        $work.new.coverage.executionProof.outputSha256 = '0' * 64
        $work.immutableContractSha256 = Get-ImmutableWorksetContractSha256 $work
        $work | ConvertTo-Json -Depth 40 | Set-Content $path -Encoding utf8
        { & "$scripts/Test-LocalizationWorksetReceipt.ps1" @argsReceipt @runtime -PassThru } | Should -Throw '*independently scanned NEW*'
    }
    # Scenario: An applied workset is edited to bind replacement raw NEW bytes with symbolic equality.
    # Purpose: Apply retry and the Candidate Gate's receipt verifier must replay the gate despite matching artifact hashes.
    It 'InterT35_Rejects a rehashed symbolic observation on replay' {
        $old = 'return {entry={en="Same",["zh-tw"]="saved"}}'
        $fixture = New-ExecutionFixture -OldSource $old -NewSource ('local t=require("scripts/utilities/ui/text"); ' + $old)
        $created = & "$scripts/New-LocalizationWorkset.ps1" @fixture @runtime -PassThru
        $created.outcome | Should -BeExactly ready -Because ($created.blockers | ConvertTo-Json -Depth 10 -Compress)
        $path = $fixture.OutputPath
        $merged = Join-Path $fixture.StagingModPath 'Spec_localization.lua'
        $raw = Join-Path (Split-Path $path) 'new.lua'
        Copy-Item $merged $raw
        (& "$scripts/Apply-LocalizationWorkset.ps1" -WorksetPath $path @runtime -PassThru).result | Should -BeExactly passed
        $work = Get-Content -Raw $path | ConvertFrom-Json -AsHashtable
        $work.new.coverage.executionProof.outputSha256 | Should -Match '^[a-f0-9]{64}$'

        $changed = 'local ignored=Localize("loc_dynamic") == "New runtime"; ' + [IO.File]::ReadAllText($raw)
        $bytes = [Text.Encoding]::UTF8.GetBytes($changed)
        [IO.File]::WriteAllBytes($raw, $bytes)
        [IO.File]::WriteAllBytes($merged, $bytes)
        $sha = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        $work.new.sha256 = $sha
        $work.new.size = $bytes.Length
        $work.new.coverageInputBase64 = [Convert]::ToBase64String($bytes)
        $work.old.coverage.Remove('executionProof')
        $work.apply.inputSha256 = $sha
        $work.apply.outputSha256 = $sha
        $work.apply.outputSize = $bytes.Length
        $work.immutableContractSha256 = Get-ImmutableWorksetContractSha256 $work
        $work | ConvertTo-Json -Depth 40 | Set-Content $path -Encoding utf8

        $reason = '*execution_symbol_observation_unsupported:== at main character*'
        { & "$scripts/Apply-LocalizationWorkset.ps1" -WorksetPath $path @runtime -PassThru } | Should -Throw $reason
        $argsReceipt = @{ WorksetPath=$path; NewPath=$raw; MergedPath=$merged; RepositoryRoot=$fixture.RepositoryRoot
            ExpectedBaseOid=$fixture.BaseOid; ExpectedModRelativePath=$fixture.ModRelativePath }
        { & "$scripts/Test-LocalizationWorksetReceipt.ps1" @argsReceipt @runtime -PassThru } | Should -Throw $reason
    }

    # Scenario: A reviewed translation contains a locale lookup and literal text.
    # Purpose: Apply and independent receipt replay accept the approved value and reject later review tampering.
    It 'InterT74320_Replays approved symbolic translations and rejects tampered approvals' {
        $old = 'return { entry = { en = Localize("loc_x") .. " source" } }'
        $new = 'local text=require("scripts/utilities/ui/text"); ' + $old
        $fixture = New-ExecutionFixture -OldSource $old -NewSource $new
        (& "$scripts/New-LocalizationWorkset.ps1" @fixture @runtime -PassThru).outcome | Should -BeExactly ready
        $work = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $unit = $work.units | Where-Object key -CEQ entry
        $unit.action | Should -BeExactly AI_REQUIRED
        $unit.reviewStatus = 'approved'
        $unit.suggestedZhTwExpression = 'Localize("loc_x") .. "字面"'
        $work | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $fixture.OutputPath -Encoding utf8
        $merged = Join-Path $fixture.StagingModPath 'Spec_localization.lua'
        $raw = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
        Copy-Item -LiteralPath $merged -Destination $raw
        (& "$scripts/Apply-LocalizationWorkset.ps1" -WorksetPath $fixture.OutputPath @runtime -PassThru).result | Should -BeExactly passed
        $receipt = @{ WorksetPath=$fixture.OutputPath; NewPath=$raw; MergedPath=$merged; RepositoryRoot=$fixture.RepositoryRoot
            ExpectedBaseOid=$fixture.BaseOid; ExpectedModRelativePath=$fixture.ModRelativePath }
        (& "$scripts/Test-LocalizationWorksetReceipt.ps1" @receipt @runtime -PassThru).result | Should -BeExactly passed

        $applied = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        foreach ($tampered in @('Localize("loc_other") .. "字面"', 'Localize("loc_x") .. "竄改"')) {
            ($applied.units | Where-Object key -CEQ entry).suggestedZhTwExpression = $tampered
            $applied | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $fixture.OutputPath -Encoding utf8
            { & "$scripts/Test-LocalizationWorksetReceipt.ps1" @receipt @runtime -PassThru } | Should -Throw
        }
    }

    # Scenario: An arbitrary helper returns a localization symbol but is not itself a proven lookup.
    # Purpose: Do not approve dynamic calls merely because their runtime result resembles a locale value.
    It 'InterT74321_Rejects unproven symbolic helper translations' {
        $old = 'local function lookup(k) return Localize(k) end; return { entry = { en = lookup("loc_x") .. " source" } }'
        $new = 'local text=require("scripts/utilities/ui/text"); ' + $old
        $fixture = New-ExecutionFixture -OldSource $old -NewSource $new
        (& "$scripts/New-LocalizationWorkset.ps1" @fixture @runtime -PassThru).outcome | Should -BeExactly ready
        $work = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $unit = $work.units | Where-Object key -CEQ entry
        $unit.reviewStatus = 'approved'
        $unit.suggestedZhTwExpression = 'lookup("loc_x") .. "字面"'
        $work | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $fixture.OutputPath -Encoding utf8
        { & "$scripts/Apply-LocalizationWorkset.ps1" -WorksetPath $fixture.OutputPath @runtime -PassThru } | Should -Throw
    }

    # Scenario: Translation expressions call the mod and TextUtils locale providers.
    # Purpose: Exercise the same constructor proof through Apply and Receipt for each supported provider.
    It 'InterT74326_Replays mod and TextUtils symbolic translations' {
        $guard = 'local mod=get_mod("fixture"); if not mod then return end; '
        $old = $guard + 'return { entry={en="Old"} }'
        foreach ($call in @('mod:localize("loc_x")', 'text.localize_to_upper("loc_x")')) {
            $new = $guard + 'local text=require("scripts/utilities/ui/text"); return { entry={en=' + $call + ' .. " source"} }'
            $fixture = New-ExecutionFixture -OldSource $old -NewSource $new
            $created = & "$scripts/New-LocalizationWorkset.ps1" @fixture @runtime -PassThru
            $created.outcome | Should -BeExactly ready -Because ($created.blockers | ConvertTo-Json -Depth 10 -Compress)
            $work = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
            $unit = $work.units | Where-Object key -CEQ entry
            $unit.action | Should -BeExactly AI_REQUIRED
            $unit.reviewStatus = 'approved'
            $unit.suggestedZhTwExpression = $call + ' .. "字面"'
            $work | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $fixture.OutputPath -Encoding utf8
            $merged = Join-Path $fixture.StagingModPath 'Spec_localization.lua'
            $raw = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
            Copy-Item -LiteralPath $merged -Destination $raw
            (& "$scripts/Apply-LocalizationWorkset.ps1" -WorksetPath $fixture.OutputPath @runtime -PassThru).result | Should -BeExactly passed
            $receipt = @{ WorksetPath=$fixture.OutputPath; NewPath=$raw; MergedPath=$merged; RepositoryRoot=$fixture.RepositoryRoot
                ExpectedBaseOid=$fixture.BaseOid; ExpectedModRelativePath=$fixture.ModRelativePath }
            (& "$scripts/Test-LocalizationWorksetReceipt.ps1" @receipt @runtime -PassThru).result | Should -BeExactly passed
        }
    }

    # Scenario: A guarded MOD adds three TextUtils.localize_to_upper units and a composed global Localize unit.
    # Purpose: Verify new locale-resolved keys and the existing formatted translation path through execution, Apply, and receipt replay.
    It 'InterT40_Replays the synthetic Uptime shape' {
        $old = @'
local mod = get_mod("fixture"); if not mod then return end
local Localize = Localize
mod:add_global_localize_strings({ heading = { en = "Heading", ["zh-tw"] = "saved" } })
return {
    direct = { en = Localize("loc_menu") },
    duration = { en = Localize("loc_duration") .. ": %s today" }
}
'@
        $new = @'
local mod = get_mod("fixture"); if not mod then return end
local TextUtils = require("scripts/utilities/ui/text")
local Localize = Localize
mod:add_global_localize_strings({ heading = { en = "Heading" } })
return {
    direct = { en = Localize("loc_menu") },
    duration = { en = Localize("loc_duration") .. ": %s today" },
    loading_overlay_hotkey = { en = Localize("loc_ingame_tactical_overlay") .. ": " .. Localize("loc_wait_reason_other_player") },
    loc_loading_mission = { en = TextUtils.localize_to_upper("loc_eor_card_base_xp") },
    loc_loading_difficulty = { en = TextUtils.localize_to_upper("loc_group_finder_category_option_difficulty") .. ":" },
    loc_loading_circumstances = { en = TextUtils.localize_to_upper("loc_eor_card_circumstance_xp") }
}
'@
        $fixture = New-ExecutionFixture -OldSource $old -NewSource $new
        (& "$scripts/New-LocalizationWorkset.ps1" @fixture @runtime -PassThru).outcome | Should -BeExactly ready
        $work = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $work.old.coverage.executionProof.outputSha256 | Should -Match '^[a-f0-9]{64}$'
        $work.new.coverage.executionProof.outputSha256 | Should -Match '^[a-f0-9]{64}$'
        ($work.units | Where-Object key -CEQ direct).changeType | Should -BeExactly localized_source
        ($work.units | Where-Object key -CEQ heading).action | Should -BeExactly RESTORE_OLD_ZH_TW
        $duration = $work.units | Where-Object key -CEQ duration
        $duration.changeType | Should -BeExactly missing_zh_tw
        $duration.action | Should -BeExactly AI_REQUIRED
        $uptimeKeys = @('loading_overlay_hotkey', 'loc_loading_mission', 'loc_loading_difficulty', 'loc_loading_circumstances')
        foreach ($key in $uptimeKeys) {
            $unit = @($work.units | Where-Object key -CEQ $key)
            $unit.Count | Should -Be 1
            $unit[0].changeType | Should -BeExactly localized_source
            $unit[0].action | Should -BeExactly NONE
        }
        $duration.reviewStatus = 'approved'
        $duration.suggestedZhTwExpression = 'Localize("loc_duration") .. "：%s 天"'
        $work | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $fixture.OutputPath -Encoding utf8

        $merged = Join-Path $fixture.StagingModPath 'Spec_localization.lua'
        $raw = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
        Copy-Item -LiteralPath $merged -Destination $raw
        (& "$scripts/Apply-LocalizationWorkset.ps1" -WorksetPath $fixture.OutputPath @runtime -PassThru).result |
            Should -BeExactly passed
        $output = [IO.File]::ReadAllText($merged)
        $output | Should -Match '\["zh-tw"\]\s*=\s*"saved"'
        $output | Should -Match ([regex]::Escape($duration.suggestedZhTwExpression))
        $receipt = @{ WorksetPath = $fixture.OutputPath; NewPath = $raw; MergedPath = $merged
            RepositoryRoot = $fixture.RepositoryRoot; ExpectedBaseOid = $fixture.BaseOid; ExpectedModRelativePath = $fixture.ModRelativePath }
        (& "$scripts/Test-LocalizationWorksetReceipt.ps1" @receipt @runtime -PassThru).result | Should -BeExactly passed
    }
}
