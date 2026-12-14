# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0

Describe 'Enemy registry localization (Another Scoreboard)' {
    . "$PSScriptRoot/LocalizationEnemyRegistryCases.ps1"

    BeforeAll {
        # Consumer gate has no LuaJIT: explicitly inject a successful compiler double.
        $PSDefaultParameterValues = @{ "*:SyntaxCompilerForTest" = { { "valid" } } }
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        . (Join-Path $PSScriptRoot 'LocalizationEnemyRegistryCases.ps1')
        $repoRoot = Split-Path -Parent $PSScriptRoot
        $scriptRoot = Join-Path $repoRoot 'skills/auto-update-darktide-mod/scripts'
        Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
        Import-Module (Join-Path $scriptRoot 'LocalizationCoverage.psm1') -Force
        Import-Module (Join-Path $scriptRoot 'LocalizationWorksetContract.psm1') -Force
        $translationRepositoryTemplate = Join-Path $TestDrive 'translation-template'
        New-TestTranslationRepositoryTemplate -RepositoryRoot $translationRepositoryTemplate
        $utf8 = [Text.UTF8Encoding]::new($false)
        $registryInner = 'scripts/mods/AnotherScoreboard'

        function Read-RegistryDocument([string] $Main, [AllowNull()][string] $Registry) {
            $registryBytes = if ($null -ne $Registry) { $utf8.GetBytes($Registry) } else { $null }
            Get-LuaLocalizationDocument -Bytes $utf8.GetBytes($Main) -SourceId registry -EnemyRegistryBytes $registryBytes
        }
        function Write-RegistryMod([string] $Root, [string] $Main, [AllowNull()][string] $Registry) {
            $inner = Join-Path $Root $registryInner
            New-Item -ItemType Directory -Path $inner -Force | Out-Null
            [IO.File]::WriteAllBytes((Join-Path $inner 'AnotherScoreboard_localization.lua'), $utf8.GetBytes($Main))
            if ($null -ne $Registry) { [IO.File]::WriteAllBytes((Join-Path $inner 'AnotherScoreboard_enemies.lua'), $utf8.GetBytes($Registry)) }
        }
        function New-RegistryWorksetFixture([string] $OldMain, [string] $OldRegistry, [string] $NewMain, [AllowNull()][string] $NewRegistry,
            [string] $ModName = 'AnotherScoreboard') {
            $repository = Join-Path $TestDrive ('registry-' + [guid]::NewGuid().ToString('N'))
            Copy-Item -LiteralPath $translationRepositoryTemplate -Destination $repository -Recurse -Force
            $oldMod = Join-Path $repository "mods/$ModName"
            $run = Join-Path $repository 'runs/review'
            $staging = Join-Path $run "staging/localization-workset-input/$ModName"
            Write-RegistryMod $oldMod $OldMain $OldRegistry
            Write-RegistryMod $staging $NewMain $NewRegistry
            $null = New-Item -ItemType Directory -Path (Join-Path $run 'review-artifacts')
            & git -C $repository add -- "mods/$ModName"
            & git -C $repository commit --quiet -m fixture
            $LASTEXITCODE | Should -Be 0
            @{
                RepositoryRoot = $repository; BaseOid = (& git -C $repository rev-parse HEAD).Trim()
                ModRelativePath = "mods/$ModName"; StagingModPath = $staging
                OutputPath = Join-Path $run 'review-artifacts/localization-workset.json'
            }
        }
        function Get-RegistryRows($Document, $Run) {
            & (Get-Module LocalizationCoverage) { param($Document, $Run) Get-ExecutionRows $Document $Run } $Document $Run
        }
        function New-RegistryRow([string] $En, $ZhTw) {
            $row = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
            $row.Add('en', $En)
            if ($null -ne $ZhTw) { $row.Add('zh-tw', $ZhTw) }
            $row
        }
        function New-RegistryRun([Collections.IDictionary] $Units, [Collections.IDictionary] $Construction) {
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
        function Get-RegistryGoodRows {
            [ordered]@{
                'return/player_bot' = New-RegistryRow 'Bot' '電腦隊友'
                'return/row_special_pox_hound' = New-RegistryRow 'Pox Hounds' '瘟疫獵犬'
                'return/row_special_spewer' = New-RegistryRow 'Poxwalker Spewers' '瘟疫行屍噴吐者'
                'return/row_elite_rager' = New-RegistryRow 'Ragers' '狂暴者'
            }
        }
    }

    # Scenario: An Another Scoreboard shaped file sideloads its enemy registry and copies each specials/elites name table.
    # Purpose: The prelude and loop are proven; each specials/elites label becomes a unit located in the registry's name table.
    It 'InterT832R7_ProvesTheEnemyRegistryLoop' {
        $registry = Get-LocalizationEnemyRegistrySource
        $document = Read-RegistryDocument (Get-LocalizationEnemyRegistryMainSource) $registry
        @($document.documentBlockedReasons).Count | Should -Be 0
        @($document.sourceInventory.languageFieldsOutsideUnits).Count | Should -Be 0
        @($document.sourceInventory.unprovenFields).Count | Should -Be 0
        $document.ioDofileLoaderCallCount | Should -Be 0
        ($document.units | ForEach-Object unitId) -join ',' | Should -BeExactly (@(
            'registry :: $ :: player_bot :: 1', 'registry :: $ :: row_special_pox_hound :: 1',
            'registry :: $ :: row_special_spewer :: 1', 'registry :: $ :: row_elite_rager :: 1') -join ',')
        $document.units[0].Contains('sideloadPath') | Should -BeFalse
        $registryUnits = @($document.units | Select-Object -Skip 1)
        foreach ($unit in $registryUnits) {
            $unit.sideloadPath | Should -BeExactly 'AnotherScoreboard/scripts/mods/AnotherScoreboard/AnotherScoreboard_enemies'
            # Offsets locate the unit's name table in the registry file.
            $utf8.GetString($utf8.GetBytes($registry), $unit.tableOpenByte - 7, 8) | Should -BeExactly 'name = {'
        }
        $registryUnits[1].zhTwExpression.raw | Should -BeExactly '"瘟疫行屍噴吐者"'
        $registryUnits[2].zhTwExpression.raw | Should -BeExactly '"狂暴者"'
        $document.enemyRegistry.relativePath | Should -BeExactly 'scripts/mods/AnotherScoreboard/AnotherScoreboard_enemies.lua'
        $document.enemyRegistry.sha256 | Should -BeExactly ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($utf8.GetBytes($registry))).ToLowerInvariant())
        $document.sourceInventory.keyPaths | Should -Contain '$.row_elite_rager'
        $document.sourceInventory.keyPaths | Should -Not -Contain '$.row_melee_lesser_enemies_killed'
        @((Get-LocalizationSourceCoverage $document).blockedReasons).Count | Should -Be 0

        # Without the registry bytes the proven loop has no units and stays blocked.
        $withoutRegistry = Read-RegistryDocument (Get-LocalizationEnemyRegistryMainSource) $null
        $withoutRegistry.documentBlockedReasons | Should -Contain 'enemy_registry_source_unavailable'
        @($withoutRegistry.units | Where-Object { $_.Contains('sideloadPath') }).Count | Should -Be 0
        (Get-LocalizationSourceCoverage $withoutRegistry).blockedReasons | Should -Contain 'enemy_registry_source_unavailable'
    }

    # Scenario: One rule of the allowlisted shape is broken at a time, in the localization file or the registry.
    # Purpose: Each deviation stays blocked by scanning, coverage and the workset, and yields no registry unit.
    It 'InterT832R7_BlocksEnemyRegistryMutation: <Name>' -ForEach @(Get-LocalizationEnemyRegistryMutations | ForEach-Object { @{ Name = $_.name; Mutation = $_ } }) {
        $sources = Get-LocalizationEnemyRegistryMutation $Mutation
        $document = Read-RegistryDocument $sources.main $sources.registry
        @($document.units | Where-Object { $_.Contains('sideloadPath') }).Count | Should -Be 0 -Because $Mutation.guard
        @((Get-LocalizationSourceCoverage $document).blockedReasons).Count | Should -BeGreaterThan 0 -Because $Mutation.guard

        $fixture = New-RegistryWorksetFixture (Get-LocalizationEnemyRegistryMainSource) (Get-LocalizationEnemyRegistrySource) $sources.main $sources.registry
        (& (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId registry -PassThru).status | Should -BeExactly 'blocked'
    }

    # Scenario: The registry tokens parse as literals, but the Lua compiler rejects the registry file.
    # Purpose: The registry is syntax checked on its own, so a compiler rejection blocks it without registry units.
    It 'InterT832R7_BlocksARegistryRejectedByTheCompiler' {
        $main = $utf8.GetBytes((Get-LocalizationEnemyRegistryMainSource))
        $registry = $utf8.GetBytes((Get-LocalizationEnemyRegistrySource))
        $rejectRegistry = { param([byte[]] $Bytes) if ([Linq.Enumerable]::SequenceEqual($Bytes, $registry)) { 'syntax_invalid' } else { 'valid' } }.GetNewClosure()
        $document = Get-LuaLocalizationDocument -Bytes $main -SourceId registry -EnemyRegistryBytes $registry -SyntaxCompilerForTest $rejectRegistry
        $document.documentBlockedReasons | Should -Contain 'enemy_registry_unproven: syntax_invalid'
        @($document.units | Where-Object { $_.Contains('sideloadPath') }).Count | Should -Be 0
        $accepted = Get-LuaLocalizationDocument -Bytes $main -SourceId registry -EnemyRegistryBytes $registry -SyntaxCompilerForTest { 'valid' }
        @($accepted.documentBlockedReasons).Count | Should -Be 0
    }

    # Scenario: The exact same files live in a MOD folder other than Another Scoreboard.
    # Purpose: The allowlist binds the registry to the Another Scoreboard folder, so the loop has no registry and blocks.
    It 'InterT832R7_BlocksTheSameShapeOutsideTheAllowlistedMod' {
        $main = Get-LocalizationEnemyRegistryMainSource
        $registry = Get-LocalizationEnemyRegistrySource
        $fixture = New-RegistryWorksetFixture $main $registry $main $registry -ModName 'OtherScoreboard'
        $result = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId registry -PassThru
        $result.status | Should -BeExactly 'blocked'
        $workset = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $workset.new.coverage.blockedReasons | Should -Contain 'enemy_registry_source_unavailable'
        $workset.new.Contains('enemyRegistry') | Should -BeFalse
        @($workset.units | Where-Object { $null -ne $_.new -and $_.new.Contains('sideloadPath') }).Count | Should -Be 0

        # The allowlisted folder with the same files is ready.
        $fixture = New-RegistryWorksetFixture $main $registry $main $registry
        (& (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId registry -PassThru).status | Should -BeExactly 'ready'
    }

    # Scenario: NEW drops one registry zh-tw, changes another, and changes one English name; the registry uses CRLF.
    # Purpose: Writeback inserts or replaces only zh-tw fields of registry name tables; the localization file stays byte-identical.
    It 'InterT832R7_WritesOnlyRegistryNameTableZhTw' {
        $main = Get-LocalizationEnemyRegistryMainSource
        $old = (Get-LocalizationEnemyRegistrySource).Replace("`n", "`r`n")
        $new = (Get-LocalizationEnemyRegistrySource -WithoutSpewerZhTw).Replace("`n", "`r`n").
            Replace('["zh-tw"] = "瘟疫獵犬"', '["zh-tw"] = "獵犬"').Replace('en = "Ragers"', 'en = "Berserkers"')
        $fixture = New-RegistryWorksetFixture $main $old $main $new
        $newMainPath = Join-Path $fixture.StagingModPath "$registryInner/AnotherScoreboard_localization.lua"
        $newRegistryPath = Join-Path $fixture.StagingModPath "$registryInner/AnotherScoreboard_enemies.lua"
        $rawMainPath = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
        Copy-Item -LiteralPath $newMainPath -Destination $rawMainPath
        $mainBefore = [IO.File]::ReadAllBytes($newMainPath)

        $created = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId registry -PassThru
        $created.status | Should -BeExactly 'ready' -Because ($created.blockers | ConvertTo-Json -Depth 10 -Compress)
        $workset = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $workset.old.enemyRegistry.path | Should -BeExactly 'mods/AnotherScoreboard/scripts/mods/AnotherScoreboard/AnotherScoreboard_enemies.lua'
        $workset.new.enemyRegistry.newline | Should -BeExactly 'crlf'
        $units = @{}
        foreach ($unit in @($workset.units)) { $units[$unit.key] = $unit }
        $units.player_bot.action | Should -BeExactly 'NONE'
        $units.row_special_spewer.action | Should -BeExactly 'RESTORE_OLD_ZH_TW'
        $units.row_special_pox_hound.action | Should -BeExactly 'RESTORE_OLD_ZH_TW'
        $units.row_elite_rager.action | Should -BeExactly 'AI_REQUIRED'
        $units.row_elite_rager.reviewStatus = 'approved'
        $units.row_elite_rager.suggestedZhTwExpression = '"狂戰士"'
        $workset | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $fixture.OutputPath

        $applied = & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath -PassThru
        $applied.result | Should -BeExactly 'passed'
        $applied.editCount | Should -Be 0
        $workset = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        @($workset.apply.edits).Count | Should -Be 0
        ($workset.apply.enemyRegistry.edits | ForEach-Object { $_.operation + ':' + $_.unitId.Split(' :: ')[2] }) -join ',' |
            Should -BeExactly 'REPLACE:row_special_pox_hound,INSERT:row_special_spewer,REPLACE:row_elite_rager'

        # The localization file is byte-identical; the registry changes only in the three zh-tw fields.
        [Convert]::ToHexString([IO.File]::ReadAllBytes($newMainPath)) | Should -BeExactly ([Convert]::ToHexString($mainBefore))
        $expected = $new.Replace('["zh-tw"] = "獵犬"', '["zh-tw"] = "瘟疫獵犬"').
            Replace("name = {`r`n				en = `"Poxwalker Spewers`",", "name = {`r`n				[`"zh-tw`"] = `"瘟疫行屍噴吐者`",`r`n				en = `"Poxwalker Spewers`",").
            Replace('["zh-tw"] = "狂暴者"', '["zh-tw"] = "狂戰士"')
        [Convert]::ToHexString([IO.File]::ReadAllBytes($newRegistryPath)) | Should -BeExactly ([Convert]::ToHexString($utf8.GetBytes($expected)))
        $expected.Replace("`r`n", "`n") | Should -BeExactly @"
return {
	lesser = {
		{
			stat_id = "melee_lesser_enemies_killed",
			label = "row_melee_lesser_enemies_killed",
			breeds = { "chaos_poxwalker", "cultist_melee" },
		},
	},
	specials = {
		{
			stat_id = "special_pox_hound_killed",
			label = "row_special_pox_hound",
			name = {
				en = "Pox Hounds",
				["zh-cn"] = "瘟疫猎犬",
				["zh-tw"] = "瘟疫獵犬",
			},
			breeds = { "chaos_hound", "chaos_armored_hound" },
		},
		{
			stat_id = "special_spewer_killed",
			label = "row_special_spewer",
			name = {
				["zh-tw"] = "瘟疫行屍噴吐者",
				en = "Poxwalker Spewers",
			},
			breeds = { "chaos_poxwalker_spewer" },
		},
	},
	elites = {
		{
			stat_id = "elite_rager_killed",
			label = "row_elite_rager",
			name = {
				en = "Berserkers",
				["zh-cn"] = "狂暴者",
				["zh-tw"] = "狂戰士",
			},
			breeds = { "cultist_berzerker", "renegade_berzerker" },
			threat = 2,
			armored = false,
		},
	},
}
"@.Replace("`r`n", "`n").TrimEnd("`n")

        $receipt = @{ WorksetPath = $fixture.OutputPath; NewPath = $rawMainPath; MergedPath = $newMainPath
            RepositoryRoot = $fixture.RepositoryRoot; ExpectedBaseOid = $fixture.BaseOid; ExpectedModRelativePath = $fixture.ModRelativePath }
        $verified = & (Join-Path $scriptRoot 'Test-LocalizationWorksetReceipt.ps1') @receipt -PassThru
        $verified.result | Should -BeExactly 'passed'
        $verified.enemyRegistry.editCount | Should -Be 3
        # Repeating Apply and New is idempotent against both written files.
        (& (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath -PassThru).idempotent | Should -BeTrue
        (& (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId registry -PassThru).idempotent | Should -BeTrue

        # A registry byte outside the recorded edits fails receipt verification.
        [IO.File]::WriteAllBytes($newRegistryPath, $utf8.GetBytes($expected.Replace('threat = 2', 'threat = 3')))
        { & (Join-Path $scriptRoot 'Test-LocalizationWorksetReceipt.ps1') @receipt -PassThru } | Should -Throw
    }

    # Scenario: Only the registry has edits, and Apply stopped after its pending receipt but before writing the registry.
    # Purpose: The unchanged localization file does not count as written; New and Apply resume and finish both files.
    It 'InterT832R7_ResumesARegistryOnlyApplyInterruptedBeforeTheRegistryWrite' {
        $main = Get-LocalizationEnemyRegistryMainSource
        $old = Get-LocalizationEnemyRegistrySource
        $new = Get-LocalizationEnemyRegistrySource -WithoutSpewerZhTw
        $fixture = New-RegistryWorksetFixture $main $old $main $new
        $newMainPath = Join-Path $fixture.StagingModPath "$registryInner/AnotherScoreboard_localization.lua"
        $newRegistryPath = Join-Path $fixture.StagingModPath "$registryInner/AnotherScoreboard_enemies.lua"
        $rawMainPath = Join-Path (Split-Path -Parent $fixture.OutputPath) 'new.lua'
        Copy-Item -LiteralPath $newMainPath -Destination $rawMainPath
        $registryInput = [IO.File]::ReadAllBytes($newRegistryPath)

        $created = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId registry -PassThru
        $created.status | Should -BeExactly 'ready' -Because ($created.blockers | ConvertTo-Json -Depth 10 -Compress)
        $applied = & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath -PassThru
        $applied.result | Should -BeExactly 'passed'
        $registryOutput = [IO.File]::ReadAllBytes($newRegistryPath)
        $workset = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        $workset.apply.inputSha256 | Should -BeExactly $workset.apply.outputSha256
        @($workset.apply.enemyRegistry.edits).Count | Should -BeGreaterThan 0

        # Rewind to the pending receipt with the registry still at its input bytes.
        $workset.status = 'applying'
        $workset.apply.status = 'pending'
        $workset | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $fixture.OutputPath
        $pending = Get-Content -LiteralPath $fixture.OutputPath -Raw
        [IO.File]::WriteAllBytes($newRegistryPath, $registryInput)

        (& (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId registry -PassThru).status | Should -BeExactly 'applying'
        $resumed = & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath -PassThru
        $resumed.result | Should -BeExactly 'passed'
        $resumed.idempotent | Should -BeFalse
        [Convert]::ToHexString([IO.File]::ReadAllBytes($newRegistryPath)) | Should -BeExactly ([Convert]::ToHexString($registryOutput))
        $receipt = @{ WorksetPath = $fixture.OutputPath; NewPath = $rawMainPath; MergedPath = $newMainPath
            RepositoryRoot = $fixture.RepositoryRoot; ExpectedBaseOid = $fixture.BaseOid; ExpectedModRelativePath = $fixture.ModRelativePath }
        (& (Join-Path $scriptRoot 'Test-LocalizationWorksetReceipt.ps1') @receipt -PassThru).result | Should -BeExactly 'passed'

        # An applied receipt with the registry still at its input bytes stays rejected.
        Set-Content -LiteralPath $fixture.OutputPath -Value $pending.Replace('"status": "pending"', '"status": "applied"').Replace('"status": "applying"', '"status": "applied"') -NoNewline
        [IO.File]::WriteAllBytes($newRegistryPath, $registryInput)
        { & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath -PassThru } | Should -Throw
        { & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId registry -PassThru } | Should -Throw '*enemy registry output changed*'
    }

    # Scenario: NEW removes a translated registry entry, renames its label, or makes its name table non-literal.
    # Purpose: OLD zh-tw survival blocks; nothing is silently dropped and Apply refuses the workset.
    It 'InterT832R7_BlocksSilentLossOfRegistryZhTw: <Name>' -ForEach @(
        @{ Name = 'entry removed'; From = "	elites = {`n		{"; To = "	elites = {`n	},`n	retired = {`n		{"; Reason = 'enemy_registry_unit_removed' }
        @{ Name = 'label renamed'; From = 'label = "row_elite_rager"'; To = 'label = "row_elite_berserker"'; Reason = 'enemy_registry_unit_removed' }
        @{ Name = 'name table made non-literal'; From = 'en = "Ragers"'; To = 'en = "Rag" .. "ers"'; Reason = 'enemy_registry_unproven' }
        @{ Name = 'registry file missing'; From = $null; To = $null; Reason = 'enemy_registry_source_unavailable' }
    ) {
        $main = Get-LocalizationEnemyRegistryMainSource
        $old = Get-LocalizationEnemyRegistrySource
        $new = if ($null -ne $From) { $old.Replace($From, $To) } else { $null }
        if ($null -ne $From) { $new | Should -Not -BeExactly $old }
        $fixture = New-RegistryWorksetFixture $main $old $main $new
        (& (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @fixture -SourceId registry -PassThru).status | Should -BeExactly 'blocked'
        $workset = Get-Content -LiteralPath $fixture.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        @($workset.new.coverage.blockedReasons | Where-Object { $_.StartsWith($Reason, [StringComparison]::Ordinal) }).Count | Should -BeGreaterThan 0
        $rager = @($workset.new.zhTwSurvival | Where-Object key -CEQ 'row_elite_rager')
        $rager.Count | Should -Be 1
        $rager[0].reason | Should -Not -BeIn @('preserve_old_zh_tw', 'deleted_in_new_source')
        if ($Reason -ceq 'enemy_registry_unit_removed') {
            $rager[0].reason | Should -BeExactly 'enemy_registry_unit_removed'
            @($workset.units | Where-Object key -CEQ 'row_elite_rager')[0].blockedReason | Should -BeExactly 'enemy_registry_unit_removed'
        }
        { & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $fixture.OutputPath -PassThru } | Should -Throw '*Blocked localization workset*'
    }

    # Scenario: Execution emits one row per specials/elites label from the sideloaded registry.
    # Purpose: Each row maps only to its registry unit and must equal the static name table; any other row fails closed.
    It 'InterT832R7_MapsRegistryExecutionRowsToRegistryUnits' {
        $document = Read-RegistryDocument (Get-LocalizationEnemyRegistryMainSource) (Get-LocalizationEnemyRegistrySource)
        $rows = Get-RegistryRows $document (New-RegistryRun (Get-RegistryGoodRows))
        $rows.byId.Keys -join ',' | Should -BeExactly (@($document.units | ForEach-Object unitId) -join ',')
        $rows.byId['registry :: $ :: row_special_pox_hound :: 1']['zh-tw'] | Should -BeExactly '瘟疫獵犬'
        $rows.generated.Count | Should -Be 0

        $differs = Get-RegistryGoodRows
        $differs['return/row_special_pox_hound'] = New-RegistryRow 'Pox Hounds' '獵犬'
        { Get-RegistryRows $document (New-RegistryRun $differs) } | Should -Throw 'execution_static_mismatch:return/row_special_pox_hound'
        $english = Get-RegistryGoodRows
        $english['return/row_elite_rager'] = New-RegistryRow 'Berserkers' '狂暴者'
        { Get-RegistryRows $document (New-RegistryRun $english) } | Should -Throw 'execution_static_mismatch:return/row_elite_rager'
        $extra = Get-RegistryGoodRows
        $extra['return/row_special_spewer'] = New-RegistryRow 'Poxwalker Spewers' '噴吐者'
        $staticSpewer = Read-RegistryDocument (Get-LocalizationEnemyRegistryMainSource) (Get-LocalizationEnemyRegistrySource -WithoutSpewerZhTw)
        { Get-RegistryRows $staticSpewer (New-RegistryRun $extra) } | Should -Throw 'execution_static_mismatch:return/row_special_spewer'
        $construction = Get-RegistryGoodRows
        $construction['return/row_special_pox_hound'] = New-RegistryRow 'Pox Hounds' $null
        { Get-RegistryRows $document (New-RegistryRun (Get-RegistryGoodRows) $construction) } | Should -Throw 'execution_static_mismatch:return/row_special_pox_hound'
        $missing = Get-RegistryGoodRows
        $missing.Remove('return/row_elite_rager')
        { Get-RegistryRows $document (New-RegistryRun $missing) } | Should -Throw 'execution_missing_static_unit:return/row_elite_rager'
        $lesser = Get-RegistryGoodRows
        $lesser['return/row_melee_lesser_enemies_killed'] = New-RegistryRow 'Lesser' $null
        { Get-RegistryRows $document (New-RegistryRun $lesser) } | Should -Throw 'execution_unit_without_static_location:return/row_melee_lesser_enemies_killed'

        # Without the registry proof the label rows have no static location.
        $unproven = Read-RegistryDocument (Get-LocalizationEnemyRegistryMainSource) $null
        { Get-RegistryRows $unproven (New-RegistryRun (Get-RegistryGoodRows)) } | Should -Throw 'execution_unit_without_static_location:return/row_*'
    }

    # Scenario: Controlled execution is asked to bind the registry's mod.
    # Purpose: get_mod is bound to Another Scoreboard only for the exact proven shape, never for a mutation.
    It 'InterT832R7_BindsTheSelfModOnlyForTheProvenShape' {
        Get-LuaEnemyRegistrySelfModIdentity -Text (Get-LocalizationEnemyRegistryMainSource) |
            Should -BeExactly ([Convert]::ToHexString([Text.Encoding]::UTF8.GetBytes('AnotherScoreboard')))
        foreach ($mutation in @(Get-LocalizationEnemyRegistryMutations | Where-Object file -CEQ 'main')) {
            $sources = Get-LocalizationEnemyRegistryMutation $mutation
            Get-LuaEnemyRegistrySelfModIdentity -Text $sources.main | Should -BeNullOrEmpty -Because $mutation.name
        }
    }
}
