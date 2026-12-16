# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0

Describe 'Native backend localization registration' {
    . "$PSScriptRoot/LocalizationNativeBackendCases.ps1"

    BeforeAll {
        # Consumer gate has no LuaJIT: explicitly inject a successful compiler double.
        $PSDefaultParameterValues = @{ "*:SyntaxCompilerForTest" = { { "valid" } } }
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        . (Join-Path $PSScriptRoot 'LocalizationNativeBackendCases.ps1')
        $repoRoot = Split-Path -Parent $PSScriptRoot
        $scriptRoot = Join-Path $repoRoot 'skills/auto-update-darktide-mod/scripts'
        Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
        Import-Module (Join-Path $scriptRoot 'LocalizationCoverage.psm1') -Force
        Import-Module (Join-Path $scriptRoot 'LocalizationWorksetContract.psm1') -Force
        $translationRepositoryTemplate = Join-Path $TestDrive 'translation-template'
        New-TestTranslationRepositoryTemplate -RepositoryRoot $translationRepositoryTemplate

        function Read-NativeBackendDocument([string] $Source) {
            Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($Source)) -SourceId native
        }
        function New-NativeBackendWorksetFixture([string] $OldLua, [string] $NewLua) {
            $repository = Join-Path $TestDrive ('native-' + [guid]::NewGuid().ToString('N'))
            Copy-Item -LiteralPath $translationRepositoryTemplate -Destination $repository -Recurse -Force
            $oldMod = Join-Path $repository 'mods/Example'
            $run = Join-Path $repository 'runs/review'
            $staging = Join-Path $run 'staging/localization-workset-input/Example'
            New-Item -ItemType Directory -Path $oldMod, $staging -Force | Out-Null
            $null = New-Item -ItemType Directory -Path (Join-Path $run 'review-artifacts')
            [IO.File]::WriteAllText((Join-Path $oldMod 'Example_localization.lua'), $OldLua)
            [IO.File]::WriteAllText((Join-Path $staging 'Example_localization.lua'), $NewLua)
            & git -C $repository add -- mods/Example
            & git -C $repository commit --quiet -m fixture
            $LASTEXITCODE | Should -Be 0
            @{
                RepositoryRoot = $repository; BaseOid = (& git -C $repository rev-parse HEAD).Trim()
                ModRelativePath = 'mods/Example'; StagingModPath = $staging
                OutputPath = Join-Path $run 'review-artifacts/localization-workset.json'
            }
        }
        function Get-NativeBackendRows($Document, $Run) {
            & (Get-Module LocalizationCoverage) { param($Document, $Run) Get-ExecutionRows $Document $Run } $Document $Run
        }
        function New-NativeBackendRun([Collections.IDictionary] $Backend) {
            $rows = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
            foreach ($key in $Backend.Keys) {
                $row = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
                foreach ($language in $Backend[$key].Keys) { $row.Add($language, $Backend[$key][$language]) }
                $rows.Add($key, $row)
            }
            $empty = { [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal) }
            @{ output = [ordered]@{
                units = & $empty; globalStrings = & $empty; constructionUnits = & $empty; constructionGlobalStrings = & $empty
                backendStrings = $rows; generatedKeyWrites = @(); gameSource = [ordered]@{ commit = 'x'; files = @() }
            } }
        }
    }

    # Scenario: A Solo Play shaped file registers a literal native table with the localization manager backend.
    # Purpose: Every native language field becomes a proven backend unit with no uncovered field or blocker.
    It 'InterT832_ProvesTheExactNativeBackendShape' {
        $source = Get-LocalizationNativeBackendSource
        $document = Read-NativeBackendDocument $source
        @($document.documentBlockedReasons).Count | Should -Be 0
        @($document.sourceInventory.languageFieldsOutsideUnits).Count | Should -Be 0
        @($document.sourceInventory.unprovenFields).Count | Should -Be 0
        $backend = @($document.units | Where-Object containerPath -CEQ 'backend')
        ($backend | ForEach-Object key) -join ',' | Should -BeExactly 'loc_soloplay_scroll_conditions,loc_soloplay_mission_options'
        ($backend | ForEach-Object { $_.sourceExpression.raw }) -join ',' | Should -BeExactly '"Scroll Havoc Conditions","Mission Options"'
        ($backend | ForEach-Object { $_.zhTwExpression.raw }) -join ',' | Should -BeExactly '"捲動浩劫條件","任務選項"'
        $backend[0].unitId | Should -BeExactly 'native :: backend :: loc_soloplay_scroll_conditions :: 1'
        @($document.units | Where-Object { $_.containerPath -ceq '$' -and $_.key -ceq 'language' }).Count | Should -Be 1
        $document.sourceInventory.keyPaths | Should -Contain 'backend.loc_soloplay_mission_options.zh-tw'
        Test-LuaNativeBackendLocalizationSource -Text $source | Should -BeTrue

        $missing = Read-NativeBackendDocument (Get-LocalizationNativeBackendSource -WithoutZhTw)
        @($missing.documentBlockedReasons).Count | Should -Be 0
        @($missing.units | Where-Object containerPath -CEQ 'backend' | Where-Object { $null -eq $_.zhTwExpression }).Count | Should -Be 2
    }

    # Scenario: One rule of the native backend shape is broken at a time.
    # Purpose: Each deviation stays blocked by scanning, coverage and the workset; no manager model is bound.
    It 'InterT832_BlocksNativeBackendMutation: <Name>' -ForEach @(Get-LocalizationNativeBackendMutations | ForEach-Object { @{ Name = $_.name; Mutation = $_ } }) {
        $source = Get-LocalizationNativeBackendMutation $Mutation
        $document = Read-NativeBackendDocument $source
        @($document.documentBlockedReasons | Where-Object { $_.StartsWith('accumulator_statement_unproven', [StringComparison]::Ordinal) }).Count |
            Should -Be 1 -Because $Mutation.guard
        @($document.units | Where-Object containerPath -CEQ 'backend').Count | Should -Be 0
        @($document.sourceInventory.languageFieldsOutsideUnits).Count | Should -BeGreaterThan 0
        Test-LuaNativeBackendLocalizationSource -Text $source | Should -BeFalse

        $fixture = New-NativeBackendWorksetFixture -OldLua (Get-LocalizationNativeBackendSource) -NewLua $source
        (& (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId native -PassThru).status | Should -BeExactly 'blocked'
    }

    # Scenario: NEW drops one OLD native zh-tw, lacks another, and changes English under an existing translation.
    # Purpose: Restore, add and update native zh-tw values in place and keep every other byte unchanged.
    It 'InterT832_WritesNativeBackendTranslationsAndKeepsOtherBytes' {
        $old = Get-LocalizationNativeBackendSource -WithoutZhTw
        $old = $old.Replace('ru = "Прокрутить условия",', 'ru = "Прокрутить условия",' + "`n" + '		["zh-tw"] = "捲動浩劫條件",')
        $new = Get-LocalizationNativeBackendSource -WithoutZhTw
        $new = $new.Replace('local native_localization = {', @'
local native_localization = {
	loc_soloplay_changed = {
		en = "Changed Source",
		["zh-tw"] = "舊翻譯",
	},
'@.Replace("`r`n", "`n"))
        $old = $old.Replace('local native_localization = {', @'
local native_localization = {
	loc_soloplay_changed = {
		en = "Original Source",
		["zh-tw"] = "舊翻譯",
	},
'@.Replace("`r`n", "`n"))
        $fixture = New-NativeBackendWorksetFixture -OldLua $old -NewLua $new
        $newPath = Join-Path $fixture.StagingModPath 'Example_localization.lua'
        $rawPath = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
        Copy-Item -LiteralPath $newPath -Destination $rawPath

        (& (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId native -PassThru).status | Should -BeExactly 'ready'
        $workset = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $units = @{}
        foreach ($unit in @($workset.units | Where-Object containerPath -CEQ 'backend')) { $units[$unit.key] = $unit }
        $units.loc_soloplay_scroll_conditions.action | Should -BeExactly 'RESTORE_OLD_ZH_TW'
        $units.loc_soloplay_mission_options.action | Should -BeExactly 'AI_REQUIRED'
        $units.loc_soloplay_changed.action | Should -BeExactly 'AI_REQUIRED'
        $units.loc_soloplay_mission_options.reviewStatus = 'approved'
        $units.loc_soloplay_mission_options.suggestedZhTwExpression = '"任務選項"'
        $units.loc_soloplay_changed.reviewStatus = 'approved'
        $units.loc_soloplay_changed.suggestedZhTwExpression = '"新翻譯"'
        $workset | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $fixture.OutputPath

        $applied = & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath -PassThru
        $applied.result | Should -BeExactly 'passed'
        $applied.editCount | Should -Be 3
        # The writer inserts a missing zh-tw field directly after the entry's opening brace.
        $expected = $new.Replace('"舊翻譯"', '"新翻譯"').
            Replace('loc_soloplay_scroll_conditions = {', "loc_soloplay_scroll_conditions = {`n		[`"zh-tw`"] = `"捲動浩劫條件`",").
            Replace('loc_soloplay_mission_options = {', "loc_soloplay_mission_options = {`n		[`"zh-tw`"] = `"任務選項`",")
        [IO.File]::ReadAllText($newPath) | Should -BeExactly $expected
        (& (Join-Path $scriptRoot 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $fixture.OutputPath -NewPath $rawPath -MergedPath $newPath `
            -RepositoryRoot $fixture.RepositoryRoot -ExpectedBaseOid $fixture.BaseOid -ExpectedModRelativePath $fixture.ModRelativePath -PassThru).result |
            Should -BeExactly 'passed'

        # A merged file that loses the restored native translation fails the independent receipt.
        [IO.File]::WriteAllText($newPath, $expected.Replace("{`n		[`"zh-tw`"] = `"捲動浩劫條件`",", '{'))
        { & (Join-Path $scriptRoot 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $fixture.OutputPath -NewPath $rawPath -MergedPath $newPath `
            -RepositoryRoot $fixture.RepositoryRoot -ExpectedBaseOid $fixture.BaseOid -ExpectedModRelativePath $fixture.ModRelativePath -PassThru } |
            Should -Throw 'OLD zh-tw survival failed: loc_soloplay_scroll_conditions *'
    }

    # Scenario: OLD has native translations and NEW removes the whole native registration.
    # Purpose: OLD zh-tw survival must not treat the vanished backend units as proven deletions.
    It 'InterT832_BlocksSilentLossWhenNativeRegistrationBecomesUnproven' {
        $old = Get-LocalizationNativeBackendSource
        $new = Get-LocalizationNativeBackendMutation (Get-LocalizationNativeBackendMutations | Where-Object name -CEQ 'different language fallback')
        $fixture = New-NativeBackendWorksetFixture -OldLua $old -NewLua $new
        $result = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId native -PassThru
        $result.status | Should -BeExactly 'blocked'
        $workset = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $survival = @($workset.new.zhTwSurvival | Where-Object { $_.unitId -clike 'native :: backend :: *' })
        $survival.Count | Should -Be 2
        @($survival | Where-Object reason -CEQ 'new_key_set_unproven').Count | Should -Be 2
        { & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath -PassThru } | Should -Throw '*Blocked localization workset*'
    }

    # Scenario: Modeled backend rows from the en and zh-tw runs are compared with the scanned native units.
    # Purpose: Fallbacks, unexpected translations, value mismatches and unscanned keys fail closed.
    It 'InterT832_ChecksModeledBackendRowsAgainstNativeUnits' {
        $document = Read-NativeBackendDocument (Get-LocalizationNativeBackendSource -WithoutScrollZhTw)
        $good = [ordered]@{
            'backend/loc_soloplay_scroll_conditions' = [ordered]@{ en = 'Scroll Havoc Conditions'; 'zh-tw' = 'Scroll Havoc Conditions' }
            'backend/loc_soloplay_mission_options' = [ordered]@{ en = 'Mission Options'; 'zh-tw' = '任務選項' }
        }
        $backendOnly = [ordered]@{ units = @($document.units | Where-Object containerPath -CEQ 'backend') }
        $rows = Get-NativeBackendRows $backendOnly (New-NativeBackendRun $good)
        $scroll = $rows.byId['native :: backend :: loc_soloplay_scroll_conditions :: 1']
        $scroll.Keys -join ',' | Should -BeExactly 'en'
        $rows.byId['native :: backend :: loc_soloplay_mission_options :: 1']['zh-tw'] | Should -BeExactly '任務選項'
        $rows.constructionById['native :: backend :: loc_soloplay_mission_options :: 1']['zh-tw'] | Should -BeExactly '任務選項'

        $unexpected = [ordered]@{} + $good
        $unexpected['backend/loc_soloplay_scroll_conditions'] = [ordered]@{ en = 'Scroll Havoc Conditions'; 'zh-tw' = '隱藏翻譯' }
        { Get-NativeBackendRows $backendOnly (New-NativeBackendRun $unexpected) } |
            Should -Throw 'execution_static_mismatch:backend/loc_soloplay_scroll_conditions'
        $mismatch = [ordered]@{} + $good
        $mismatch['backend/loc_soloplay_mission_options'] = [ordered]@{ en = 'Mission Options'; 'zh-tw' = '其他' }
        { Get-NativeBackendRows $backendOnly (New-NativeBackendRun $mismatch) } |
            Should -Throw 'execution_static_mismatch:backend/loc_soloplay_mission_options'
        $english = [ordered]@{} + $good
        $english['backend/loc_soloplay_mission_options'] = [ordered]@{ en = 'Options'; 'zh-tw' = '任務選項' }
        { Get-NativeBackendRows $backendOnly (New-NativeBackendRun $english) } |
            Should -Throw 'execution_static_mismatch:backend/loc_soloplay_mission_options'
        $extra = [ordered]@{} + $good
        $extra['backend/loc_unscanned'] = [ordered]@{ en = 'Hidden'; 'zh-tw' = 'Hidden' }
        { Get-NativeBackendRows $backendOnly (New-NativeBackendRun $extra) } |
            Should -Throw 'execution_unit_without_static_location:backend/loc_unscanned'
        $missing = [ordered]@{ 'backend/loc_soloplay_mission_options' = $good['backend/loc_soloplay_mission_options'] }
        { Get-NativeBackendRows $backendOnly (New-NativeBackendRun $missing) } |
            Should -Throw 'execution_missing_static_unit:backend/loc_soloplay_scroll_conditions'
    }
}
