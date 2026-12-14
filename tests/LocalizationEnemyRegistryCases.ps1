# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0

# Modeled on Another Scoreboard (Nexus 1203): the localization file sideloads
# its enemy registry and copies each specials/elites name table into a row.
function Get-LocalizationEnemyRegistryMainSource {
    @"
local mod = get_mod("AnotherScoreboard")
local enemies = mod:io_dofile("AnotherScoreboard/scripts/mods/AnotherScoreboard/AnotherScoreboard_enemies")

local localization = {
	player_bot = {
		en = "Bot",
		["zh-cn"] = "机器人",
		["zh-tw"] = "電腦隊友",
	},
}

for _, category in ipairs({ "specials", "elites" }) do
	for _, enemy in ipairs(enemies[category]) do
		localization[enemy.label] = {
			en = enemy.name.en,
			["zh-cn"] = enemy.name["zh-cn"],
			["zh-tw"] = enemy.name["zh-tw"],
		}
	end
end

return localization
"@.Replace("`r`n", "`n")
}

function Get-LocalizationEnemyRegistrySource {
    param([switch] $WithoutSpewerZhTw)
    $spewerZhTw = if ($WithoutSpewerZhTw) { '' } else { "`n" + '				["zh-tw"] = "瘟疫行屍噴吐者",' }
    @"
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
				en = "Poxwalker Spewers",$spewerZhTw
			},
			breeds = { "chaos_poxwalker_spewer" },
		},
	},
	elites = {
		{
			stat_id = "elite_rager_killed",
			label = "row_elite_rager",
			name = {
				en = "Ragers",
				["zh-cn"] = "狂暴者",
				["zh-tw"] = "狂暴者",
			},
			breeds = { "cultist_berzerker", "renegade_berzerker" },
			threat = 2,
			armored = false,
		},
	},
}
"@.Replace("`r`n", "`n")
}

# Each mutation breaks one rule of the allowlisted shape, in the localization
# file (main) or the enemy registry (registry). Guard names the check that is
# expected to reject it; several mutations are also rejected by a second check.
function Get-LocalizationEnemyRegistryMutations {
    $categories = '{ "specials", "elites" }'
    $sideload = 'mod:io_dofile("AnotherScoreboard/scripts/mods/AnotherScoreboard/AnotherScoreboard_enemies")'
    $body = '			["zh-tw"] = enemy.name["zh-tw"],'
    @(
        @{ name = 'third category'; file = 'main'; guard = 'exact loop tokens'
            from = $categories; to = '{ "specials", "elites", "bosses" }' }
        @{ name = 'lesser added to the category list'; file = 'main'; guard = 'exact loop tokens'
            from = $categories; to = '{ "lesser", "specials", "elites" }' }
        @{ name = 'categories in another order'; file = 'main'; guard = 'exact loop tokens'
            from = $categories; to = '{ "elites", "specials" }' }
        @{ name = 'different sideload path'; file = 'main'; guard = 'exact prelude tokens'
            from = $sideload; to = 'mod:io_dofile("AnotherScoreboard/scripts/mods/AnotherScoreboard/AnotherScoreboard_bosses")' }
        @{ name = 'sideload from another mod'; file = 'main'; guard = 'exact prelude tokens'
            from = $sideload; to = 'mod:io_dofile("OtherScoreboard/scripts/mods/OtherScoreboard/AnotherScoreboard_enemies")' }
        @{ name = 'different get_mod target'; file = 'main'; guard = 'exact prelude tokens'
            from = 'get_mod("AnotherScoreboard")'; to = 'get_mod("OtherScoreboard")' }
        @{ name = 'same shape for a mod not on the allowlist'; file = 'main'; guard = 'exact prelude tokens'
            from = 'AnotherScoreboard'; to = 'OtherScoreboard'; all = $true }
        @{ name = 'sideload through require'; file = 'main'; guard = 'exact prelude tokens'
            from = $sideload; to = 'require("AnotherScoreboard/scripts/mods/AnotherScoreboard/AnotherScoreboard_enemies")' }
        @{ name = 'renamed accumulator'; file = 'main'; guard = 'accumulator name'
            from = 'localization'; to = 'loc'; all = $true }
        @{ name = 'renamed registry local'; file = 'main'; guard = 'exact prelude tokens'
            from = 'enemies'; to = 'registry'; all = $true }
        @{ name = 'loop body reads another field'; file = 'main'; guard = 'exact loop tokens'
            from = 'en = enemy.name.en'; to = 'en = enemy.stat_id' }
        @{ name = 'loop body swaps languages'; file = 'main'; guard = 'exact loop tokens'
            from = $body; to = '			["zh-tw"] = enemy.name["zh-cn"],' }
        @{ name = 'loop body drops zh-tw'; file = 'main'; guard = 'exact loop tokens'
            from = "`n$body"; to = '' }
        @{ name = 'loop body adds a language'; file = 'main'; guard = 'exact loop tokens'
            from = $body; to = "$body`n			ru = enemy.name.ru," }
        @{ name = 'computed key in the loop'; file = 'main'; guard = 'exact loop tokens'
            from = 'localization[enemy.label]'; to = 'localization["row_" .. enemy.label]' }
        @{ name = 'extra statement in the loop'; file = 'main'; guard = 'exact loop tokens'
            from = '		localization[enemy.label] = {'; to = "		enemy.seen = true`n		localization[enemy.label] = {" }
        @{ name = 'statement between the table and the loop'; file = 'main'; guard = 'exact loop tokens'
            from = "}`n`nfor _, category"; to = "}`n`nlocal unused = 1`n`nfor _, category" }
        @{ name = 'statement between the prelude and the table'; file = 'main'; guard = 'prelude adjacency'
            from = "`n`nlocal localization = {"; to = "`nlocal unused = 1`n`nlocal localization = {" }
        @{ name = 'enemies referenced elsewhere'; file = 'main'; guard = 'binding counts'
            from = '		["zh-tw"] = "電腦隊友",'; to = "		[`"zh-tw`"] = `"電腦隊友`",`n		note = enemies," }
        @{ name = 'enemies mutated after load'; file = 'main'; guard = 'prelude adjacency'
            from = "`n`nlocal localization = {"; to = "`nenemies.specials = enemies.elites`n`nlocal localization = {" }
        @{ name = 'shadowed ipairs'; file = 'main'; guard = 'unshadowed ipairs'
            from = 'local mod = get_mod'; to = "local ipairs = pairs`nlocal mod = get_mod" }
        @{ name = 'ipairs replaced through _G'; file = 'main'; guard = 'unshadowed ipairs'
            from = '		["zh-tw"] = "電腦隊友",'; to = "		[`"zh-tw`"] = `"電腦隊友`",`n		probe = _G," }
        @{ name = 'computed label'; file = 'registry'; guard = 'literal registry'
            from = 'label = "row_special_spewer"'; to = 'label = "row_special_" .. "spewer"' }
        @{ name = 'numeric label'; file = 'registry'; guard = 'identifier label'
            from = 'label = "row_special_spewer"'; to = 'label = 42' }
        @{ name = 'label that is not an identifier'; file = 'registry'; guard = 'identifier label'
            from = 'label = "row_special_spewer"'; to = 'label = "row special spewer"' }
        @{ name = 'duplicate label'; file = 'registry'; guard = 'unique label'
            from = 'label = "row_elite_rager"'; to = 'label = "row_special_pox_hound"' }
        @{ name = 'label colliding with an existing key'; file = 'registry'; guard = 'fresh label'
            from = 'label = "row_elite_rager"'; to = 'label = "player_bot"' }
        @{ name = 'non-literal name value'; file = 'registry'; guard = 'literal registry'
            from = 'en = "Ragers"'; to = 'en = "Rag" .. "ers"' }
        @{ name = 'name value from a variable'; file = 'registry'; guard = 'return shape'
            from = 'return {'; to = "local ragers = `"Ragers`"`nreturn {"; also = @{ from = 'en = "Ragers"'; to = 'en = ragers' } }
        @{ name = 'missing en'; file = 'registry'; guard = 'name languages'
            from = "				en = `"Ragers`",`n"; to = '' }
        @{ name = 'other language in a name table'; file = 'registry'; guard = 'name languages'
            from = 'en = "Ragers",'; to = "en = `"Ragers`",`n				ru = `"Берсерки`"," }
        @{ name = 'missing name table'; file = 'registry'; guard = 'name table'
            from = "			name = {`n				en = `"Ragers`",`n				[`"zh-cn`"] = `"狂暴者`",`n				[`"zh-tw`"] = `"狂暴者`",`n			},`n"; to = '' }
        @{ name = 'duplicate field in an entry'; file = 'registry'; guard = 'unique keys'
            from = 'label = "row_elite_rager",'; to = "label = `"row_elite_rager`",`n			label = `"row_elite_mauler`"," }
        @{ name = 'missing elites category'; file = 'registry'; guard = 'category tables'
            from = "	elites = {"; to = "	champions = {" }
        @{ name = 'keyed entry in a category'; file = 'registry'; guard = 'positional entries'
            from = "	elites = {`n		{"; to = "	elites = {`n		rager = {" }
        @{ name = 'registry computed at runtime'; file = 'registry'; guard = 'return shape'
            from = 'return {'; to = "local registry = {"; also = @{ from = "`n}"; to = "`n}`nreturn registry"; last = $true } }
        @{ name = 'global read in the registry'; file = 'registry'; guard = 'literal registry'
            from = 'threat = 2'; to = 'threat = THREAT_LEVEL' }
        @{ name = 'nil in the registry'; file = 'registry'; guard = 'literal registry'
            from = 'armored = false'; to = 'armored = nil' }
        @{ name = 'second return value'; file = 'registry'; guard = 'return shape'
            from = "`n}"; to = "`n}, 1"; last = $true }
        @{ name = 'bracketed category key'; file = 'registry'; guard = 'category keys'
            from = "	lesser = {"; to = "	[`"lesser`"] = {" }
        @{ name = 'mixed newlines in the registry'; file = 'registry'; guard = 'uniform newlines'
            from = "return {`n"; to = "return {`r`n" }
        @{ name = 'accumulator referenced in its table'; file = 'main'; guard = 'accumulator references'
            from = '		["zh-tw"] = "電腦隊友",'; to = "		[`"zh-tw`"] = `"電腦隊友`",`n		note = localization," }
        @{ name = 'call in the registry'; file = 'registry'; guard = 'literal registry'
            from = 'breeds = { "chaos_poxwalker_spewer" },'; to = 'breeds = table.pack("chaos_poxwalker_spewer"),' }
    )
}

function Set-LocalizationEnemyRegistryText([string] $Source, [string] $From, [string] $To, [switch] $All, [switch] $Last, [string] $Name) {
    if (-not $Source.Contains($From)) { throw "Mutation anchor missing: $Name" }
    if ($All) { return $Source.Replace($From, $To) }
    $index = if ($Last) { $Source.LastIndexOf($From, [StringComparison]::Ordinal) } else { $Source.IndexOf($From, [StringComparison]::Ordinal) }
    $Source.Substring(0, $index) + $To + $Source.Substring($index + $From.Length)
}

function Get-LocalizationEnemyRegistryMutation($Mutation) {
    $main = Get-LocalizationEnemyRegistryMainSource
    $registry = Get-LocalizationEnemyRegistrySource
    $edits = @(@{ from = $Mutation.from; to = $Mutation.to; all = [bool]$Mutation['all']; last = [bool]$Mutation['last'] })
    if ($Mutation['also']) { $edits += @{ from = $Mutation.also.from; to = $Mutation.also.to; last = [bool]$Mutation.also['last'] } }
    foreach ($edit in $edits) {
        if ($Mutation.file -ceq 'main') {
            $main = Set-LocalizationEnemyRegistryText $main $edit.from $edit.to -All:$edit['all'] -Last:$edit['last'] -Name $Mutation.name
        }
        else {
            $registry = Set-LocalizationEnemyRegistryText $registry $edit.from $edit.to -All:$edit['all'] -Last:$edit['last'] -Name $Mutation.name
        }
    }
    @{ main = $main; registry = $registry }
}
