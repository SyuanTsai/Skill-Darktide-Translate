# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
Describe 'Constant string tables and setting-derived calls (Markers mod_name)' {
    BeforeAll {
        # Consumer gate has no LuaJIT: explicitly inject a successful compiler double.
        $PSDefaultParameterValues = @{ "*:SyntaxCompilerForTest" = { { "valid" } } }
        $scripts = Join-Path $PSScriptRoot '../skills/auto-update-darktide-mod/scripts'
        Import-Module (Join-Path $scripts 'LuaLocalizationScanner.psm1') -Force
        Import-Module (Join-Path $scripts 'LocalizationCoverage.psm1') -Force
        Import-Module (Join-Path $scripts 'LuaLocalizationExecution.psm1') -Force
        Import-Module (Join-Path $scripts 'LocalizationWorksetContract.psm1') -Force
        $script:templates = & (Get-Module LuaLocalizationScanner) { $script:LuaSettingTemplates }
        function Read-Document([string] $Source) {
            Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($Source)) -SourceId 'markers-mod-name'
        }
        function Get-Tables([string] $Source) {
            $tokens = & (Get-Module LuaLocalizationScanner) { param($s) @(Get-LuaTokens $s) } $Source
            & (Get-Module LuaLocalizationScanner) { param($t) Get-LuaConstantStringTables $t } $tokens
        }
        function Get-ModFunctions([string] $Source) {
            $tokens = & (Get-Module LuaLocalizationScanner) { param($s) @(Get-LuaTokens $s) } $Source
            @(& (Get-Module LuaLocalizationScanner) { param($t) Get-LuaModLocalFunctions $t } $tokens)
        }
        # Markers shape: a constant name table, mod_name / mod_name_boring read
        # it, mod_name_pizazz passes it through the mod-local gradient helper.
        function New-ModNameSource([hashtable] $Edit = @{}, [string] $Toggle = 'toggle_pizazz_v2') {
            $parts = [ordered]@{
                helper = "mod.gradientText = function(text, a, b, spaces)`n`treturn text .. `"~`"`nend"
                table = "local mod_name = {`n`ten = `"Markers`",`n`t[`"zh-tw`"] = `"標記`",`n}"
                name = "`tmod_name = {`n`t`ten = mod_name[`"en`"],`n`t`t[`"zh-tw`"] = mod_name[`"zh-tw`"],`n`t},"
                pizazz = "`tmod_name_pizazz = {`n`t`ten = mod.gradientText(mod_name[`"en`"], { 0, 128, 255 }, { 255, 0, 150 }, true),`n`t`t[`"zh-tw`"] = mod.gradientText(mod_name[`"zh-tw`"], { 0, 128, 255 }, { 255, 0, 150 }, true),`n`t},"
                boring = "`tmod_name_boring = {`n`t`ten = mod_name[`"en`"],`n`t`t[`"zh-tw`"] = mod_name[`"zh-tw`"],`n`t},"
                extra = ''
            }
            foreach ($name in $Edit.Keys) { $parts[$name] = $Edit[$name] }
            $text = @{}
            foreach ($name in $script:templates.Keys) { $text[$name] = $script:templates[$name].text }
            $toggleText = if ($Toggle) { $text[$Toggle] + "`nmod.toggle_pizazz()" } else { '' }
            "local mod = get_mod(`"markers_aio`")`n$($parts.helper)`n$($parts.table)`nlocal loc = {`n$($parts.name)`n$($parts.pizazz)`n$($parts.boring)`n" +
                "`tmarker_colour = { en = `"Colour`", [`"zh-tw`"] = `"顏色`" },`n}`n$($parts.extra)`n" +
                $text.apply_color_to_text + "`n" + $text.apply_colours + "`napply_colours()`n$toggleText`nreturn loc`n"
        }
    }

    # Scenario: Given a top-level constant string table, When it is read only through literal members, Then it is a proven constant table.
    # Purpose: rule (a) treats name["key"] like name.key only for a never-mutated table with unique literal keys.
    It 'UnitT7476_constant table positive <Name>' -ForEach @(
        @{Name='identifier and bracket keys'; Source='local t = { en = "E", ["zh-tw"] = "T" }; return { k = { en = t.en, ["zh-tw"] = t["zh-tw"] } }'; Value='{"en":"E","zh-tw":"T"}'}
        @{Name='call argument and member name'; Source='local t = { en = "E" }; local loc = { t = { en = f(t["en"], 1) } }; loc.t.x = 1; return loc'; Value='{"en":"E"}'}
    ) {
        $tables = Get-Tables $Source
        ($tables['t'][0].values | ConvertTo-Json -Compress) | Should -BeExactly $Value
    }

    # Scenario: Given one unsafe property of the table or of one use, When the tables are proven, Then the table is not proven.
    # Purpose: every condition of rule (a) is required on its own.
    It 'UnitT7476_constant table negative <Name>' -ForEach @(
        @{Name='duplicate key'; Source='local t = { en = "E", ["en"] = "F" }; return { k = { en = t.en } }'}
        @{Name='non-string value'; Source='local t = { en = 1 }; return { k = { en = t.en } }'}
        @{Name='computed key'; Source='local t = { [k] = "E" }; return { k = { en = t.en } }'}
        @{Name='concatenated value'; Source='local t = { en = "E" .. "F" }; return { k = { en = t.en } }'}
        @{Name='reassignment'; Source='local t = { en = "E" }; t = { en = "F" }; return { k = { en = t.en } }'}
        @{Name='member write'; Source='local t = { en = "E" }; t.en = "F"; return { k = { en = t.en } }'}
        @{Name='bracket member write'; Source='local t = { en = "E" }; t["en"] = "F"; return { k = { en = t.en } }'}
        @{Name='member first in multiple assignment'; Source='local t = { en = "E" }; t.en, x = "F", 1; return { k = { en = t.en } }'}
        @{Name='multiple assignment'; Source='local t = { en = "E" }; x, t.en = 1, "F"; return { k = { en = t.en } }'}
        @{Name='alias'; Source='local t = { en = "E" }; local c = t; return { k = { en = t.en } }'}
        @{Name='passed table'; Source='local t = { en = "E" }; f(t); return { k = { en = t.en } }'}
        @{Name='computed index'; Source='local t = { en = "E" }; local k = "en"; return { k = { en = t[k] } }'}
        @{Name='concatenated index'; Source='local t = { en = "E" }; return { k = { en = t["e" .. "n"] } }'}
        @{Name='missing member'; Source='local t = { en = "E" }; return { k = { en = t.fr } }'}
        @{Name='member call'; Source='local t = { en = "E" }; return { k = { en = t.en() } }'}
        @{Name='parameter shadow'; Source='local t = { en = "E" }; local function f(t) end; return { k = { en = t.en } }'}
        @{Name='key only in the shadowed declaration'; Source='local t = { en = "E", fr = "F" }; local t = { en = "G" }; return { k = { en = t.fr } }'}
        @{Name='second declaration not a table'; Source='local t = { en = "E" }; local t = "x"; return { k = { en = t.en } }'}
        @{Name='use before declaration'; Source='local x = t.en; local t = { en = "E" }; return { k = { en = t.en } }'}
        @{Name='nested declaration'; Source='local function f() local t = { en = "E" } end; return { k = { en = "x" } }'}
        @{Name='positional value'; Source='local t = { "E", en = "F" }; return { k = { en = t.en } }'}
    ) {
        $tables = Get-Tables $Source
        @($tables.Keys) | Should -Not -Contain 't'
    }

    # Scenario: Given a resolvable value, When the execution host resolves it at its byte position, Then the nearest preceding declaration and literal concatenations apply.
    # Purpose: rule (a) follows Lua lexical scope for chunk-level redeclarations (Markers `colours`) and the existing name.member concatenation form.
    It 'UnitT7481_resolve constant values <Name>' -ForEach @(
        @{Name='single reference'; Raw='t["zh-tw"]'; Position=1000; Expected='G'}
        @{Name='first declaration in scope'; Raw='t.en'; Position=30; Expected='E'}
        @{Name='concatenation'; Raw='"(" .. t.en .. ")"'; Position=1000; Expected='(F)'}
        @{Name='before any declaration'; Raw='t.en'; Position=0; Expected=$null}
        @{Name='literal only'; Raw='"a" .. "b"'; Position=1000; Expected=$null}
        @{Name='parenthesised'; Raw='("(" .. t.en)'; Position=1000; Expected=$null}
        @{Name='call operand'; Raw='f() .. t.en'; Position=1000; Expected=$null}
        @{Name='missing key'; Raw='t.fr'; Position=1000; Expected=$null}
    ) {
        $source = 'local t = { en = "E" }; local x = t.en; local t = { en = "F", ["zh-tw"] = "G" }; return { k = { en = t.en } }'
        $document = Read-Document $source
        (Resolve-LuaConstantTableValue $Raw $document.staticConstantTables $Position) | Should -Be $Expected
    }

    # Scenario: Given mod field definitions, When mod-local functions are proven, Then only a single chunk-level definition without other writes counts.
    # Purpose: the setting-derived call must name a mod-local function the chunk defines once.
    It 'UnitT7477_mod-local functions <Name>' -ForEach @(
        @{Name='assigned function'; Source='mod.g = function(t) return t end'; Expected='g'}
        @{Name='function statement'; Source='function mod.g(t) return t end'; Expected='g'}
        @{Name='defined twice'; Source='mod.g = function(t) return t end; mod.g = function(t) return t end'; Expected=''}
        @{Name='later reassigned'; Source='mod.g = function(t) return t end; mod.g = nil'; Expected=''}
        @{Name='computed mod access'; Source='mod.g = function(t) return t end; mod["g"] = nil'; Expected=''}
        @{Name='rawset on mod'; Source='mod.g = function(t) return t end; rawset(mod, "g", nil)'; Expected=''}
        @{Name='nested definition'; Source='local function f() mod.g = function(t) return t end end'; Expected=''}
    ) {
        ((Get-ModFunctions ("local mod = get_mod(`"m`")`n" + $Source)) -join ',') | Should -BeExactly $Expected
    }

    # Scenario: Given the Markers mod_name rows, When scanned, Then only the toggle-bound pizazz row is a setting-derived call.
    # Purpose: rule (c) applies only to mod_name_pizazz under a proven toggle, with a mod-local helper and constant text.
    It 'UnitT7478_setting-derived flag <Name>' -ForEach @(
        @{Name='Markers shape'; Edit=@{}; Toggle='toggle_pizazz_v2'; Flag=$true}
        @{Name='v1 toggle'; Edit=@{}; Toggle='toggle_pizazz_v1'; Flag=$true}
        @{Name='no toggle template'; Edit=@{}; Toggle=$null; Flag=$false}
        @{Name='helper not mod-local'; Edit=@{ helper = 'local helper = 1' }; Toggle='toggle_pizazz_v2'; Flag=$false}
        @{Name='helper redefined'; Edit=@{ extra = 'mod.gradientText = nil' }; Toggle='toggle_pizazz_v2'; Flag=$false}
        @{Name='text argument not a constant'; Edit=@{ pizazz = "`tmod_name_pizazz = {`n`t`ten = mod.gradientText(`"M`" .. `"x`", { 0 }, { 1 }, true),`n`t`t[`"zh-tw`"] = mod.gradientText(mod_name[`"zh-tw`"], { 0 }, { 1 }, true),`n`t}," }; Toggle='toggle_pizazz_v2'; Flag=$false}
        @{Name='string argument'; Edit=@{ pizazz = "`tmod_name_pizazz = {`n`t`ten = mod.gradientText(mod_name[`"en`"], `"x`"),`n`t`t[`"zh-tw`"] = mod.gradientText(mod_name[`"zh-tw`"], `"x`"),`n`t}," }; Toggle='toggle_pizazz_v2'; Flag=$false}
        @{Name='constant table mutated'; Edit=@{ extra = 'mod_name.en = "X"' }; Toggle='toggle_pizazz_v2'; Flag=$false}
        @{Name='call on another row'; Edit=@{ boring = "`tmod_name_boring = {`n`t`ten = mod.gradientText(mod_name[`"en`"], { 0 }, { 1 }, true),`n`t`t[`"zh-tw`"] = mod.gradientText(mod_name[`"zh-tw`"], { 0 }, { 1 }, true),`n`t}," }; Toggle='toggle_pizazz_v2'; Flag=$true}
    ) {
        $document = Read-Document (New-ModNameSource -Edit $Edit -Toggle $Toggle)
        $pizazz = @($document.units | Where-Object key -CEQ 'mod_name_pizazz')[0]
        [bool]($pizazz.Contains('settingDerivedCall') -and $pizazz.settingDerivedCall) | Should -Be $Flag
        foreach ($other in @($document.units | Where-Object key -CNE 'mod_name_pizazz')) { $other.Contains('settingDerivedCall') | Should -BeFalse }
    }

    # Scenario: Given game-source execution rows for the Markers mod_name rows, When matched to static units, Then constant members and the pizazz call are proven.
    # Purpose: mod_name and mod_name_boring are cross-checked against the static constant; pizazz uses its observed construction value only under rule (c).
    It 'UnitT7479_execution rows <Name>' -ForEach @(
        @{Name='proven'; Edit=@{}; NameRow='{"en":"Markers","zh-tw":"標記"}'; Pizazz='{"en":"Markers~","zh-tw":"標記~"}'; Drop=$null; Failure=$null}
        @{Name='observed name differs from the constant'; Edit=@{}; NameRow='{"en":"Other","zh-tw":"標記"}'; Pizazz='{"en":"Markers~","zh-tw":"標記~"}'; Drop=$null; Failure='execution_static_mismatch:return/mod_name'}
        @{Name='constant table not proven'; Edit=@{ extra = 'mod_name.en = "Markers"' }; NameRow='{"en":"Markers","zh-tw":"標記"}'; Pizazz='{"en":"Markers~","zh-tw":"標記~"}'; Drop=$null; Failure='execution_static_mismatch:return/mod_name'}
        @{Name='pizazz without rule (c)'; Edit=@{}; NameRow='{"en":"Markers","zh-tw":"標記"}'; Pizazz='{"en":"Markers~","zh-tw":"標記~"}'; Drop='settingDerivedCall'; Failure='execution_static_mismatch:return/mod_name_pizazz'}
        @{Name='toggle no longer proven'; Edit=@{}; NameRow='{"en":"Markers","zh-tw":"標記"}'; Pizazz='{"en":"Markers~","zh-tw":"標記~"}'; Drop='settingTemplates'; Failure='execution_static_mismatch:return/mod_name_pizazz'}
        @{Name='pizazz observed value is not text'; Edit=@{}; NameRow='{"en":"Markers","zh-tw":"標記"}'; Pizazz='{"en":"Markers~","zh-tw":{"$sym":"{}"}}'; Drop=$null; Failure='execution_static_mismatch:return/mod_name_pizazz'}
    ) {
        $document = Read-Document (New-ModNameSource -Edit $Edit)
        $document.units = @($document.units | Where-Object { -not $_.blockedReason })
        if ($Drop -ceq 'settingTemplates') { $document.Remove('settingTemplates') }
        elseif ($Drop) { foreach ($unit in $document.units) { if ($unit.Contains($Drop)) { $unit.Remove($Drop) } } }
        $construction = @{
            'return/mod_name' = ConvertFrom-Json -AsHashtable $NameRow
            'return/mod_name_pizazz' = ConvertFrom-Json -AsHashtable $Pizazz
            'return/mod_name_boring' = @{ en = 'Markers'; 'zh-tw' = '標記' }
            'return/marker_colour' = @{ en = 'Colour'; 'zh-tw' = '顏色' }
        }
        $final = @{}
        foreach ($key in $construction.Keys) { $final[$key] = $construction[$key] }
        $final['return/mod_name'] = $construction['return/mod_name_pizazz']
        $run = @{ output = [ordered]@{ units = $final; globalStrings = @{}; constructionUnits = $construction; constructionGlobalStrings = @{}
            generatedKeyWrites = @(); gameSource = @{ files = @(@{ path = 'scripts/x.lua' }) }; constructorDuplicates = @() } }
        $call = { & (Get-Module LocalizationCoverage) { param($d, $r) Get-ExecutionRows $d $r 'zh-tw' } $document $run }
        if ($Failure) { $call | Should -Throw $Failure; return }
        $rows = & $call
        $pizazzUnit = @($document.units | Where-Object key -CEQ 'mod_name_pizazz')[0]
        ($rows.byId[$pizazzUnit.unitId] | ConvertTo-Json -Compress) | Should -BeExactly $Pizazz
    }

    # Scenario: Given a setting-derived call unit, When a workset action would write its zh-tw, Then the apply plan rejects it.
    # Purpose: write-back never edits the call expression of a setting/function-derived row.
    It 'UnitT7480_apply plan rejects editing a setting-derived call' {
        $source = New-ModNameSource
        $document = Read-Document $source
        $document.units = @($document.units | Where-Object { -not $_.blockedReason })
        $unit = @($document.units | Where-Object key -CEQ 'mod_name_pizazz')[0]
        $unit.settingDerivedCall | Should -BeTrue
        $old = [ordered]@{}; foreach ($field in $unit.Keys) { $old[$field] = $unit[$field] }
        $old.zhTwExpression = [ordered]@{ raw = '"舊"'; canonical = '"舊"' }
        $workset = [ordered]@{ new = [ordered]@{ newline = 'lf' }; units = @([ordered]@{
            unitId = $unit.unitId; key = 'mod_name_pizazz'; action = 'RESTORE_OLD_ZH_TW'; reviewStatus = 'not-required'; suggestedZhTwExpression = $null
            old = $old; new = $unit }) }
        { Get-LocalizationWorksetApplyPlan -Workset $workset -Before $document -OriginalBytes ([Text.Encoding]::UTF8.GetBytes($source)) } |
            Should -Throw '*setting-derived call cannot be edited*'
    }
}
