# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
Describe 'Finite literal pairs loop localization scanner' {
    BeforeAll {
        # Consumer gate has no LuaJIT: explicitly inject a successful compiler double.
        $PSDefaultParameterValues = @{ "*:SyntaxCompilerForTest" = { { "valid" } } }
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $layout = Get-TestRepositoryLayout -RepositoryRoot (Split-Path -Parent $PSScriptRoot)
        $scriptRoot = $layout.ScriptRoot
        $fixtures = Join-Path $PSScriptRoot 'fixtures/localization-coverage'
        Import-Module (Join-Path $scriptRoot 'LuaLocalizationScanner.psm1') -Force
        Import-Module (Join-Path $scriptRoot 'LocalizationCoverage.psm1') -Force

        function Read-TestPairsLoop {
            param([string] $Source)
            Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($Source)) -SourceId 'literal-pairs'
        }

        function Get-TestPairsSource {
            @'
local loc = {}
local extra = {
    a = { en = "A", ["zh-cn"] = "甲", ["zh-tw"] = "甲" },
    b = { en = "B" },
}
for key, value in pairs(extra) do
    loc[key] = value
end
local named = {
    x = { en = "X", ["zh-tw"] = "乙" },
}
for key, value in pairs(named) do
    loc["p_" .. key] = value
    loc["t_" .. key] = value
end
'@
        }

        function Get-TestOpenUnit {
            param($Document, [string] $Key)
            # Document units are ordered dictionaries; keep the result an array.
            ,@($Document.units | Where-Object { $_.containerPath -ceq '$' -and $_.key -ceq $Key -and -not $_.blockedReason })
        }

        function Get-TestMarkersFixture {
            param([string] $Side, [switch] $WithoutStimm)
            $text = [IO.File]::ReadAllText((Join-Path $fixtures "markers_aio.$Side.lua"), [Text.UTF8Encoding]::new($false, $true))
            if ($WithoutStimm) {
                $text = [regex]::Replace($text, '(?ms)^\tstimm = \{\n.*?^\t\},\n', '')
            }
            $text
        }
    }

    # Scenario: A literal local table of language tables is copied into the accumulator by a bare or fixed-prefix pairs loop.
    # Purpose: Restore the finite key set and keep each output bound to its literal source bytes.
    It 'UnitP10_ProjectsBareAndFixedPrefixPairsCopies' {
        $source = (Get-TestPairsSource) + [char]10 + 'return loc'

        $document = Read-TestPairsLoop $source

        @($document.units | Where-Object blockedReason).Count | Should -Be 0
        $document.units.key | Should -Be @('a', 'b', 'p_x', 't_x')
        $document.documentBlockedReasons | Should -BeNullOrEmpty
        $document.sourceInventory.languageFieldsOutsideUnits | Should -BeNullOrEmpty
        @($document.sourceInventory.methods.method | Select-Object -Unique) | Should -Be @('literal-pairs-loop')
        $a = Get-TestOpenUnit $document 'a'
        $a.generatedBinding.kind | Should -BeExactly 'literal-pairs-loop'
        $a.generatedBinding.prefix | Should -BeExactly ''
        $a.generatedBinding.sourceKey | Should -BeExactly 'a'
        $a.zhTwExpression.raw | Should -BeExactly '"甲"'
        $a.sourceExpression.raw | Should -BeExactly '"A"'
        (Get-TestOpenUnit $document 'b').zhTwExpression | Should -BeNullOrEmpty
        $prefixed = @($document.units | Where-Object key -CLike '?_x')
        $prefixed.generatedBinding.prefix | Should -Be @('p_', 't_')
        $prefixed[0].tableOpenByte | Should -Be $prefixed[1].tableOpenByte
        $raw = [Text.Encoding]::UTF8.GetBytes($source)
        foreach ($row in $prefixed) {
            [Text.Encoding]::UTF8.GetString($raw, $row.zhTwExpression.startByte, $row.zhTwExpression.lengthByte) | Should -BeExactly '"乙"'
        }
    }

    # Scenario: Exactly one proof condition of the pairs loop is broken.
    # Purpose: Keep the loop as unsupported generated output; a load-time write whose key set is not finite also blocks other outputs.
    It 'UnitP20_BlocksUnprovenPairsLoopShapes: <Case>' -ForEach @(
        @{ Case = 'shadowed iterator'; From = 'local loc = {}'; To = 'local pairs = next; local loc = {}'; PrefixedOpen = 0 }
        @{ Case = 'source table referenced elsewhere'; From = 'for key, value in pairs(extra)'; To = 'extra.c = { en = "C" }; for key, value in pairs(extra)'; PrefixedOpen = 0 }
        @{ Case = 'global source table'; From = 'local extra = {'; To = 'extra = {'; PrefixedOpen = 0 }
        @{ Case = 'computed language value'; From = 'en = "A",'; To = 'en = get_label(),'; PrefixedOpen = 1 }
        @{ Case = 'nested non-language value'; From = 'b = { en = "B" },'; To = 'b = { detail = { en = "B" } },'; PrefixedOpen = 1 }
        @{ Case = 'computed source key'; From = '    a = {'; To = '    [get_key()] = {'; PrefixedOpen = 0 }
        @{ Case = 'path separator in source key'; From = '    a = {'; To = '    ["a.b"] = {'; PrefixedOpen = 0 }
        @{ Case = 'extra body statement'; From = '    loc[key] = value'; To = '    do_other_work(); loc[key] = value'; PrefixedOpen = 1 }
        @{ Case = 'other value variable'; From = '    loc[key] = value'; To = '    loc[key] = other'; PrefixedOpen = 1 }
        @{ Case = 'same key and value variable'; From = 'for key, value in pairs(extra)'; To = 'for key, key in pairs(extra)'; PrefixedOpen = 0 }
        @{ Case = 'iterator member'; From = 'in pairs(extra)'; To = 'in pairs(extra.list)'; PrefixedOpen = 0 }
        @{ Case = 'nested in function'; From = 'for key, value in pairs(extra) do'; To = 'local f = function() for key, value in pairs(extra) do'; PrefixedOpen = 1 }
    ) {
        $source = (Get-TestPairsSource).Replace($From, $To)
        if ($Case -ceq 'nested in function') { $source = $source.Replace("    loc[key] = value`nend", "    loc[key] = value`nend end f()") }
        $source += [char]10 + 'return loc'
        $source | Should -Not -BeExactly ((Get-TestPairsSource) + [char]10 + 'return loc')

        $document = Read-TestPairsLoop $source

        @($document.units | Where-Object blockedReason).Count + @($document.documentBlockedReasons).Count | Should -BeGreaterThan 0
        (Get-TestOpenUnit $document 'a').Count | Should -Be 0
        (Get-TestOpenUnit $document 'p_x').Count | Should -Be $PrefixedOpen
    }

    # Scenario: Exactly one proof condition of the fixed-prefix loop is broken.
    # Purpose: Keep the prefixed outputs blocked; the bare copy stays proven unless the unknown write has no literal prefix.
    It 'UnitP21_BlocksUnprovenPrefixShapes: <Case>' -ForEach @(
        @{ Case = 'computed prefix'; From = 'loc["p_" .. key]'; To = 'loc[prefix .. key]'; BareOpen = 0 }
        @{ Case = 'path separator in prefix'; From = '"p_"'; To = '"p.x_"'; BareOpen = 1 }
        @{ Case = 'suffix concatenation'; From = 'loc["p_" .. key]'; To = 'loc[key .. "_p"]'; BareOpen = 0 }
        @{ Case = 'duplicate prefix'; From = 'loc["t_" .. key]'; To = 'loc["p_" .. key]'; BareOpen = 1 }
        @{ Case = 'decoded prefix ending in LF'; From = '"p_"'; To = '"p_\n"'; BareOpen = 1 }
    ) {
        $source = (Get-TestPairsSource).Replace($From, $To) + [char]10 + 'return loc'

        $document = Read-TestPairsLoop $source

        @($document.units | Where-Object blockedReason).Count | Should -BeGreaterThan 0
        (Get-TestOpenUnit $document 'p_x').Count | Should -Be 0
        (Get-TestOpenUnit $document 'a').Count | Should -Be $BareOpen
    }

    # Scenario: A projected key is also produced by a root literal, another pairs copy, or a later finite or unknown write.
    # Purpose: A collision or unknown write path must block instead of silently replacing a zh-tw row.
    It 'UnitP30_BlocksCollisionsAndUnknownWritePaths: <Case>' -ForEach @(
        @{ Case = 'root literal'; Tail = ''; From = 'local loc = {}'; To = 'local loc = { a = { en = "Root", ["zh-tw"] = "根" } }'; Blocked = 'a'; Open = 'p_x' }
        @{ Case = 'second pairs copy'; Tail = 'local more = { a = { en = "Again" } }; for key, value in pairs(more) do loc[key] = value end'; From = ''; To = ''; Blocked = 'a'; Open = 'p_x' }
        @{ Case = 'later finite lookup loop'; Tail = 'local names = { x = { en = "X" } }; for key, value in pairs(names) do loc["p_" .. key] = lookup(key) or value end'; From = ''; To = ''; Blocked = 'p_x'; Open = 't_x' }
        @{ Case = 'later loop rebinding its key'; Tail = 'local names = { y = { en = "Y" } }; for key, value in pairs(names) do key = "x"; loc["p_" .. key] = value end'; From = ''; To = ''; Blocked = 'p_x'; Open = 't_x' }
        @{ Case = 'later unknown prefixed loop'; Tail = 'for key, value in pairs(get_names()) do loc["t_" .. key] = value end'; From = ''; To = ''; Blocked = 't_x'; Open = 'p_x' }
        @{ Case = 'top-level unknown key'; Tail = 'loc[get_key()] = { en = "Unknown" }'; From = ''; To = ''; Blocked = 'p_x'; Open = $null }
        @{ Case = 'literal prefix discarded by and'; Tail = 'loc["q_" .. get_key() and get_other()] = { en = "Unknown" }'; From = ''; To = ''; Blocked = 'a'; Open = $null }
    ) {
        $source = (Get-TestPairsSource)
        if ($From) { $source = $source.Replace($From, $To) }
        $source = @($source, $Tail, 'return loc') -join [char]10

        $document = Read-TestPairsLoop $source

        (Get-TestOpenUnit $document $Blocked).Count | Should -Be 0
        @($document.units | Where-Object { $_.key -ceq $Blocked -and $_.blockedReason }).Count | Should -BeGreaterThan 0
        if ($Open) { (Get-TestOpenUnit $document $Open).Count | Should -Be 1 }
        else { @($document.units | Where-Object { $_.containerPath -ceq '$' -and -not $_.blockedReason }).Count | Should -Be 0 }
    }

    # Scenario: A function called at load time, or a descendant write, can change a projected row.
    # Purpose: Such writes are not attributed per key, so they must keep the whole document blocked.
    It 'UnitP32_LoadTimeFunctionAndDescendantWritesKeepDocumentBlocked: <Case>' -ForEach @(
        @{ Case = 'function called at load time'; Tail = 'local f = function() for key, value in pairs(loc) do loc[key] = { en = "U" } end end f()' }
        @{ Case = 'descendant write'; Tail = 'for key, value in pairs(loc) do loc[key]["zh-tw"] = "U" end' }
    ) {
        $source = @((Get-TestPairsSource), $Tail, 'return loc') -join [char]10

        $document = Read-TestPairsLoop $source

        @($document.documentBlockedReasons).Count | Should -BeGreaterThan 0
        @($document.units | Where-Object blockedReason).Count | Should -BeGreaterThan 0
    }

    # Scenario: A later finite loop writes a disjoint prefixed key set from a literal local table.
    # Purpose: Restore that key set from source so a non-colliding unproven write does not block proven outputs.
    It 'UnitP31_KeepsOutputsWhenALaterFiniteLoopIsDisjoint' {
        $tail = 'local names = { y = { en = "Y" } }; for key, value in pairs(names) do loc["p_" .. key] = lookup(key) or value end'
        $source = @((Get-TestPairsSource), $tail, 'return loc') -join [char]10

        $document = Read-TestPairsLoop $source

        foreach ($key in 'a', 'b', 'p_x', 't_x') { (Get-TestOpenUnit $document $key).Count | Should -Be 1 }
        @($document.units | Where-Object { $_.containerPath -ceq '$generated' -and $_.blockedReason -ceq 'unsupported_generated_localization_key' }).Count |
            Should -Be 1
    }

    # Scenario: Reduced real Markers OLD (Mods zh-tw) and NEW (2.18.0) rows use the M1/M2 loop shapes.
    # Purpose: Pin key, English source and zh-tw identity on both sides and the per-unit survival classification.
    It 'UnitP40_RealMarkersSliceKeepsKeySourceAndZhTwIdentity' {
        $oldText = Get-TestMarkersFixture old
        $newText = Get-TestMarkersFixture new

        $old = Read-TestPairsLoop $oldText
        $new = Read-TestPairsLoop $newText

        foreach ($document in $old, $new) {
            @($document.units | Where-Object blockedReason).Count | Should -Be 0
            $document.documentBlockedReasons | Should -BeNullOrEmpty
            $document.sourceInventory.languageFieldsOutsideUnits | Should -BeNullOrEmpty
        }
        $shared = @('tab_proximity', 'proximity_message_destination_tooltip', 'proximity_tome', 'proximity_type_tome', 'proximity_stimm', 'proximity_type_stimm')
        @($old.units.key | Sort-Object) | Should -Be @($shared | Sort-Object)
        @($new.units.key | Sort-Object) | Should -Be @(@('category_toggle_tooltip') + $shared | Sort-Object)
        $expected = @{
            tab_proximity = @('"Proximity Alerts"', '"接近警告"', '"鄰近警告"')
            proximity_message_destination_tooltip = @('"Choose where proximity alerts appear."', '"接近警告的顯示位置。"', '"顯示鄰近警告的位置"')
            proximity_stimm = @('"Stimm"', '"興奮劑"', '"刺激劑"')
            proximity_type_stimm = @('"Stimm"', '"興奮劑"', '"刺激劑"')
            proximity_tome = @('"Tome"', '"書籍"', '"書籍"')
        }
        foreach ($key in $expected.Keys) {
            $oldUnit = Get-TestOpenUnit $old $key
            $newUnit = Get-TestOpenUnit $new $key
            $newUnit.sourceExpression.raw | Should -BeExactly $expected[$key][0]
            $oldUnit.zhTwExpression.raw | Should -BeExactly $expected[$key][1]
            $newUnit.zhTwExpression.raw | Should -BeExactly $expected[$key][2]
            $newUnit.unitId | Should -BeExactly $oldUnit.unitId
        }
        $newRaw = [Text.Encoding]::UTF8.GetBytes($newText)
        foreach ($unit in $new.units) {
            [Text.Encoding]::UTF8.GetString($newRaw, $unit.zhTwExpression.startByte, $unit.zhTwExpression.lengthByte) |
                Should -BeExactly $unit.zhTwExpression.raw
        }
        $survival = @{}
        foreach ($row in (Get-LocalizationZhTwSurvival $old.units $new.units)) { $survival[$row.key] = $row.reason }
        $survival.tab_proximity | Should -BeExactly 'preserve_old_zh_tw'
        $survival.proximity_stimm | Should -BeExactly 'preserve_old_zh_tw'
        $survival.proximity_type_stimm | Should -BeExactly 'preserve_old_zh_tw'
        $survival.proximity_message_destination_tooltip | Should -BeExactly 'source_changed_requires_review'
    }

    # Scenario: The real 2.18.0 subtype loop overwrites a prefixed key through a game lookup.
    # Purpose: Keep the game-bound loop blocked and block an M2 output whose key it can overwrite.
    It 'UnitP41_RealMarkersGameLookupLoopStaysBlockedAndGuardsCollisions: <Case>' -ForEach @(
        @{ Case = 'disjoint subtype key'; Subtype = 'stimm_syringe_power_boost_pocketable'; Collides = $false }
        @{ Case = 'subtype key equal to a type key'; Subtype = 'tome'; Collides = $true }
    ) {
        $tail = @'
local proximity_subtype_names = {
	SUBTYPE = { en = "Power Stimm" },
}

for key, value in pairs(proximity_subtype_names) do
	local game_name = game_pickup_name(proximity_subtype_pickup_keys[key])

	loc["proximity_" .. key] = game_name and { en = game_name } or value
end

'@.Replace('SUBTYPE', $Subtype)
        $source = (Get-TestMarkersFixture new).Replace("return loc`n", $tail + "return loc`n")

        $document = Read-TestPairsLoop $source

        @($document.units | Where-Object { $_.containerPath -ceq '$generated' -and $_.blockedReason -ceq 'unsupported_generated_localization_key' }).key |
            Should -Be @('"proximity_"..key')
        (Get-TestOpenUnit $document 'proximity_tome').Count | Should -Be ([int](-not $Collides))
        (Get-TestOpenUnit $document 'proximity_type_tome').Count | Should -Be 1
        (Get-TestOpenUnit $document 'tab_proximity').Count | Should -Be 1
    }

    # Scenario: OLD Mods zh-tw and NEW 2.18.0 rows go through workset generation, apply and receipt verification.
    # Purpose: Prove OLD/NEW/OUTPUT key, source and zh-tw survival for the narrow M1/M2 rows.
    It 'InterP50_RealMarkersSliceOldNewOutputSurvival' {
        $repository = Join-Path $TestDrive 'markers-pairs'
        $oldMod = Join-Path $repository 'mods/markers_aio'
        $run = Join-Path $repository 'runs/markers'
        $staging = Join-Path $run 'staging/localization-workset-input/markers_aio'
        $artifacts = Join-Path $run 'review-artifacts'
        New-Item -ItemType Directory -Path $oldMod, $staging, $artifacts -Force | Out-Null
        & git -C $repository init --quiet
        & git -C $repository config user.name 'Workset Fixture'
        & git -C $repository config user.email 'workset-fixture@example.invalid'
        & git -C $repository config core.autocrlf false
        $oldFile = Join-Path $oldMod 'markers_aio_localization.lua'
        $newFile = Join-Path $staging 'markers_aio_localization.lua'
        $rawArtifact = Join-Path $artifacts 'new.lua'
        $worksetPath = Join-Path $artifacts 'localization-workset.json'
        [IO.File]::WriteAllText($oldFile, (Get-TestMarkersFixture old -WithoutStimm), [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText($newFile, (Get-TestMarkersFixture new -WithoutStimm), [Text.UTF8Encoding]::new($false))
        Copy-Item -LiteralPath $newFile -Destination $rawArtifact
        Add-TestTranslationRules -RepositoryRoot $repository
        & git -C $repository add -- mods
        & git -C $repository commit -m fixture --quiet
        $LASTEXITCODE | Should -Be 0
        $base = (& git -C $repository rev-parse HEAD).Trim()
        $generationArgs = @{
            RepositoryRoot = $repository; BaseOid = $base; ModRelativePath = 'mods/markers_aio'
            StagingModPath = $staging; OutputPath = $worksetPath; PassThru = $true
        }

        $result = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @generationArgs

        $result.status | Should -BeExactly 'ready'
        $workset = Get-Content -LiteralPath $worksetPath -Raw | ConvertFrom-Json -AsHashtable
        $actions = @{}
        foreach ($unit in $workset.units) { $actions[$unit.key] = $unit.action }
        $actions.tab_proximity | Should -BeExactly 'RESTORE_OLD_ZH_TW'
        $actions.proximity_message_destination_tooltip | Should -BeExactly 'AI_REQUIRED'
        $actions.category_toggle_tooltip | Should -BeExactly 'AI_REQUIRED'
        $actions.proximity_tome | Should -BeExactly 'NONE'
        $actions.proximity_type_tome | Should -BeExactly 'NONE'
        foreach ($unit in @($workset.units | Where-Object action -CEQ 'AI_REQUIRED')) { $unit.reviewStatus = 'preserved' }
        $workset | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $worksetPath

        $applied = & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $worksetPath -PassThru

        $applied.editCount | Should -Be 1
        $receiptArgs = @{
            WorksetPath = $worksetPath; NewPath = $rawArtifact; MergedPath = $newFile; RepositoryRoot = $repository
            ExpectedBaseOid = $base; ExpectedModRelativePath = 'mods/markers_aio'; PassThru = $true
        }
        (& (Join-Path $scriptRoot 'Test-LocalizationWorksetReceipt.ps1') @receiptArgs).result | Should -BeExactly 'passed'
        $old = Get-LuaLocalizationDocument -Path $oldFile -SourceId 'literal-pairs'
        $new = Get-LuaLocalizationDocument -Path $rawArtifact -SourceId 'literal-pairs'
        $output = Get-LuaLocalizationDocument -Path $newFile -SourceId 'literal-pairs'
        @($output.units | Where-Object blockedReason).Count | Should -Be 0
        @($output.units.key | Sort-Object) | Should -Be @($new.units.key | Sort-Object)
        $expectedZhTw = @{
            tab_proximity = '"接近警告"'
            proximity_message_destination_tooltip = '"顯示鄰近警告的位置"'
            category_toggle_tooltip = '"顯示或隱藏此設定類別。停用時，其個別設定與標記功能都會被忽略。"'
            proximity_tome = '"書籍"'
            proximity_type_tome = '"書籍"'
        }
        foreach ($key in $expectedZhTw.Keys) {
            $outputUnit = Get-TestOpenUnit $output $key
            $outputUnit.zhTwExpression.raw | Should -BeExactly $expectedZhTw[$key]
            $outputUnit.sourceExpression.raw | Should -BeExactly (Get-TestOpenUnit $new $key).sourceExpression.raw
            $outputUnit.generatedBinding.kind | Should -BeExactly 'literal-pairs-loop'
        }
        (Get-TestOpenUnit $old 'tab_proximity').zhTwExpression.raw | Should -BeExactly $expectedZhTw.tab_proximity
    }

    # Scenario: OLD and NEW disagree on the zh-tw of a source table shared by two fixed-prefix outputs.
    # Purpose: Restore OLD zh-tw with one write to the shared field when every output of the table restores the same literal.
    It 'InterP51_SharedPrefixRestoreWritesOnce' {
        $repository = Join-Path $TestDrive 'markers-shared'
        $oldMod = Join-Path $repository 'mods/markers_aio'
        $run = Join-Path $repository 'runs/markers'
        $staging = Join-Path $run 'staging/localization-workset-input/markers_aio'
        $artifacts = Join-Path $run 'review-artifacts'
        New-Item -ItemType Directory -Path $oldMod, $staging, $artifacts -Force | Out-Null
        & git -C $repository init --quiet
        & git -C $repository config user.name 'Workset Fixture'
        & git -C $repository config user.email 'workset-fixture@example.invalid'
        & git -C $repository config core.autocrlf false
        $newFile = Join-Path $staging 'markers_aio_localization.lua'
        $rawArtifact = Join-Path $artifacts 'new.lua'
        $worksetPath = Join-Path $artifacts 'localization-workset.json'
        [IO.File]::WriteAllText((Join-Path $oldMod 'markers_aio_localization.lua'), (Get-TestMarkersFixture old), [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText($newFile, (Get-TestMarkersFixture new), [Text.UTF8Encoding]::new($false))
        Copy-Item -LiteralPath $newFile -Destination $rawArtifact
        Add-TestTranslationRules -RepositoryRoot $repository
        & git -C $repository add -- mods
        & git -C $repository commit -m fixture --quiet
        $base = (& git -C $repository rev-parse HEAD).Trim()
        $generationArgs = @{
            RepositoryRoot = $repository; BaseOid = $base; ModRelativePath = 'mods/markers_aio'
            StagingModPath = $staging; OutputPath = $worksetPath; PassThru = $true
        }

        $result = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @generationArgs

        $result.status | Should -BeExactly 'ready'
        $workset = Get-Content -LiteralPath $worksetPath -Raw | ConvertFrom-Json -AsHashtable
        $stimm = @($workset.units | Where-Object key -CLike 'proximity*_stimm')
        $stimm.Count | Should -Be 2
        $stimm.action | Should -Be @('RESTORE_OLD_ZH_TW', 'RESTORE_OLD_ZH_TW')
        $stimm.old.zhTwExpression.raw | Should -Be @('"興奮劑"', '"興奮劑"')
        foreach ($unit in @($workset.units | Where-Object action -CEQ 'AI_REQUIRED')) { $unit.reviewStatus = 'preserved' }
        $workset | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $worksetPath

        $applied = & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $worksetPath -PassThru

        $applied.editCount | Should -Be 2
        $receiptArgs = @{
            WorksetPath = $worksetPath; NewPath = $rawArtifact; MergedPath = $newFile; RepositoryRoot = $repository
            ExpectedBaseOid = $base; ExpectedModRelativePath = 'mods/markers_aio'; PassThru = $true
        }
        (& (Join-Path $scriptRoot 'Test-LocalizationWorksetReceipt.ps1') @receiptArgs).result | Should -BeExactly 'passed'
        $output = Get-LuaLocalizationDocument -Path $newFile -SourceId 'literal-pairs'
        foreach ($key in @('proximity_stimm', 'proximity_type_stimm')) {
            (Get-TestOpenUnit $output $key).zhTwExpression.raw | Should -BeExactly '"興奮劑"'
        }
        ([regex]::Matches([IO.File]::ReadAllText($newFile), '興奮劑')).Count | Should -Be 1
    }

    # Scenario: The shared stimm table cannot be restored as one consistent literal.
    # Purpose: Keep both outputs blocked and leave the NEW bytes untouched.
    It 'InterP52_SharedPrefixRestoreStaysBlocked: <Case>' -ForEach @(
        @{ Case = 'OLD zh-tw is not a plain literal'; From = '["zh-tw"] = "興奮劑"'; To = '["zh-tw"] = "興奮" .. "劑"' }
        @{ Case = 'OLD source differs'; From = "`ten = `"Stimm`","; To = "`ten = `"Stimms`"," }
    ) {
        $repository = Join-Path $TestDrive ('markers-shared-' + [guid]::NewGuid().ToString('N'))
        $oldMod = Join-Path $repository 'mods/markers_aio'
        $staging = Join-Path $repository 'runs/markers/staging/localization-workset-input/markers_aio'
        $worksetPath = Join-Path $repository 'runs/markers/review-artifacts/localization-workset.json'
        New-Item -ItemType Directory -Path $oldMod, $staging, (Split-Path -Parent $worksetPath) -Force | Out-Null
        & git -C $repository init --quiet
        & git -C $repository config user.name 'Workset Fixture'
        & git -C $repository config user.email 'workset-fixture@example.invalid'
        & git -C $repository config core.autocrlf false
        $newFile = Join-Path $staging 'markers_aio_localization.lua'
        $oldText = Get-TestMarkersFixture old
        $oldText.Contains($From) | Should -BeTrue
        [IO.File]::WriteAllText((Join-Path $oldMod 'markers_aio_localization.lua'), $oldText.Replace($From, $To), [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText($newFile, (Get-TestMarkersFixture new), [Text.UTF8Encoding]::new($false))
        $before = (Get-FileHash -LiteralPath $newFile).Hash
        Add-TestTranslationRules -RepositoryRoot $repository
        & git -C $repository add -- mods
        & git -C $repository commit -m fixture --quiet
        $base = (& git -C $repository rev-parse HEAD).Trim()
        $generationArgs = @{
            RepositoryRoot = $repository; BaseOid = $base; ModRelativePath = 'mods/markers_aio'
            StagingModPath = $staging; OutputPath = $worksetPath; PassThru = $true
        }

        $result = & (Join-Path $scriptRoot 'New-LocalizationWorkset.ps1') @generationArgs

        $workset = Get-Content -LiteralPath $worksetPath -Raw | ConvertFrom-Json -AsHashtable
        $stimm = @($workset.units | Where-Object key -CLike 'proximity*_stimm')
        $stimm.Count | Should -Be 2
        @($stimm | Where-Object action -CEQ 'RESTORE_OLD_ZH_TW').Count | Should -Be 0
        { & (Join-Path $scriptRoot 'Apply-LocalizationWorkset.ps1') -WorksetPath $worksetPath -PassThru } | Should -Throw
        (Get-FileHash -LiteralPath $newFile).Hash | Should -BeExactly $before
    }
}
