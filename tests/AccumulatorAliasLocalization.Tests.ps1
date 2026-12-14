# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0

Describe 'Accumulator alias localization' {
    . "$PSScriptRoot/LocalizationAccumulatorAliasCases.ps1"

    BeforeAll {
        # Consumer gate has no LuaJIT: explicitly inject a successful compiler double.
        $PSDefaultParameterValues = @{ "*:SyntaxCompilerForTest" = { { "valid" } } }
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        . (Join-Path $PSScriptRoot 'LocalizationAccumulatorAliasCases.ps1')
        $repoRoot = Split-Path -Parent $PSScriptRoot
        $scriptRoot = Join-Path $repoRoot 'skills/auto-update-darktide-mod/scripts'
        Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
        Import-Module (Join-Path $scriptRoot 'LocalizationCoverage.psm1') -Force
        Import-Module (Join-Path $scriptRoot 'LocalizationWorksetContract.psm1') -Force
        $translationRepositoryTemplate = Join-Path $TestDrive 'translation-template'
        New-TestTranslationRepositoryTemplate -RepositoryRoot $translationRepositoryTemplate
        $aliasLine = 'loc.stat_power_output_shield = loc.stat_power_output'

        function Read-AliasDocument([string] $Source) {
            Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($Source)) -SourceId alias
        }
        function New-AliasWorksetFixture([string] $OldLua, [string] $NewLua) {
            $repository = Join-Path $TestDrive ('alias-' + [guid]::NewGuid().ToString('N'))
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
        function Get-AliasRows($Document, $Run) {
            & (Get-Module LocalizationCoverage) { param($Document, $Run) Get-ExecutionRows $Document $Run } $Document $Run
        }
        function New-AliasRow([string] $En, [string] $ZhTw) {
            $row = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
            $row.Add('en', $En)
            if ($null -ne $ZhTw) { $row.Add('zh-tw', $ZhTw) }
            $row
        }
        function New-AliasRun([Collections.IDictionary] $Units, [Collections.IDictionary] $Construction) {
            $final = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
            foreach ($key in $Units.Keys) { $final.Add($key, $Units[$key]) }
            $initial = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
            $source = if ($null -ne $Construction) { $Construction } else { $Units }
            foreach ($key in $source.Keys) { $initial.Add($key, $source[$key]) }
            $empty = { [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal) }
            @{ output = [ordered]@{
                units = $final; globalStrings = & $empty; constructionUnits = $initial; constructionGlobalStrings = & $empty
                generatedKeyWrites = @(); gameSource = [ordered]@{ commit = 'x'; files = @() }
            } }
        }
        function Get-AliasGoodRows {
            [ordered]@{
                'return/stat_power_output' = New-AliasRow 'PWR' '威力'
                'return/stat_stamina' = New-AliasRow 'STA' '體力'
                'return/stat_power_output_shield' = New-AliasRow 'PWR' '威力'
            }
        }
    }

    # Scenario: A Quick Look Card shaped file aliases one fresh key to an existing literal entry.
    # Purpose: The alias statement is proven, adds no unit of its own, and records its single target unit.
    It 'InterT832R6_ProvesTheSingleAccumulatorAlias' {
        $document = Read-AliasDocument (Get-LocalizationAccumulatorAliasSource)
        @($document.documentBlockedReasons).Count | Should -Be 0
        @($document.sourceInventory.languageFieldsOutsideUnits).Count | Should -Be 0
        @($document.sourceInventory.unprovenFields).Count | Should -Be 0
        ($document.units | ForEach-Object unitId) -join ',' | Should -BeExactly 'alias :: $ :: stat_power_output :: 1,alias :: $ :: stat_stamina :: 1'
        $document.accumulatorAlias.key | Should -BeExactly 'stat_power_output_shield'
        $document.accumulatorAlias.targetKey | Should -BeExactly 'stat_power_output'
        $document.accumulatorAlias.targetUnitId | Should -BeExactly 'alias :: $ :: stat_power_output :: 1'
        $document.sourceInventory.keyPaths | Should -Contain '$.stat_power_output_shield'
        @((Get-LocalizationSourceCoverage $document).blockedReasons).Count | Should -Be 0
    }

    # Scenario: One rule of the alias shape is broken at a time.
    # Purpose: Each deviation stays blocked by scanning, coverage and the workset, and records no alias.
    It 'InterT832R6_BlocksAccumulatorAliasMutation: <Name>' -ForEach @(Get-LocalizationAccumulatorAliasMutations | ForEach-Object { @{ Name = $_.name; Mutation = $_ } }) {
        $source = Get-LocalizationAccumulatorAliasMutation $Mutation
        $document = Read-AliasDocument $source
        $document.Contains('accumulatorAlias') | Should -BeFalse -Because $Mutation.guard
        @((Get-LocalizationSourceCoverage $document).blockedReasons).Count | Should -BeGreaterThan 0 -Because $Mutation.guard

        $fixture = New-AliasWorksetFixture -OldLua (Get-LocalizationAccumulatorAliasSource) -NewLua $source
        (& (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId alias -PassThru).status | Should -BeExactly 'blocked'
    }

    # Scenario: NEW drops the target's zh-tw, changes its English, and lacks zh-tw on another entry.
    # Purpose: Writeback edits only literal target tables; the alias line and every other byte stay identical.
    It 'InterT832R6_WritesTargetTranslationsAndKeepsTheAliasLine' {
        $old = Get-LocalizationAccumulatorAliasSource
        $new = (Get-LocalizationAccumulatorAliasSource -WithoutPowerZhTw).Replace('		["zh-tw"] = "體力",' + "`n", '')
        $fixture = New-AliasWorksetFixture -OldLua $old -NewLua $new
        $newPath = Join-Path $fixture.StagingModPath 'Example_localization.lua'
        $rawPath = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
        Copy-Item -LiteralPath $newPath -Destination $rawPath

        (& (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId alias -PassThru).status | Should -BeExactly 'ready'
        $workset = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        ($workset.units | ForEach-Object key) -join ',' | Should -BeExactly 'stat_power_output,stat_stamina'
        $units = @{}
        foreach ($unit in @($workset.units)) { $units[$unit.key] = $unit }
        $units.stat_power_output.action | Should -BeExactly 'RESTORE_OLD_ZH_TW'
        $units.stat_stamina.action | Should -BeExactly 'RESTORE_OLD_ZH_TW'
        (& (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath -PassThru).result | Should -BeExactly 'passed'
        # The writer inserts each restored field directly after its table's opening brace.
        $restored = $new.Replace('stat_power_output = {', "stat_power_output = {`n		[`"zh-tw`"] = `"威力`",").
            Replace('stat_stamina = {', "stat_stamina = {`n		[`"zh-tw`"] = `"體力`",")
        [IO.File]::ReadAllText($newPath) | Should -BeExactly $restored
        $restored.EndsWith("`n`n$aliasLine`n`nreturn loc") | Should -BeTrue
        (& (Join-Path $scriptRoot 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $fixture.OutputPath -NewPath $rawPath -MergedPath $newPath `
            -RepositoryRoot $fixture.RepositoryRoot -ExpectedBaseOid $fixture.BaseOid -ExpectedModRelativePath $fixture.ModRelativePath -PassThru).result |
            Should -BeExactly 'passed'

        # Changed English under the target requires a reviewed update, written only into the target table.
        $changed = $old.Replace('en = "PWR"', 'en = "Power"')
        $fixture = New-AliasWorksetFixture -OldLua $old -NewLua $changed
        $newPath = Join-Path $fixture.StagingModPath 'Example_localization.lua'
        (& (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId alias -PassThru).status | Should -BeExactly 'ready'
        $workset = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $power = @($workset.units | Where-Object key -CEQ 'stat_power_output')[0]
        $power.action | Should -BeExactly 'AI_REQUIRED'
        $power.reviewStatus = 'approved'
        $power.suggestedZhTwExpression = '"能量"'
        $workset | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $fixture.OutputPath
        $applied = & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath -PassThru
        $applied.result | Should -BeExactly 'passed'
        $applied.editCount | Should -Be 1
        $expected = @"
local loc = {
	stat_power_output = {
		en = "Power",
		["zh-cn"] = "威力",
		ru = "СИЛ",
		["zh-tw"] = "能量",
	},
	stat_stamina = {
		en = "STA",
		["zh-tw"] = "體力",
	},
}

loc.stat_power_output_shield = loc.stat_power_output

return loc
"@.Replace("`r`n", "`n")
        $bytes = [IO.File]::ReadAllBytes($newPath)
        [Convert]::ToHexString($bytes) | Should -BeExactly ([Convert]::ToHexString([Text.UTF8Encoding]::new($false).GetBytes($expected)))
        [Text.Encoding]::UTF8.GetString($bytes).EndsWith("`n`n$aliasLine`n`nreturn loc") | Should -BeTrue
    }

    # Scenario: OLD translates the alias key as its own entry, and NEW turns it into an alias.
    # Purpose: OLD zh-tw survival blocks instead of treating the shared key as a proven deletion.
    It 'InterT832R6_BlocksSilentLossWhenAnAliasReplacesATranslatedEntry' {
        $new = Get-LocalizationAccumulatorAliasSource
        $old = $new.Replace("$aliasLine`n`n", '').Replace("	stat_stamina = {", @'
	stat_power_output_shield = {
		en = "PWR",
		["zh-tw"] = "盾牌威力",
	},
	stat_stamina = {
'@.Replace("`r`n", "`n"))
        $fixture = New-AliasWorksetFixture -OldLua $old -NewLua $new
        $result = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId alias -PassThru
        $result.status | Should -BeExactly 'blocked'
        $workset = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $lost = @($workset.units | Where-Object key -CEQ 'stat_power_output_shield')
        $lost.Count | Should -Be 1
        $lost[0].blockedReason | Should -BeExactly 'localization_key_no_longer_unit'
        @($workset.new.zhTwSurvival | Where-Object key -CEQ 'stat_power_output_shield')[0].reason | Should -BeExactly 'localization_key_no_longer_unit'
        { & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath -PassThru } | Should -Throw '*Blocked localization workset*'
    }

    # Scenario: Execution emits a row for both the alias key and its target.
    # Purpose: The alias row maps only to the target unit and must equal it; any other row shape fails closed.
    It 'InterT832R6_MapsTheAliasExecutionRowToTheTargetUnit' {
        $document = Read-AliasDocument (Get-LocalizationAccumulatorAliasSource)
        $rows = Get-AliasRows $document (New-AliasRun (Get-AliasGoodRows))
        $rows.byId.Keys -join ',' | Should -BeExactly 'alias :: $ :: stat_power_output :: 1,alias :: $ :: stat_stamina :: 1'
        $rows.byId['alias :: $ :: stat_power_output :: 1']['zh-tw'] | Should -BeExactly '威力'
        $rows.generated.Count | Should -Be 0

        $differs = Get-AliasGoodRows
        $differs['return/stat_power_output_shield'] = New-AliasRow 'PWR' '盾牌'
        { Get-AliasRows $document (New-AliasRun $differs) } | Should -Throw 'execution_static_mismatch:return/stat_power_output_shield'
        { Get-AliasRows $document (New-AliasRun $differs (Get-AliasGoodRows)) } | Should -Throw 'execution_static_mismatch:return/stat_power_output_shield'
        $extraLanguage = Get-AliasGoodRows
        $extraLanguage['return/stat_power_output_shield'] = New-AliasRow 'PWR' $null
        { Get-AliasRows $document (New-AliasRun $extraLanguage) } | Should -Throw 'execution_static_mismatch:return/stat_power_output_shield'
        $missing = Get-AliasGoodRows
        $missing.Remove('return/stat_power_output_shield')
        { Get-AliasRows $document (New-AliasRun $missing) } | Should -Throw 'execution_static_mismatch:return/stat_power_output_shield'
        $construction = Get-AliasGoodRows
        $construction['return/stat_power_output_shield'] = New-AliasRow 'PWR' $null
        { Get-AliasRows $document (New-AliasRun (Get-AliasGoodRows) $construction) } | Should -Throw 'execution_static_mismatch:return/stat_power_output_shield'

        # In pinned game-source mode, a recorded write of the alias key is not the shared constructor row.
        $gameSource = New-AliasRun (Get-AliasGoodRows)
        $gameSource.output.gameSource.files = @('scripts/example.lua')
        (Get-AliasRows $document $gameSource).byId.Count | Should -Be 2
        $gameSource.output.generatedKeyWrites = @('return/stat_power_output_shield')
        { Get-AliasRows $document $gameSource } | Should -Throw 'execution_static_mismatch:return/stat_power_output_shield'

        $retargeted = [ordered]@{} + $document
        $retargeted.accumulatorAlias = [ordered]@{} + $document.accumulatorAlias
        $retargeted.accumulatorAlias.targetUnitId = 'alias :: $ :: stat_stamina :: 1'
        { Get-AliasRows $retargeted (New-AliasRun (Get-AliasGoodRows)) } | Should -Throw 'execution_static_mismatch:return/stat_power_output_shield'
        $retargeted.accumulatorAlias = [ordered]@{ key = 'stat_power_output_shield'; targetKey = 'stat_stamina'; targetUnitId = 'alias :: $ :: stat_stamina :: 1' }
        { Get-AliasRows $retargeted (New-AliasRun (Get-AliasGoodRows)) } | Should -Throw 'execution_static_mismatch:return/stat_power_output_shield'
        $unproven = [ordered]@{} + $document
        $unproven.Remove('accumulatorAlias')
        { Get-AliasRows $unproven (New-AliasRun (Get-AliasGoodRows)) } | Should -Throw 'execution_unit_without_static_location:return/stat_power_output_shield'
    }
}
