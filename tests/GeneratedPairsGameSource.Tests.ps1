# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
Describe 'Literal pairs loop units in game-source execution (Markers category toggles)' {
    BeforeAll {
        # Consumer gate has no LuaJIT: explicitly inject a successful compiler double.
        $PSDefaultParameterValues = @{ "*:SyntaxCompilerForTest" = { { "valid" } } }
        $scripts = Join-Path $PSScriptRoot '../skills/auto-update-darktide-mod/scripts'
        Import-Module (Join-Path $scripts 'LuaLocalizationScanner.psm1') -Force
        Import-Module (Join-Path $scripts 'LocalizationCoverage.psm1') -Force
        # Markers shape: a literal local table copied into the root accumulator.
        function New-PairsSource([string] $Prefix = '') {
            $target = if ($Prefix) { "loc[`"$Prefix`" .. key]" } else { 'loc[key]' }
            "local mod = get_mod(`"markers_aio`")`nlocal loc = {`n`ta = { en = `"A`", [`"zh-tw`"] = `"甲`" },`n}`n" +
                "local extra = {`n`ttab_x = { en = `"X`", [`"zh-tw`"] = `"乙`" },`n}`n" +
                "for key, value in pairs(extra) do`n`t$target = value`nend`nreturn loc`n"
        }
        function Read-PairsDocument([string] $Prefix) {
            $document = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes((New-PairsSource $Prefix))) -SourceId 'markers-pairs'
            $document.units = @($document.units | Where-Object { -not $_.blockedReason })
            $document
        }
        function Invoke-Rows($Document, [string] $Key, [hashtable] $Row, [string[]] $Generated, [switch] $NoGameSource) {
            $units = @{ 'return/a' = @{ en = 'A'; 'zh-tw' = '甲' } }
            $units[$Key] = $Row
            $files = if ($NoGameSource) { @() } else { @(@{ path = 'scripts/x.lua' }) }
            $run = @{ output = [ordered]@{ units = $units; globalStrings = @{}; constructionUnits = $units; constructionGlobalStrings = @{}
                generatedKeyWrites = $Generated; gameSource = @{ files = $files }; constructorDuplicates = @() } }
            & (Get-Module LocalizationCoverage) { param($d, $r) Get-ExecutionRows $d $r 'zh-tw' } $Document $run
        }
    }

    # Scenario: Given a unit located through a proven literal pairs loop, When its row is a generated write in game-source mode, Then it is matched to the static unit.
    # Purpose: the loop write is the unit's own write; the observed row is still compared with the static source row.
    It 'UnitT7484_pairs loop unit positive <Name>' -ForEach @(
        @{Name='plain key'; Prefix=''; Key='tab_x'}
        @{Name='literal prefix'; Prefix='p_'; Key='p_tab_x'}
    ) {
        $document = Read-PairsDocument $Prefix
        $unit = @($document.units | Where-Object key -CEQ $Key)[0]
        $unit.generatedBinding.kind | Should -BeExactly 'literal-pairs-loop'
        $rows = Invoke-Rows $document "return/$Key" @{ en = 'X'; 'zh-tw' = '乙' } @("return/$Key")
        $rows.byId[$unit.unitId].en | Should -BeExactly 'X'
        $rows.generated.Count | Should -Be 0
    }

    # Scenario: Given the game-pickup fallback binding, When its row is a generated write, Then it is matched like the plain loop.
    # Purpose: unmapped Markers pickup names are ordinary translation units located in the name table.
    It 'UnitT7484_game-pickup fallback binding' {
        $document = Read-PairsDocument 'p_'
        $unit = @($document.units | Where-Object key -CEQ 'p_tab_x')[0]
        $unit.generatedBinding.kind = 'game-pickup-fallback'
        $rows = Invoke-Rows $document 'return/p_tab_x' @{ en = 'X'; 'zh-tw' = '乙' } @('return/p_tab_x')
        $rows.byId[$unit.unitId].en | Should -BeExactly 'X'
    }

    # Scenario: Given one condition of the rule broken, When the generated row is matched in game-source mode, Then the proof stays blocked.
    # Purpose: only an exact root binding of a proven loop clears the generated-write check; the value check still applies.
    It 'UnitT7484_pairs loop unit negative <Name>' -ForEach @(
        @{Name='observed row differs'; Edit='none'; Row=@{ en = 'Y'; 'zh-tw' = '乙' }; Failure='execution_static_mismatch:return/tab_x'}
        @{Name='no binding'; Edit='drop'; Row=@{ en = 'X'; 'zh-tw' = '乙' }; Failure='execution_unit_without_static_location:return/tab_x'}
        @{Name='other binding kind'; Edit='kind'; Row=@{ en = 'X'; 'zh-tw' = '乙' }; Failure='execution_unit_without_static_location:return/tab_x'}
        @{Name='binding names another key'; Edit='sourceKey'; Row=@{ en = 'X'; 'zh-tw' = '乙' }; Failure='execution_unit_without_static_location:return/tab_x'}
        @{Name='empty source key'; Edit='emptySource'; Row=@{ en = 'X'; 'zh-tw' = '乙' }; Failure='execution_unit_without_static_location:return/tab_x'}
        @{Name='prefix not text'; Edit='prefix'; Row=@{ en = 'X'; 'zh-tw' = '乙' }; Failure='execution_unit_without_static_location:return/tab_x'}
    ) {
        $document = Read-PairsDocument ''
        $unit = @($document.units | Where-Object key -CEQ 'tab_x')[0]
        switch ($Edit) {
            'drop' { $unit.Remove('generatedBinding') }
            'kind' { $unit.generatedBinding.kind = 'numeric-loop' }
            'sourceKey' { $unit.generatedBinding.sourceKey = 'tab_y' }
            'emptySource' { $unit.generatedBinding.prefix = 'tab_x'; $unit.generatedBinding.sourceKey = '' }
            'prefix' { $unit.generatedBinding.prefix = $null }
        }
        { Invoke-Rows $document 'return/tab_x' $Row @('return/tab_x') } | Should -Throw $Failure
    }

    # Scenario: Given a duplicate group, a nested container or a blocked unit, When the loop binding is tested, Then it is not accepted.
    # Purpose: a loop-written key must be one unblocked static unit at the root.
    It 'UnitT7484_duplicate group, nested or blocked unit is not accepted' {
        $document = Read-PairsDocument ''
        $unit = @($document.units | Where-Object key -CEQ 'tab_x')[0]
        $result = & (Get-Module LocalizationCoverage) { param($u) Test-ExecutionLiteralPairsLoopUnit $u ([ordered]@{ key = 'return/tab_x' }) } $unit
        $result | Should -BeFalse
        (& (Get-Module LocalizationCoverage) { param($u) Test-ExecutionLiteralPairsLoopUnit $u $null } $unit) | Should -BeTrue
        $unit.containerPath = '$.extra'
        (& (Get-Module LocalizationCoverage) { param($u) Test-ExecutionLiteralPairsLoopUnit $u $null } $unit) | Should -BeFalse
        $unit.containerPath = '$'
        $unit.blockedReason = 'x'
        (& (Get-Module LocalizationCoverage) { param($u) Test-ExecutionLiteralPairsLoopUnit $u $null } $unit) | Should -BeFalse
    }
    # Scenario: Given a generated write located by a proven literal pairs loop unit, When the OLD/NEW generated pair is checked, Then it is not a missing static location.
    # Purpose: the pair check accepts only loop-located rows; any other located generated write still blocks.
    It 'UnitT7496_generated pair skips loop-located rows <Name>' -ForEach @(
        @{Name='loop-located on both sides'; Edit='none'; Failure=$null}
        @{Name='NEW row not loop-located'; Edit='newNotLoop'; Failure='*execution_unit_without_static_location:return/tab_x*'}
        @{Name='OLD row not loop-located'; Edit='oldNotLoop'; Failure='*execution_unit_without_static_location:return/tab_x*'}
        @{Name='another located generated write'; Edit='otherWrite'; Failure='*execution_unit_without_static_location:return/a*'}
        @{Name='proven passthrough row'; Edit='passthrough'; Failure=$null}
        @{Name='passthrough on the other side only'; Edit='passthroughOther'; Failure='*execution_unit_without_static_location:return/a*'}
    ) {
        $document = Read-PairsDocument ''
        $old = Invoke-Rows $document 'return/tab_x' @{ en = 'X'; 'zh-tw' = '乙' } @('return/tab_x')
        $new = Invoke-Rows $document 'return/tab_x' @{ en = 'X'; 'zh-tw' = '乙' } @('return/tab_x')
        $old.loopLocated.Contains('return/tab_x') | Should -BeTrue
        switch ($Edit) {
            'newNotLoop' { $new.loopLocated.Clear() }
            'oldNotLoop' { $old.loopLocated.Clear() }
            'otherWrite' { $null = $new.generatedWrites.Add('return/a') }
            'passthrough' { $null = $new.generatedWrites.Add('return/a'); $new.passthrough['return/a'] = $new.rows['return/a'] }
            'passthroughOther' { $null = $new.generatedWrites.Add('return/a'); $old.passthrough['return/a'] = $old.rows['return/a'] }
        }
        $module = Get-Module LocalizationCoverage
        $check = { & $module { param($o, $n) Assert-GeneratedExecutionPair $o $n } $old $new }
        if ($null -eq $Failure) { $check | Should -Not -Throw } else { $check | Should -Throw $Failure }
    }

    # Scenario: Given a generated write located by a static unit outside game-source mode, When rows are built, Then it is not loop-located.
    # Purpose: the skip exists only where the game-source literal pairs rule matched the unit.
    It 'UnitT7496_no loop location outside game source' {
        $document = Read-PairsDocument ''
        $rows = Invoke-Rows $document 'return/tab_x' @{ en = 'X'; 'zh-tw' = '乙' } @('return/tab_x') -NoGameSource
        $rows.loopLocated.Count | Should -Be 0
    }

}
