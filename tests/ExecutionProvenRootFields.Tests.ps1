# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
Describe 'Unproven source fields of execution-matched root rows (Markers mod_name rows)' {
    BeforeAll {
        # Consumer gate has no LuaJIT: explicitly inject a successful compiler double.
        $PSDefaultParameterValues = @{ "*:SyntaxCompilerForTest" = { { "valid" } } }
        $scripts = Join-Path $PSScriptRoot '../skills/auto-update-darktide-mod/scripts'
        Import-Module (Join-Path $scripts 'LuaLocalizationScanner.psm1') -Force
        Import-Module (Join-Path $scripts 'LocalizationCoverage.psm1') -Force
        # Markers shape: mod_name reads a constant name table, including a non-target language.
        $script:source = "local mod = get_mod(`"m`")`nlocal mod_name = { en = `"Markers`", ru = `"M`", [`"zh-tw`"] = `"標記`" }`n" +
            "local loc = {`n`tmod_name = { en = mod_name.en, ru = mod_name.ru, [`"zh-tw`"] = mod_name[`"zh-tw`"] },`n`ta = { en = `"A`" },`n}`nreturn loc`n"
        $script:reason = 'unproven_source_fields: mod_name'
        function Read-RootDocument {
            $document = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($script:source)) -SourceId 'markers-root'
            $document
        }
        function New-Run([hashtable] $Final, [bool] $GameSource = $true) {
            $construction = @{ 'return/mod_name' = @{ en = 'Markers'; 'zh-tw' = '標記' }; 'return/a' = @{ en = 'A' } }
            $units = @{ 'return/mod_name' = $Final; 'return/a' = @{ en = 'A' } }
            $files = if ($GameSource) { @(@{ path = 'scripts/x.lua' }) } else { @() }
            @{ output = [ordered]@{ units = $units; globalStrings = @{}; constructionUnits = $construction; constructionGlobalStrings = @{}
                generatedKeyWrites = @(); gameSource = @{ files = $files }; constructorDuplicates = @() } }
        }
        function Get-Rows($Document, $Run) {
            & (Get-Module LocalizationCoverage) { param($d, $r) Get-ExecutionRows $d $r 'zh-tw' } $Document $Run
        }
        function Get-Resolved($Document, $Run, $Rows) {
            $coverage = @{ blockedReasons = @($script:reason); blockedUnits = @() }
            @(& (Get-Module LocalizationCoverage) { param($d, $c, $r, $rows) Get-ExecutionResolvedReasons $d $c ([byte[]]@()) $r $true $null $rows } $Document $coverage $Run $Rows)
        }
    }

    # Scenario: Given a root row whose en and zh-tw were matched by the game-source comparison, When reasons are resolved, Then its unproven source fields are resolved.
    # Purpose: the constant-table rows are proven by execution, and the non-target language is observed as text.
    It 'UnitT7489_matched root row is resolved' {
        $document = Read-RootDocument
        $run = New-Run @{ en = 'Markers'; ru = 'M'; 'zh-tw' = '標記' }
        $rows = Get-Rows $document $run
        Get-Resolved $document $run $rows | Should -Contain $script:reason
    }

    # Scenario: Given one condition broken, When reasons are resolved, Then the unproven source fields stay.
    # Purpose: every gap must belong to one matched, unblocked root unit, and other languages must be observed as supported values.
    It 'UnitT7489_unresolved <Name>' -ForEach @(
        @{Name='no execution rows'; Edit='rows'}
        @{Name='not game-source mode'; Edit='gameSource'}
        @{Name='unit not matched'; Edit='unmatched'}
        @{Name='unit blocked'; Edit='blocked'}
        @{Name='other language missing from the final row'; Edit='noRu'}
        @{Name='other language not a supported value'; Edit='badRu'}
        @{Name='gap of another reason'; Edit='reason'}
        @{Name='gap below a nested path'; Edit='nested'}
        @{Name='two root units with the key'; Edit='twoUnits'}
        @{Name='no gaps'; Edit='noGaps'}
    ) {
        $document = Read-RootDocument
        $final = @{ en = 'Markers'; ru = 'M'; 'zh-tw' = '標記' }
        if ($Edit -ceq 'noRu') { $final.Remove('ru') }
        if ($Edit -ceq 'badRu') { $final.ru = 5 }
        $run = New-Run $final
        $rows = Get-Rows $document $run
        $unit = @($document.units | Where-Object key -CEQ 'mod_name')[0]
        switch ($Edit) {
            'rows' { $rows = $null }
            'gameSource' { $run.output.gameSource.files = @() }
            'unmatched' { $rows.byId.Remove([string]$unit.unitId) }
            'blocked' { $unit.blockedReason = 'x' }
            'reason' { @($document.sourceInventory.unprovenFields)[0].reason = 'duplicate_static_key' }
            'nested' { @($document.sourceInventory.unprovenFields)[0].keyPath = '$.mod_name.inner.en' }
            'twoUnits' { $document.units = @($document.units) + @([ordered]@{ containerPath = '$'; key = 'mod_name'; unitId = 'other'; blockedReason = $null }) }
            'noGaps' { $document.sourceInventory.unprovenFields = @() }
        }
        Get-Resolved $document $run $rows | Should -Not -Contain $script:reason
    }
}
