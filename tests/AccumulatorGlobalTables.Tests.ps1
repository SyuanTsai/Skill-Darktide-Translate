# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
Describe 'Global registration in named-accumulator documents (Markers spillway name)' {
    BeforeAll {
        # Consumer gate has no LuaJIT: explicitly inject a successful compiler double.
        $PSDefaultParameterValues = @{ "*:SyntaxCompilerForTest" = { { "valid" } } }
        $scripts = Join-Path $PSScriptRoot '../skills/auto-update-darktide-mod/scripts'
        Import-Module (Join-Path $scripts 'LuaLocalizationScanner.psm1') -Force
        Import-Module (Join-Path $scripts 'LocalizationCoverage.psm1') -Force
        $script:entry = "`tmod_marker_x = {`n`t`ten = `"X`",`n`t`t[`"zh-tw`"] = `"乙`",`n`t},`n"
        function New-GlobalSource([hashtable] $Edit = @{}) {
            $parts = [ordered]@{
                header = "local mod = get_mod(`"markers_aio`")"
                before = ''
                call = "mod:add_global_localize_strings({`n$script:entry})"
                after = ''
            }
            foreach ($name in $Edit.Keys) { $parts[$name] = $Edit[$name] }
            "$($parts.header)`n$($parts.before)`nlocal loc = {`n`ta = { en = `"A`", [`"zh-tw`"] = `"甲`" },`n}`n$($parts.call)`n$($parts.after)`nreturn loc`n"
        }
        function Read-GlobalDocument([hashtable] $Edit = @{}) {
            Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes((New-GlobalSource $Edit))) -SourceId 'markers-global'
        }
        function Get-GlobalUnits($Document) { @($Document.units | Where-Object { [string]$_.containerPath -ceq 'global' }) }
    }

    # Scenario: Given a chunk-level global registration of literal language tables, When the accumulator document is scanned, Then each entry is a global unit.
    # Purpose: the global row emitted by execution gets its static location.
    It 'UnitT7485_global units positive <Name>' -ForEach @(
        @{Name='Markers shape'; Edit=@{}; Keys='mod_marker_x'}
        @{Name='two entries and bracket key'; Edit=@{ call = "mod:add_global_localize_strings({`n`tmod_marker_x = { en = `"X`", [`"zh-tw`"] = `"乙`" },`n`t[`"y`"] = { en = `"Y`" },`n})" }; Keys='mod_marker_x,y'}
        @{Name='mod members and methods elsewhere'; Edit=@{ before = 'mod.v = "1"; mod:info("x")' }; Keys='mod_marker_x'}
    ) {
        $document = Read-GlobalDocument $Edit
        (@(Get-GlobalUnits $document | ForEach-Object key) -join ',') | Should -BeExactly $Keys
        $unit = @(Get-GlobalUnits $document)[0]
        $unit.blockedReason | Should -BeNullOrEmpty
        $unit.zhTwExpression.raw | Should -BeExactly '"乙"'
    }

    # Scenario: Given one condition broken, When scanned, Then no global unit is read.
    # Purpose: only the exact statement shape with a proven mod binding is a static location.
    It 'UnitT7485_global units negative <Name>' -ForEach @(
        @{Name='mod declared later'; Edit=@{ header = 'local x = 1'; before = 'local mod = get_mod("markers_aio")' }}
        @{Name='mod not get_mod'; Edit=@{ header = 'local mod = make("markers_aio")' }}
        @{Name='mod passed as a value'; Edit=@{ after = 'f(mod)' }}
        @{Name='mod reassigned'; Edit=@{ after = 'mod = other' }}
        @{Name='inside a function'; Edit=@{ call = "local function g()`nmod:add_global_localize_strings({`n`tmod_marker_x = {`n`t`ten = `"X`",`n`t`t[`"zh-tw`"] = `"乙`",`n`t},`n})`nend" }}
        @{Name='inside a block'; Edit=@{ call = "do`nmod:add_global_localize_strings({`n`tmod_marker_x = {`n`t`ten = `"X`",`n`t`t[`"zh-tw`"] = `"乙`",`n`t},`n})`nend" }}
        @{Name='non-literal value'; Edit=@{ call = "mod:add_global_localize_strings({`n`tmod_marker_x = { en = name },`n})" }}
        @{Name='computed key'; Edit=@{ call = "mod:add_global_localize_strings({`n`t[k] = { en = `"X`" },`n})" }}
        @{Name='table not a constructor'; Edit=@{ call = "local t = {}`nmod:add_global_localize_strings(t)" }}
        @{Name='extra argument'; Edit=@{ call = "mod:add_global_localize_strings({`n`tmod_marker_x = {`n`t`ten = `"X`",`n`t`t[`"zh-tw`"] = `"乙`",`n`t},`n}, x)" }}
        @{Name='empty table'; Edit=@{ call = 'mod:add_global_localize_strings({})' }}
        @{Name='operand of an expression'; Edit=@{ call = "local r = f() or mod:add_global_localize_strings({`n`tmod_marker_x = {`n`t`ten = `"X`",`n`t`t[`"zh-tw`"] = `"乙`",`n`t},`n})" }}
        @{Name='call result used'; Edit=@{ call = "local r = mod:add_global_localize_strings({`n`tmod_marker_x = {`n`t`ten = `"X`",`n`t`t[`"zh-tw`"] = `"乙`",`n`t},`n})" }}
        @{Name='chained call'; Edit=@{ call = "mod:add_global_localize_strings({`n`tmod_marker_x = {`n`t`ten = `"X`",`n`t`t[`"zh-tw`"] = `"乙`",`n`t},`n}).x = 1" }}
        @{Name='other method'; Edit=@{ call = "mod:add_localize_strings({`n`tmod_marker_x = {`n`t`ten = `"X`",`n`t`t[`"zh-tw`"] = `"乙`",`n`t},`n})" }}
    ) {
        $document = Read-GlobalDocument $Edit
        @(Get-GlobalUnits $document).Count | Should -Be 0
    }

    # Scenario: Given a return-table document without the prelude guard, When scanned, Then the accumulator rule does not read its global call.
    # Purpose: the rule applies only to named-accumulator documents; other shapes keep the prelude grammar.
    It 'UnitT7485_not a named accumulator' {
        $source = "local mod = get_mod(`"markers_aio`")`nmod:add_global_localize_strings({`n`tmod_marker_x = { en = `"X`" },`n})`nreturn {`n`ta = { en = `"A`" },`n}`n"
        $document = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) -SourceId 'markers-global'
        @(Get-GlobalUnits $document).Count | Should -Be 0
    }

    # Scenario: Given execution rows for the root and global sections, When matched, Then the global row is a located static unit compared with its literal.
    # Purpose: clears execution_unit_without_static_location for the Markers spillway name while keeping the value check.
    It 'UnitT7486_global execution rows <Name>' -ForEach @(
        @{Name='proven'; Row=@{ en = 'X'; 'zh-tw' = '乙' }; Failure=$null}
        @{Name='observed value differs'; Row=@{ en = 'Z'; 'zh-tw' = '乙' }; Failure='execution_static_mismatch:global/mod_marker_x'}
    ) {
        $document = Read-GlobalDocument
        $document.units = @($document.units | Where-Object { -not $_.blockedReason })
        $units = @{ 'return/a' = @{ en = 'A'; 'zh-tw' = '甲' } }
        $globals = @{ 'global/mod_marker_x' = $Row }
        $run = @{ output = [ordered]@{ units = $units; globalStrings = $globals; constructionUnits = $units; constructionGlobalStrings = $globals
            generatedKeyWrites = @(); gameSource = @{ files = @(@{ path = 'scripts/x.lua' }) }; constructorDuplicates = @() } }
        $call = { & (Get-Module LocalizationCoverage) { param($d, $r) Get-ExecutionRows $d $r 'zh-tw' } $document $run }
        if ($Failure) { $call | Should -Throw $Failure; return }
        $rows = & $call
        $unit = @(Get-GlobalUnits $document)[0]
        $rows.byId[$unit.unitId].en | Should -BeExactly 'X'
    }

    # Scenario: Given the same execution rows without the scanner rule, When matched, Then the global row has no static location.
    # Purpose: documents the failure the rule clears.
    It 'UnitT7486_global row without a global unit is blocked' {
        $document = Read-GlobalDocument @{ after = 'f(mod)' }
        $document.units = @($document.units | Where-Object { -not $_.blockedReason })
        $units = @{ 'return/a' = @{ en = 'A'; 'zh-tw' = '甲' } }
        $globals = @{ 'global/mod_marker_x' = @{ en = 'X'; 'zh-tw' = '乙' } }
        $run = @{ output = [ordered]@{ units = $units; globalStrings = $globals; constructionUnits = $units; constructionGlobalStrings = $globals
            generatedKeyWrites = @(); gameSource = @{ files = @(@{ path = 'scripts/x.lua' }) }; constructorDuplicates = @() } }
        { & (Get-Module LocalizationCoverage) { param($d, $r) Get-ExecutionRows $d $r 'zh-tw' } $document $run } |
            Should -Throw 'execution_unit_without_static_location:global/mod_marker_x'
    }
}
