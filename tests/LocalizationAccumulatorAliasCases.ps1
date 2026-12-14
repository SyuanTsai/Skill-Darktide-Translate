# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0

# Modeled on the Quick Look Card localization file: a literal accumulator
# table, one alias of an existing entry, and the outer return.
function Get-LocalizationAccumulatorAliasSource {
    param([switch] $WithoutPowerZhTw)
    $powerZhTw = if ($WithoutPowerZhTw) { '' } else { "`n" + '		["zh-tw"] = "威力",' }
    @"
local loc = {
	stat_power_output = {
		en = "PWR",
		["zh-cn"] = "威力",
		ru = "СИЛ",$powerZhTw
	},
	stat_stamina = {
		en = "STA",
		["zh-tw"] = "體力",
	},
}

loc.stat_power_output_shield = loc.stat_power_output

return loc
"@.Replace("`r`n", "`n")
}

# Each mutation breaks exactly one rule of the alias shape. Guard names the
# scanner check expected to reject it; some mutations are also rejected by a
# second, redundant check.
function Get-LocalizationAccumulatorAliasMutations {
    $alias = 'loc.stat_power_output_shield = loc.stat_power_output'
    $tableEnd = "	},`n}`n"
    @(
        @{ name = 'two aliases'; guard = 'reference count'
            from = $alias; to = "$alias`nloc.stat_stamina_shield = loc.stat_stamina" }
        @{ name = 'alias of an alias'; guard = 'reference count'
            from = $alias; to = "$alias`nloc.stat_power_output_shield_2 = loc.stat_power_output_shield" }
        @{ name = 'alias to a missing key'; guard = 'single literal target'
            from = $alias; to = 'loc.stat_power_output_shield = loc.stat_missing' }
        @{ name = 'alias of the new key itself'; guard = 'single literal target'
            from = $alias; to = 'loc.stat_power_output_shield = loc.stat_power_output_shield' }
        @{ name = 'alias over an existing key'; guard = 'fresh alias key'
            from = $alias; to = 'loc.stat_stamina = loc.stat_power_output' }
        @{ name = 'alias over the target itself'; guard = 'fresh alias key'
            from = $alias; to = 'loc.stat_power_output = loc.stat_power_output' }
        @{ name = 'bracketed string key'; guard = 'exact alias tokens'
            from = $alias; to = 'loc["stat_power_output_shield"] = loc.stat_power_output' }
        @{ name = 'bracketed target key'; guard = 'exact alias tokens'
            from = $alias; to = 'loc.stat_power_output_shield = loc["stat_power_output"]' }
        @{ name = 'computed key'; guard = 'exact alias tokens'
            from = $alias; to = "local suffix = `"_shield`"`nloc[`"stat_power_output`" .. suffix] = loc.stat_power_output" }
        @{ name = 'comparison instead of assignment'; guard = 'exact alias tokens'
            from = $alias; to = 'loc.stat_power_output_shield == loc.stat_power_output' }
        @{ name = 'call on the right'; guard = 'reference positions'
            from = $alias; to = 'loc.stat_power_output_shield = table.clone(loc.stat_power_output)' }
        @{ name = 'method call on the target'; guard = 'statement boundary'
            from = $alias; to = 'loc.stat_power_output_shield = loc.stat_power_output:copy()' }
        @{ name = 'field of the target'; guard = 'statement boundary'
            from = $alias; to = 'loc.stat_power_output_shield = loc.stat_power_output.en' }
        @{ name = 'fallback on the right'; guard = 'statement boundary'
            from = $alias; to = 'loc.stat_power_output_shield = loc.stat_power_output or loc.stat_stamina' }
        @{ name = 'string literal on the right'; guard = 'reference count'
            from = $alias; to = 'loc.stat_power_output_shield = "PWR"' }
        @{ name = 'other variable on the right'; guard = 'reference count'
            from = $alias; to = "local other = { en = `"PWR`" }`nloc.stat_power_output_shield = other" }
        @{ name = 'accumulator referenced elsewhere'; guard = 'reference count'
            from = $alias; to = "$alias`nlocal size = #loc" }
        @{ name = 'alias before the table'; guard = 'reference positions'
            from = "local loc = {"; to = "loc.stat_power_output_shield = loc.stat_power_output`nlocal loc = {"
            remove = $true }
        @{ name = 'alias after the return'; guard = 'named accumulator return'
            from = "return loc"; to = "return loc`nloc.stat_power_output_shield = loc.stat_power_output"
            remove = $true }
        @{ name = 'alias inside a block'; guard = 'top-level statement'
            from = $alias; to = "do`n	$alias`nend" }
        @{ name = 'alias inside a function'; guard = 'top-level statement'
            from = $alias; to = "local function register()`n	$alias`nend`nregister()" }
        @{ name = 'shadowed accumulator'; guard = 'reference count'
            from = $alias; to = "do`n	local loc = { stat_power_output = {} }`n	$alias`nend" }
        @{ name = 'shadowed by a parameter'; guard = 'reference count'
            from = $alias; to = "local function register(loc)`n	$alias`nend`nregister(loc)" }
        @{ name = 'deferred accumulator table'; guard = 'reference count'
            from = 'local loc = {'; to = "local loc`nloc = {" }
        @{ name = 'container target table'; guard = 'single literal target'
            from = $tableEnd; to = "	},`n	stat_nested = {`n		inner = { en = `"IN`", [`"zh-tw`"] = `"內`" },`n	},`n}`n"
            alias = 'loc.stat_power_output_shield = loc.stat_nested' }
        @{ name = 'target with nested units'; guard = 'single literal target'
            from = $tableEnd; to = "	},`n	stat_nested = {`n		en = `"N`",`n		[`"zh-tw`"] = `"內`",`n		inner = { en = `"IN`", [`"zh-tw`"] = `"內內`" },`n	},`n}`n"
            alias = 'loc.stat_power_output_shield = loc.stat_nested' }
        @{ name = 'target reassigned after the alias'; guard = 'reference count'
            from = $alias; to = "$alias`nloc.stat_power_output = { en = `"Power`", [`"zh-tw`"] = `"能量`" }" }
        @{ name = 'extra entry after the alias'; guard = 'reference count'
            from = $alias; to = "$alias`nloc.stat_extra = { en = `"Extra`", [`"zh-tw`"] = `"額外`" }" }
        @{ name = 'keyword target that swallows the return'; guard = 'exact alias tokens'
            from = "$alias`n`nreturn loc"; to = "loc.stat_power_output_shield = loc.return loc"
            extra = "	[`"return`"] = { en = `"R`", [`"zh-tw`"] = `"返`" },`n}`n" }
    )
}

function Get-LocalizationAccumulatorAliasMutation($Mutation) {
    $source = Get-LocalizationAccumulatorAliasSource
    if ($Mutation['remove']) {
        $alias = "loc.stat_power_output_shield = loc.stat_power_output`n`n"
        if (-not $source.Contains($alias)) { throw 'Alias anchor missing.' }
        $source = $source.Replace($alias, '')
    }
    if (-not $source.Contains($Mutation.from)) { throw "Mutation anchor missing: $($Mutation.name)" }
    $index = $source.IndexOf($Mutation.from, [StringComparison]::Ordinal)
    $source = $source.Substring(0, $index) + $Mutation.to + $source.Substring($index + $Mutation.from.Length)
    if ($Mutation['extra']) {
        $source = $source.Replace("	},`n}`n", "	},`n" + $Mutation.extra)
    }
    if ($Mutation['alias']) {
        $source = $source.Replace('loc.stat_power_output_shield = loc.stat_power_output', $Mutation.alias)
    }
    $source
}
