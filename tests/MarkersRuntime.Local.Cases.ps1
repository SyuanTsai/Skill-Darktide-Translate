# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
param([string] $LuaJitPath, [string] $LuaJitReceiptPath, [string] $GameSourceRoot)
# Runner-only entry (tests/Invoke-MarkersRuntime.ps1). Not *.Tests.ps1: it needs the receipt-bound LuaJIT.
BeforeAll {
    $scripts = Join-Path $PSScriptRoot '../skills/auto-update-darktide-mod/scripts'
    Import-Module (Join-Path $scripts 'LuaLocalizationScanner.psm1') -Force
    Import-Module (Join-Path $scripts 'LuaLocalizationExecution.psm1') -Force
    if (-not $LuaJitPath -or -not $LuaJitReceiptPath) { throw 'MarkersRuntime needs an existing receipt-bound LuaJIT; no fake runtime or skip.' }
    function Invoke-MarkersRun([string] $Body) {
        $source = "local mod = get_mod(`"markers_aio`")`n$Body`nreturn {`n`ttitle = {`n`t`ten = `"Title`",`n`t},`n}`n"
        Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
    }
    if (-not $GameSourceRoot) { throw 'MarkersRuntime needs the pinned game-source checkout; no skip.' }
    $script:fontCode = @'
mod._get_font_options = function()
	local FontDefinitions = require("scripts/managers/ui/ui_fonts_definitions")
	local fonts = FontDefinitions.fonts or {}
	local options = {}
	local i = 1

	for font_name, _ in pairs(fonts) do
		options[i] = { text = font_name, value = font_name }
		i = i + 1
	end

	table.sort(options, function(a, b)
		return a.value < b.value
	end)

	return options
end

local apply_font_to_text = function(text, font_name)
	return string.format("{#font(%s)}%s{#reset()}", font_name, text)
end

local insert_fonts = function(localisation_table)
	local fonts_data = mod._get_font_options()

	for _, data in pairs(fonts_data) do
		local readable = data.text:gsub("_", " "):gsub("(%a)([%w]*)", function(first, rest)
			return first:upper() .. rest
		end)

		local text = string.format("%s", readable)

		local new_localised_readable_text = {
			en = apply_font_to_text(text, data.value),
		}
		localisation_table[data.value] = new_localised_readable_text
	end
end
'@
    function Invoke-FontRun([string] $Extra, [string] $Root) {
        $source = "local mod = get_mod(`"markers_aio`")`nlocal loc = {`n`ttitle = { en = `"Title`" },`n}`n$($script:fontCode)`n$Extra`nreturn loc`n"
        $arguments = @{ Bytes = [Text.Encoding]::UTF8.GetBytes($source); LuaJitPath = $LuaJitPath; LuaJitReceiptPath = $LuaJitReceiptPath }
        if ($Root) { $arguments.GameSourceRoot = $Root }
        Invoke-LuaLocalizationExecution @arguments
    }
    function Get-RunFailure($Run) { @($Run.blockers | ForEach-Object { "$($_.code):$($_.key)" }) -join "`n" }
    $script:gamePickupHelper = @'
local function game_pickup_name(key)
	if not key then
		return nil
	end

	local localization_manager = Managers and Managers.localization
	local name = localization_manager and localization_manager.localize and localization_manager:localize(key)

	if not name or name == "" or name == key or string.sub(name, 1, 1) == "<" then
		name = Localize and Localize(key)
	end

	if not name or name == "" or name == key or string.sub(name, 1, 1) == "<" then
		return nil
	end

	return name
end
'@
    function Invoke-GamePickupRun([string] $Helper, [string] $Extra, [string[]] $Ids) {
        $source = "local mod = get_mod(`"markers_aio`")`nlocal loc = {`n`ttitle = { en = `"Title`" },`n}`n$Helper`n" +
            "local names = {`n`tsmall_clip = { en = `"Small`" },`n`tcommon_key = { en = `"Key`" },`n}`n" +
            "local keys = {`n`tsmall_clip = `"loc_pickup_small`",`n}`n" +
            "for key, value in pairs(names) do`n`tlocal game_name = game_pickup_name(keys[key])`n`tloc[`"proximity_`" .. key] = game_name and { en = game_name } or value`nend`n$Extra`nreturn loc`n"
        $arguments = @{ Bytes = [Text.Encoding]::UTF8.GetBytes($source); LuaJitPath = $LuaJitPath; LuaJitReceiptPath = $LuaJitReceiptPath }
        if ($Ids) { $arguments.GameTextIds = $Ids }
        Invoke-LuaLocalizationExecution @arguments
    }
}

Describe 'Markers runtime rules' -Tag 'RuntimeWorkset' {
    # Scenario: Given DMF logging calls and reads of MOD fields the localization file never wrote, When the pinned LuaJIT runs it, Then only the documented shapes succeed.
    # Purpose: DMF loads mod_localization before mod_data and mod_script, so unwritten non-DMF fields are nil; logging prints only.
    It 'RuntimeT7440_DMF load order and logging <Name>' -ForEach @(
        @{Name='OLD Markers shape'; Body='mod:info("installed, version: " .. tostring(mod.version))'; Failure=$null}
        @{Name='all logging methods'; Body='mod:echo("a") mod:warning("b %s", 1) mod:error("c") mod:debug("d", true) mod:notify("e", nil)'; Failure=$null}
        @{Name='unwritten field is nil'; Body='if mod.version ~= nil then error("x") end'; Failure=$null}
        @{Name='written field still read back'; Body='mod.version = "2" if mod.version ~= "2" then error("x") end'; Failure=$null}
        @{Name='reserved DMF method read'; Body='local v = mod.get'; Failure='execution_unsupported_call:mod:get'}
        @{Name='reserved class member read'; Body='local v = mod.new'; Failure='execution_unsupported_call:mod:new'}
        @{Name='DMF instance data read'; Body='local v = mod._data'; Failure='execution_unsupported_call:mod:_data'}
        @{Name='non-string key read'; Body='local v = mod[1]'; Failure='execution_unsupported_call:mod:1'}
        @{Name='logging wrong receiver'; Body='mod.info({}, "x")'; Failure='execution_unsupported_call:mod:info'}
        @{Name='logging non-string message'; Body='mod:info(1)'; Failure='execution_unsupported_call:mod:info'}
        @{Name='logging table argument'; Body='mod:info("%s", {})'; Failure='execution_unsupported_call:mod:info'}
        @{Name='logging symbolic message'; Body='mod:info(Localize("loc_x"))'; Failure='execution_unsupported_call:mod:info'}
        @{Name='logging symbolic argument'; Body='mod:echo("%s", Localize("loc_x"))'; Failure='execution_unsupported_call:mod:echo'}
    ) {
        $run = Invoke-MarkersRun $Body
        if ($null -eq $Failure) {
            Get-RunFailure $run | Should -BeExactly ''
            $run.succeeded | Should -BeTrue
        } else {
            $run.succeeded | Should -BeFalse
            Get-RunFailure $run | Should -BeExactly $Failure
        }
    }

    # Scenario: Given the Markers game-pickup helper and bound game IDs, When the pinned LuaJIT runs it, Then the row holds the game-text symbol and only the documented observations pass.
    # Purpose: a game text is assumed non-empty, different from its ID and not starting with "<"; nothing else about it is observable.
    It 'RuntimeT7450_game-pickup game text <Name>' -ForEach @(
        @{Name='bound ID'; Edit=$null; Extra=''; Ids=@('loc_pickup_small'); Failure=$null}
        @{Name='no IDs bound'; Edit=$null; Extra=''; Ids=@(); Failure='execution_unbound_global:Managers'}
        @{Name='ID not bound'; Edit=$null; Extra=''; Ids=@('loc_pickup_other'); Failure='execution_unsupported_call:Managers.localization:localize'}
        @{Name='compare with another literal'; Edit=@('name == ""', 'name == "x"'); Extra=''; Ids=@('loc_pickup_small'); Failure='execution_symbol_observation_unsupported:*'}
        @{Name='first two characters'; Edit=@('string.sub(name, 1, 1) == "<" then
		name', 'string.sub(name, 1, 2) == "<" then
		name'); Extra=''; Ids=@('loc_pickup_small'); Failure='execution_unsupported_value:*'}
        @{Name='first character compared with other text'; Edit=@('string.sub(name, 1, 1) == "<" then
		name', 'string.sub(name, 1, 1) == "a" then
		name'); Extra=''; Ids=@('loc_pickup_small'); Failure='execution_symbol_observation_unsupported:*'}
        @{Name='first character concatenated'; Edit=$null; Extra='local t = string.sub(loc.proximity_small_clip.en, 1, 1) .. "x"'; Ids=@('loc_pickup_small'); Failure='execution_unsupported_value:*'}
        @{Name='first character emitted'; Edit=$null; Extra='loc.first = { en = string.sub(loc.proximity_small_clip.en, 1, 1) }'; Ids=@('loc_pickup_small'); Failure='execution_unsupported_value:*'}
    ) {
        $helper = if ($Edit) { $script:gamePickupHelper.Replace($Edit[0], $Edit[1]) } else { $script:gamePickupHelper }
        if ($Edit) { $helper | Should -Not -BeExactly $script:gamePickupHelper }
        $run = Invoke-GamePickupRun $helper $Extra $Ids
        if ($null -eq $Failure) {
            Get-RunFailure $run | Should -BeExactly ''
            $run.succeeded | Should -BeTrue
            ($run.output.units['return/proximity_small_clip'] | ConvertTo-Json -Depth 10 -Compress) |
                Should -BeExactly '{"en":{"$sym":"{\"kind\":\"call\",\"name\":\"Managers.localization:localize\",\"args\":[\"loc_pickup_small\"]}"}}'
            ($run.output.units['return/proximity_common_key'] | ConvertTo-Json -Depth 10 -Compress) | Should -BeExactly '{"en":"Key"}'
        } else {
            $run.succeeded | Should -BeFalse
            Get-RunFailure $run | Should -BeLike $Failure
        }
    }

    # Scenario: Given the Markers font code and the hash-verified pinned 1.14.0 font module, When the pinned LuaJIT runs it, Then each game font becomes its formatted row.
    # Purpose: font names come only from the pinned `fonts` table; any other use of the module fails closed.
    It 'RuntimeT7456_pinned game fonts <Name>' -ForEach @(
        @{Name='pinned fonts'; Extra='insert_fonts(loc)'; Bound=$true; Failure=$null}
        @{Name='no game source'; Extra='insert_fonts(loc)'; Bound=$false; Failure='execution_game_source_unavailable:*'}
        @{Name='other module member'; Extra='local x = require("scripts/managers/ui/ui_fonts_definitions").locale_specific_fonts'; Bound=$true; Failure='execution_unsupported_call:FontDefinitions.locale_specific_fonts'}
        @{Name='module write'; Extra="local module = require(`"scripts/managers/ui/ui_fonts_definitions`")`nmodule.fonts = {}"; Bound=$true; Failure='execution_global_write:FontDefinitions.fonts'}
    ) {
        $run = Invoke-FontRun $Extra $(if ($Bound) { $GameSourceRoot } else { '' })
        if ($null -eq $Failure) {
            Get-RunFailure $run | Should -BeExactly ''
            $run.succeeded | Should -BeTrue
            $rows = $run.output.units
            $fontKeys = @($rows.Keys | Where-Object { $_ -cne 'return/title' } | Sort-Object -CaseSensitive)
            ($fontKeys -join ',') | Should -BeExactly 'return/arial,return/friz_quadrata,return/itc_novarese_bold,return/itc_novarese_medium,return/machine_medium,return/mono_tide_bold,return/mono_tide_light,return/mono_tide_medium,return/mono_tide_regular,return/proxima_nova_bold,return/proxima_nova_light,return/proxima_nova_medium,return/rexlia'
            ($rows['return/itc_novarese_medium'] | ConvertTo-Json -Compress) | Should -BeExactly '{"en":"{#font(itc_novarese_medium)}Itc Novarese Medium{#reset()}"}'
            ($rows['return/arial'] | ConvertTo-Json -Compress) | Should -BeExactly '{"en":"{#font(arial)}Arial{#reset()}"}'
            # The data module is not executed: only the pinned preload files are loaded.
            @($run.output.gameSource.files | ForEach-Object { $_.path }) | Should -Not -Contain 'scripts/managers/ui/ui_fonts_definitions.lua'
        } else {
            $run.succeeded | Should -BeFalse
            Get-RunFailure $run | Should -BeLike $Failure
        }
    }

    # Scenario: Given the proven Markers settings templates, When the pinned LuaJIT runs the rewritten source, Then the all-unset world executes and setting values reach no row.
    # Purpose: mod:get is reachable only through proven templates; every other mod:get fails closed.
    It 'RuntimeT7463_settings templates <Name>' -ForEach @(
        @{Name='v2 toggle'; Toggle='toggle_pizazz_v2'; Extra=''; Bind=$true; ModName='{"en":"P","zh-tw":"乙"}'; Failure=$null}
        @{Name='v1 toggle'; Toggle='toggle_pizazz_v1'; Extra=''; Bind=$true; ModName='{"en":"M","zh-tw":"甲"}'; Failure=$null}
        @{Name='templates not bound'; Toggle='toggle_pizazz_v2'; Extra=''; Bind=$false; ModName=$null; Failure='execution_unsupported_call:mod:get'}
        @{Name='mod:get outside a template'; Toggle='toggle_pizazz_v2'; Extra='local x = mod:get("mod_name_pizazz_toggle")'; Bind=$true; ModName=$null; Failure='execution_unsupported_call:mod:get'}
    ) {
        $templates = & (Get-Module LuaLocalizationScanner) { $script:LuaSettingTemplates }
        $source = "local mod = get_mod(`"markers_aio`")`nlocal loc = {`n`tmod_name = { en = `"X`", [`"zh-tw`"] = `"丙`" },`n" +
            "`tmod_name_boring = { en = `"M`", [`"zh-tw`"] = `"甲`" },`n`tmod_name_pizazz = { en = `"P`", [`"zh-tw`"] = `"乙`" },`n" +
            "`tmarker_colour = { en = `"Colour`", [`"zh-tw`"] = `"顏色`" },`n}`n" + $templates.apply_color_to_text.text + "`n" +
            $templates.apply_colours.text + "`napply_colours()`n" + $templates[$Toggle].text + "`nmod.toggle_pizazz()`n$Extra`nreturn loc`n"
        $arguments = @{ Bytes = [Text.Encoding]::UTF8.GetBytes($source); LuaJitPath = $LuaJitPath; LuaJitReceiptPath = $LuaJitReceiptPath }
        if ($Bind) { $arguments.SettingTemplates = @('apply_colours', $Toggle) }
        $run = Invoke-LuaLocalizationExecution @arguments
        if ($null -eq $Failure) {
            Get-RunFailure $run | Should -BeExactly ''
            ($run.output.units['return/mod_name'] | ConvertTo-Json -Compress) | Should -BeExactly $ModName
            ($run.output.units['return/marker_colour'] | ConvertTo-Json -Compress) | Should -BeExactly '{"en":"Colour","zh-tw":"顏色"}'
        } else {
            $run.succeeded | Should -BeFalse
            Get-RunFailure $run | Should -BeLike $Failure
        }
    }
    # Scenario: Given constant-key duplicates in one table constructor, When the pinned LuaJIT runs them, Then the later table is the observed row and the audit run reports the duplicate path.
    # Purpose: the effective source of a duplicate constructor key is the value observed under the receipt-verified LuaJIT; any other duplicate write still collides.
    It 'RuntimeT7471_duplicate constructor keys <Name>' -ForEach @(
        @{Name='differing tables'; Body='return { a = { en = "A1", ["zh-tw"] = "甲1" }, b = { en = "B" }, a = { en = "A2", ["zh-tw"] = "甲2" } }'; Row='{"en":"A2","zh-tw":"甲2"}'; Construction='{"en":"A2","zh-tw":"甲2"}'; Duplicates='return/a'; Failure=$null}
        @{Name='later adds a language'; Body='return { a = { en = "A", ["zh-tw"] = "甲" }, a = { en = "A", fr = "F", ["zh-tw"] = "甲" } }'; Row='{"en":"A","fr":"F","zh-tw":"甲"}'; Construction='{"en":"A","zh-tw":"甲"}'; Duplicates='return/a'; Failure=$null}
        @{Name='identical tables'; Body='return { a = { en = "A", ["zh-tw"] = "甲" }, a = { en = "A", ["zh-tw"] = "甲" } }'; Row='{"en":"A","zh-tw":"甲"}'; Construction='{"en":"A","zh-tw":"甲"}'; Duplicates='return/a'; Failure=$null}
        @{Name='nested container'; Body='return { g = { a = { en = "A1" }, a = { en = "A2" } } }'; Row=$null; Construction=$null; Duplicates='return/g.a'; Failure=$null; RowKey='return/g.a'; NestedRow='{"en":"A2"}'}
        @{Name='duplicate language string'; Body='return { a = { en = "A1", en = "A2" } }'; Failure='execution_key_collision:return/a.en'}
        @{Name='table value in a language row'; Body='return { a = { en = "A", t = {}, t = {} } }'; Failure='execution_unsupported_value:return/a.t'}
        @{Name='assignment after the constructor'; Body='local t = { a = { en = "A1" } }; t.a = { en = "A2" }; return t'; Failure='execution_unit_without_static_location:a'}
    ) {
        $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($Body)) -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
        if ($null -eq $Failure) {
            Get-RunFailure $run | Should -BeExactly ''
            (@($run.output.constructorDuplicates) -join ',') | Should -BeExactly $Duplicates
            if ($NestedRow) {
                ($run.output.units[$RowKey] | ConvertTo-Json -Compress) | Should -BeExactly $NestedRow
            } else {
                ($run.output.units['return/a'] | ConvertTo-Json -Compress) | Should -BeExactly $Row
                ($run.output.constructionUnits['return/a'] | ConvertTo-Json -Compress) | Should -BeExactly $Construction
            }
        } else {
            $run.succeeded | Should -BeFalse
            Get-RunFailure $run | Should -BeLike $Failure
        }
    }

    # Scenario: Given apply_colours adding border rows to a full loc table during its traversal, When the pinned LuaJIT runs it in separate processes, Then every run gives the same rows.
    # Purpose: the proven template's outer pairs(loc) runs over a sorted key snapshot, so every tooltip is decorated once and every border row is added.
    It 'RuntimeT7492_apply_colours traversal adds keys' {
        $templates = & (Get-Module LuaLocalizationScanner) { $script:LuaSettingTemplates }
        $rows = (1..60 | ForEach-Object { "`tk{0:d2}_tooltip = {{ en = `"T{0:d2}`", [`"zh-tw`"] = `"提{0:d2}`" }}," -f $_ }) -join "`n"
        $source = "local mod = get_mod(`"markers_aio`")`nmod.lookup_border_color = function(key) return { 255, 10, 20, 30 } end`nlocal loc = {`n$rows`n" +
            "`tGold = { en = `"Gold`" },`n`tSilver = { en = `"Silver`" },`n`tSteel = { en = `"Steel`" },`n`tTarnished = { en = `"Tarnished`" },`n}`n" +
            $templates.apply_color_to_text.text + "`n" + $templates.apply_colours.text + "`napply_colours()`nreturn loc`n"
        $hashes = @()
        foreach ($attempt in 1..4) {
            $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -SettingTemplates @('apply_colours')
            Get-RunFailure $run | Should -BeExactly ''
            $hashes += $run.outputSha256
            foreach ($index in 1..60) {
                $key = 'return/k{0:d2}_tooltip' -f $index
                ($run.output.units[$key] | ConvertTo-Json -Compress) |
                    Should -BeExactly ('{{"en":"{{#color(144,155,136)}}T{0:d2}{{#reset()}}","zh-tw":"{{#color(144,155,136)}}提{0:d2}{{#reset()}}"}}' -f $index)
            }
            foreach ($name in @('Gold', 'Silver', 'Steel', 'Tarnished')) {
                $run.output.units.ContainsKey("return/{#color(10,20,30)}$name{#reset()}") | Should -BeTrue
            }
        }
        @($hashes | Select-Object -Unique).Count | Should -Be 1
    }

    # Scenario: Given apply_colours whose added border rows depend on the visit order, When the pinned LuaJIT runs the ascending and descending snapshots, Then the run blocks.
    # Purpose: the snapshot proves nothing about other traversal orders unless both orders give the same output.
    It 'RuntimeT7494_apply_colours order-dependent traversal blocks' {
        $templates = & (Get-Module LuaLocalizationScanner) { $script:LuaSettingTemplates }
        $source = "local mod = get_mod(`"markers_aio`")`nlocal visits = 0`nmod.lookup_border_color = function(key) visits = visits + 1; return { 255, visits, 0, 0 } end`n" +
            "local loc = {`n`tGold = { en = `"Gold`" },`n`tSilver = { en = `"Silver`" },`n`tSteel = { en = `"Steel`" },`n`tTarnished = { en = `"Tarnished`" },`n}`n" +
            $templates.apply_color_to_text.text + "`n" + $templates.apply_colours.text + "`napply_colours()`nreturn loc`n"
        $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -SettingTemplates @('apply_colours')
        $run.succeeded | Should -BeFalse
        Get-RunFailure $run | Should -BeExactly 'execution_nondeterministic:raw.constructionUnits.return/{#color(1,0,0)}Gold{#reset()}'
    }

    # Scenario: Given calls recorded inside a pairs() loop over many string keys, When the pinned LuaJIT runs it in separate processes, Then the run is deterministic and the calls are a sorted multiset.
    # Purpose: hash-seeded pairs() order changes only the record order (Markers NEW proximity_subtype_names); every call and row must still match.
    It 'RuntimeT7475_call records in pairs order' {
        $ids = (1..40 | ForEach-Object { 'k{0:d2} = true' -f $_ }) -join ', '
        $body = "local mod = get_mod(`"m`")`nlocal ids = { $ids }`nfor k in pairs(ids) do local _ = mod:localize(k) end`nreturn { a = { en = `"A`" } }`n"
        $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($body)) -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
        Get-RunFailure $run | Should -BeExactly ''
        $calls = @($run.output.calls | Where-Object { $_ -clike 'mod:localize(*' })
        $calls.Count | Should -Be 40
        ($calls -join ',') | Should -BeExactly ((1..40 | ForEach-Object { 'mod:localize(k{0:d2})' -f $_ }) -join ',')
    }
}
