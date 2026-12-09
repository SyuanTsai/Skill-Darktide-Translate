# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
Describe 'Markers game-pickup passthrough (static rules)' {
    BeforeAll {
        # Consumer gate has no LuaJIT: explicitly inject a successful compiler double.
        $PSDefaultParameterValues = @{ "*:SyntaxCompilerForTest" = { { "valid" } } }
        $scripts = Join-Path $PSScriptRoot '../skills/auto-update-darktide-mod/scripts'
        Import-Module (Join-Path $scripts 'LuaLocalizationScanner.psm1') -Force
        Import-Module (Join-Path $scripts 'LocalizationCoverage.psm1') -Force
        Import-Module (Join-Path $scripts 'LocalizationWorksetContract.psm1') -Force

        $script:helper = @'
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
        $script:names = @'
local subtype_names = {
	small_clip = { en = "Small Ammo Clip" },
	large_clip = { en = "Large Ammo Clip", ["zh-tw"] = "大彈匣" },
	common_key = { en = "Common Key" },
}
'@
        $script:map = @'
local subtype_keys = {
	small_clip = "loc_pickup_consumable_small_clip_01",
	large_clip = "loc_pickup_consumable_large_clip_01",
}
'@
        $script:loop = @'
for key, value in pairs(subtype_names) do
	local game_name = game_pickup_name(subtype_keys[key])

	loc["proximity_" .. key] = game_name and { en = game_name } or value
end
'@
        function New-GamePickupSource([hashtable] $Replace = @{}, [string] $Before = '', [string] $After = '') {
            $parts = [ordered]@{ helper = $script:helper; names = $script:names; map = $script:map; loop = $script:loop }
            foreach ($k in $Replace.Keys) { $parts[$k] = $Replace[$k] }
            "local mod = get_mod(`"markers_aio`")`nlocal loc = {`n`ttitle = { en = `"Title`" },`n}`n$Before`n" +
                $parts.names + "`n" + $parts.map + "`n" + $parts.helper + "`n" + $parts.loop + "`n$After`nreturn loc`n"
        }
        function Read-GamePickup([string] $Source) {
            Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($Source)) -SourceId 'markers-test'
        }
        function Get-Passthrough($Document) {
            $map = $Document['gamePickupPassthrough']
            if ($null -eq $map) { return '' }
            (@($map.Keys | ForEach-Object { "$_=$($map[$_])" }) -join ',')
        }
    }

    # Scenario: Given the exact Markers helper, ID map, name table and loop, When the scanner reads it, Then mapped keys become passthrough and unmapped keys stay translation units.
    # Purpose: game-owned text is never a translation unit; the MOD's own fallback text for unmapped keys is.
    It 'UnitT7444_proven shape' {
        $document = Read-GamePickup (New-GamePickupSource)
        Get-Passthrough $document | Should -BeExactly 'proximity_large_clip=loc_pickup_consumable_large_clip_01,proximity_small_clip=loc_pickup_consumable_small_clip_01'
        $fallback = @($document.units | Where-Object { $_.containerPath -ceq '$' -and $_.key -ceq 'proximity_common_key' })
        $fallback.Count | Should -Be 1
        $fallback[0].blockedReason | Should -BeNullOrEmpty
        $fallback[0].generatedBinding.kind | Should -BeExactly 'game-pickup-fallback'
        @($document.units | Where-Object { ([string]$_.key).StartsWith('proximity_s') -or ([string]$_.key).StartsWith('proximity_l') }).Count | Should -Be 0
        @($document.sourceInventory.languageFieldsOutsideUnits).Count | Should -Be 0
        @($document.documentBlockedReasons | Where-Object { $_ -notlike 'syntax_*' }) | Should -BeNullOrEmpty
    }

    # Scenario: Given exactly one deviation from the proven shape, When the scanner reads it, Then no passthrough is recorded.
    # Purpose: anything outside the documented conditions stays fail-closed.
    It 'UnitT7445_single-condition negative <Name>' -ForEach @(
        @{Name='helper drops the ID check'; Replace=@{ helper = $null }; HelperEdit=@('name == key or ', '')}
        @{Name='helper first-char check changed'; Replace=@{ helper = $null }; HelperEdit=@('string.sub(name, 1, 1) == "<" then
		name', 'string.sub(name, 1, 2) == "<" then
		name')}
        @{Name='helper called twice'; Replace=@{}; After='local again = game_pickup_name("loc_x")'}
        @{Name='map value not a game ID'; Replace=@{ map = "local subtype_keys = {`n`tsmall_clip = `"small clip`",`n}" }}
        @{Name='map duplicate key'; Replace=@{ map = "local subtype_keys = {`n`tsmall_clip = `"loc_a`",`n`tsmall_clip = `"loc_b`",`n}" }}
        @{Name='map used elsewhere'; Replace=@{}; After='subtype_keys.extra = "loc_c"'}
        @{Name='mapped key missing from names'; Replace=@{ map = "local subtype_keys = {`n`tunknown = `"loc_a`",`n}" }}
        @{Name='Managers shadowed'; Replace=@{}; Before='local Managers = {}'}
        @{Name='Localize assigned'; Replace=@{}; Before='Localize = function(x) return x end'}
        @{Name='string shadowed'; Replace=@{}; Before='local string = {}'}
        @{Name='environment access'; Replace=@{}; Before='local g = _G'}
        @{Name='loop adds a zh-tw field'; Replace=@{ loop = $null }; LoopEdit=@('{ en = game_name }', '{ en = game_name, ["zh-tw"] = game_name }')}
        @{Name='loop prefix not an identifier'; Replace=@{ loop = $null }; LoopEdit=@('"proximity_"', '"proximity."')}
        @{Name='name table value not a language table'; Replace=@{ names = "local subtype_names = {`n`tsmall_clip = `"Small`",`n}" }}
        @{Name='helper declared after the loop'; Replace=@{ helper = '' }; After=$null}
    ) {
        $edits = @{}
        foreach ($k in $Replace.Keys) { $edits[$k] = $Replace[$k] }
        if ($edits.ContainsKey('helper') -and $null -eq $edits['helper']) { $edits['helper'] = $script:helper.Replace($HelperEdit[0], $HelperEdit[1]) }
        if ($edits.ContainsKey('loop') -and $null -eq $edits['loop']) { $edits['loop'] = $script:loop.Replace($LoopEdit[0], $LoopEdit[1]) }
        $after = if ($Name -ceq 'helper declared after the loop') { $script:helper } else { [string]$After }
        $source = New-GamePickupSource -Replace $edits -Before ([string]$Before) -After $after
        if ($edits.ContainsKey('helper') -and $edits['helper'] -cne '' ) { $source | Should -Not -BeExactly (New-GamePickupSource) }
        Get-Passthrough (Read-GamePickup $source) | Should -BeExactly ''
    }

    # Scenario: Given a static unit at a passthrough key, When the scanner reads it, Then the key is blocked instead of passed through.
    # Purpose: a known translation must never be replaced by game text silently.
    It 'UnitT7446_collision with a static unit <Name>' -ForEach @(
        @{Name='exact key'; After='loc.proximity_small_clip = { en = "S", ["zh-tw"] = "小" }'}
        @{Name='unit nested under the key'; After='loc.proximity_small_clip = { sub = { en = "S", ["zh-tw"] = "小" } }'}
    ) {
        $document = Read-GamePickup (New-GamePickupSource -After $After)
        Get-Passthrough $document | Should -BeExactly 'proximity_large_clip=loc_pickup_consumable_large_clip_01'
        @($document.documentBlockedReasons | Where-Object { $_ -like '*proximity_small_clip*' }).Count | Should -BeGreaterThan 0
    }

    # Scenario: Given documents with and without game-pickup passthrough, When the host environment is built, Then only proven IDs are bound.
    # Purpose: Managers.localization:localize is offered only for IDs the scanner proved.
    It 'UnitT7447_host environment' {
        $document = Read-GamePickup (New-GamePickupSource)
        $environment = Get-LocalizationExecutionHostEnvironment $document $false
        ($environment | ConvertTo-Json -Compress) | Should -BeExactly '{"gameTextIds":["loc_pickup_consumable_large_clip_01","loc_pickup_consumable_small_clip_01"]}'
        Get-LocalizationExecutionHostEnvironment (Read-GamePickup (New-GamePickupSource -Before 'local Managers = {}')) $false | Should -BeNullOrEmpty
    }

    # Scenario: Given emitted rows, When the passthrough row rule runs, Then only the exact game-text row for its own ID passes.
    # Purpose: the row must carry nothing but the game's text for the proven ID.
    It 'UnitT7448_row rule <Name>' -ForEach @(
        @{Name='positive'; Key='return/proximity_small_clip'; Row='{"en":{"$sym":"{\"kind\":\"call\",\"name\":\"Managers.localization:localize\",\"args\":[\"loc_pickup_consumable_small_clip_01\"]}"}}'; Construction=$null; Generated=$true; Expected=$true}
        @{Name='same construction'; Key='return/proximity_small_clip'; Row='{"en":{"$sym":"{\"kind\":\"call\",\"name\":\"Managers.localization:localize\",\"args\":[\"loc_pickup_consumable_small_clip_01\"]}"}}'; Construction='same'; Generated=$true; Expected=$true}
        @{Name='other ID'; Key='return/proximity_small_clip'; Row='{"en":{"$sym":"{\"kind\":\"call\",\"name\":\"Managers.localization:localize\",\"args\":[\"loc_pickup_consumable_large_clip_01\"]}"}}'; Construction=$null; Generated=$true; Expected=$false}
        @{Name='Localize call'; Key='return/proximity_small_clip'; Row='{"en":{"$sym":"{\"kind\":\"call\",\"name\":\"Localize\",\"args\":[\"loc_pickup_consumable_small_clip_01\"]}"}}'; Construction=$null; Generated=$true; Expected=$false}
        @{Name='extra zh-tw field'; Key='return/proximity_small_clip'; Row='{"en":{"$sym":"{\"kind\":\"call\",\"name\":\"Managers.localization:localize\",\"args\":[\"loc_pickup_consumable_small_clip_01\"]}"},"zh-tw":{"type":"string","value":"x"}}'; Construction=$null; Generated=$true; Expected=$false}
        @{Name='literal en'; Key='return/proximity_small_clip'; Row='{"en":{"type":"string","value":"Small"}}'; Construction=$null; Generated=$true; Expected=$false}
        @{Name='not a generated write'; Key='return/proximity_small_clip'; Row='{"en":{"$sym":"{\"kind\":\"call\",\"name\":\"Managers.localization:localize\",\"args\":[\"loc_pickup_consumable_small_clip_01\"]}"}}'; Construction=$null; Generated=$false; Expected=$false}
        @{Name='nested key'; Key='return/a.proximity_small_clip'; Row='{"en":{"$sym":"{\"kind\":\"call\",\"name\":\"Managers.localization:localize\",\"args\":[\"loc_pickup_consumable_small_clip_01\"]}"}}'; Construction=$null; Generated=$true; Expected=$false}
        @{Name='unproven key'; Key='return/proximity_common_key'; Row='{"en":{"$sym":"{\"kind\":\"call\",\"name\":\"Managers.localization:localize\",\"args\":[\"loc_pickup_consumable_small_clip_01\"]}"}}'; Construction=$null; Generated=$true; Expected=$false}
        @{Name='different construction'; Key='return/proximity_small_clip'; Row='{"en":{"$sym":"{\"kind\":\"call\",\"name\":\"Managers.localization:localize\",\"args\":[\"loc_pickup_consumable_small_clip_01\"]}"}}'; Construction='{"en":{"type":"string","value":"x"}}'; Generated=$true; Expected=$false}
    ) {
        $document = Read-GamePickup (New-GamePickupSource)
        $rowValue = ConvertFrom-Json -AsHashtable -InputObject $Row
        $constructionRow = if ($Construction -ceq 'same') { ConvertFrom-Json -AsHashtable -InputObject $Row } elseif ($Construction) { ConvertFrom-Json -AsHashtable -InputObject $Construction } else { $null }
        $writes = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        if ($Generated) { $null = $writes.Add($Key) }
        $module = Get-Module LocalizationCoverage
        & $module { param($k, $r, $c, $w, $d) Test-ExecutionGamePickupPassthroughRow $k $r $c $w $d } $Key $rowValue $constructionRow $writes $document | Should -Be $Expected
    }

    # Scenario: Given OLD or NEW units at or under a passthrough key, When workset passthrough coverage runs, Then it throws.
    # Purpose: OLD zh-tw survival — a known translation cannot be replaced by game text.
    It 'UnitT7449_passthrough coverage <Name>' -ForEach @(
        @{Name='exact key'; Container='$'; Key='proximity_small_clip'; Throws=$true}
        @{Name='nested under key'; Container='$.proximity_small_clip'; Key='en'; Throws=$true}
        @{Name='computed root key'; Container='$'; Key='[x]'; Throws=$true}
        @{Name='unrelated key'; Container='$'; Key='proximity_common_key'; Throws=$false}
        @{Name='prefix only'; Container='$'; Key='proximity_small'; Throws=$false}
    ) {
        $unit = [ordered]@{ containerPath = $Container; key = $Key }
        $call = { Assert-LocalizationWorksetPassthroughCoverage -Prefixes @() -Units @($unit) -Keys @('proximity_small_clip') }
        if ($Throws) { $call | Should -Throw 'A game-pickup passthrough output*' } else { $call | Should -Not -Throw }
    }

    # Scenario: Given game-text IDs, When the execution packet is built, Then only valid unique IDs are written as the final list.
    # Purpose: the driver may resolve only IDs the host validated.
    It 'UnitT7451_packet game-text IDs <Name>' -ForEach @(
        @{Name='valid'; Ids=@('loc_a', 'loc_b_1'); Failure=$null}
        @{Name='not a loc ID'; Ids=@('pickup_a'); Failure='execution_invalid_binding'}
        @{Name='upper case'; Ids=@('loc_A'); Failure='execution_invalid_binding'}
        @{Name='duplicate'; Ids=@('loc_a', 'loc_a'); Failure='execution_invalid_binding'}
        @{Name='too many'; Ids=@(1..257 | ForEach-Object { "loc_$_" }); Failure='execution_invalid_binding'}
    ) {
        Import-Module (Join-Path $scripts 'LuaLocalizationExecution.psm1') -Force
        . (Join-Path $PSScriptRoot 'LocalizationExecutionFixtureSupport.ps1')
        $captured = [Collections.Generic.List[object]]::new()
        $engine = { param($Driver, $InputSha256, [byte[]] $Packet, $RunProcess) $captured.Add($Packet); @{ failure = 'execution_test_stop' } }.GetNewClosure()
        Set-LocalizationExecutionTestContext -Engine $engine
        try {
            $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes("local mod = get_mod(`"A`")`nreturn {}")) -GameTextIds $Ids
        } finally { Set-LocalizationExecutionTestContext -Engine $null }
        $codes = @($run.blockers | ForEach-Object { $_.code })
        if ($null -eq $Failure) {
            $codes | Should -Be @('execution_test_stop')
            $lines = [Text.Encoding]::ASCII.GetString($captured[0]).TrimEnd("`n").Split("`n")
            $hex = { param($v) [Convert]::ToHexString([Text.Encoding]::UTF8.GetBytes($v)) }
            # The final 0 is the empty font-definition list.
            ($lines[-4..-1] -join '|') | Should -BeExactly ('2|' + (& $hex 'loc_a') + '|' + (& $hex 'loc_b_1') + '|0')
        } else {
            $captured.Count | Should -Be 0
            $codes | Should -Be @($Failure)
        }
    }
}
