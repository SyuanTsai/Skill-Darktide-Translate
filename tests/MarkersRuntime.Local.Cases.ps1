# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
param([string] $LuaJitPath, [string] $LuaJitReceiptPath)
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
            ($run.output.units['return/proximity_common_key'] | ConvertTo-Json -Depth 10 -Compress) | Should -BeExactly '{"en":{"type":"string","value":"Key"}}'
        } else {
            $run.succeeded | Should -BeFalse
            Get-RunFailure $run | Should -BeLike $Failure
        }
    }
}
