# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0

# Modeled on the Solo Play localization file: named language tables are
# returned, and a literal native table is registered with the localization
# manager backend immediately before the return.
function Get-LocalizationNativeBackendSource {
    param([switch] $WithoutZhTw, [switch] $WithoutScrollZhTw)
    $scrollZhTw = if ($WithoutZhTw -or $WithoutScrollZhTw) { '' } else { "`n" + '		["zh-tw"] = "捲動浩劫條件",' }
    $missionZhTw = if ($WithoutZhTw) { '' } else { "`n" + '		["zh-tw"] = "任務選項",' }
    @"
local localization = {
	mod_name = {
		en = "Solo Play",
		["zh-cn"] = "单人游戏",
		ru = "Игра в соло",
		["zh-tw"] = "單人遊戲",
	},
	language = {
		en = "Language",
		["zh-tw"] = "語言",
	},
}

local native_localization = {
	loc_soloplay_scroll_conditions = {
		en = "Scroll Havoc Conditions",
		["zh-cn"] = "滚动浩劫状况",
		ru = "Прокрутить условия",$scrollZhTw
	},
	loc_soloplay_mission_options = {
		en = "Mission Options",
		["zh-cn"] = "任务选项",$missionZhTw
	},
}

local localization_manager = Managers.localization
local language = localization_manager:language()
local backend_localizations = {}

for key, translations in pairs(native_localization) do
	backend_localizations[key] = translations[language] or translations.en
end

localization_manager:append_backend_localizations(backend_localizations)
localization_manager:reset_cache()

return localization
"@.Replace("`r`n", "`n")
}

# Each mutation breaks exactly one fail-closed rule of the native backend shape.
# Guard names the scanner check that rejects it.
function Get-LocalizationNativeBackendMutations {
    $append = 'localization_manager:append_backend_localizations(backend_localizations)'
    $reset = 'localization_manager:reset_cache()'
    $tableEnd = "	},`n}`n`nlocal localization_manager"
    @(
        @{ name = 'extra statement inside the tail'; guard = 'exact tail tokens'
            from = "$append`n$reset"; to = "$append`nprint(`"registered`")`n$reset" }
        @{ name = 'different manager method'; guard = 'exact tail tokens'
            from = $append; to = 'localization_manager:add_backend_localizations(backend_localizations)' }
        @{ name = 'different language fallback'; guard = 'exact tail tokens'
            from = 'translations[language] or translations.en'; to = 'translations["zh-tw"] or translations.en' }
        @{ name = 'constant language instead of the manager query'; guard = 'exact tail tokens'
            from = 'local language = localization_manager:language()'; to = 'local language = "zh-tw"' }
        @{ name = 'missing reset_cache'; guard = 'exact tail tokens'
            from = "$append`n$reset"; to = $append }
        @{ name = 'second append call'; guard = 'exact tail tokens'
            from = "$append`n$reset"; to = "$append`n$append`n$reset" }
        @{ name = 'table mutated after declaration'; guard = 'declaration adjacency and reference count'
            from = $tableEnd; to = "	},`n}`nnative_localization.loc_soloplay_mission_options.en = `"Changed`"`n`nlocal localization_manager" }
        @{ name = 'table used after registration'; guard = 'tail adjacent to return and reference count'
            from = "$reset`n`nreturn localization"; to = "$reset`nlocal copied = native_localization`n`nreturn localization" }
        @{ name = 'manager global shadowed'; guard = 'reference count'
            from = 'local localization = {'; to = "local Managers = {}`nlocal localization = {" }
        @{ name = 'tail name reused before the native table'; guard = 'reference count'
            from = 'local localization = {'; to = "local language = `"zh-tw`"`nlocal localization = {" }
        @{ name = 'non-literal native value'; guard = 'literal native table'
            from = 'en = "Mission Options",'; to = 'en = "Mission " .. "Options",' }
    )
}

# The host binds the manager model only for the exact shape. These cases send
# the model line to the driver directly, so the driver's own checks are exercised.
function Get-LocalizationNativeBackendDriverCases {
    $base = Get-LocalizationNativeBackendSource
    $append = 'localization_manager:append_backend_localizations(backend_localizations)'
    $reset = 'localization_manager:reset_cache()'
    $query = 'local language = localization_manager:language()'
    @(
        @{ name = 'model absent without the host line'; source = $base; language = $null; code = 'execution_unbound_global'; key = 'Managers' }
        @{ name = 'unsupported modeled language'; source = $base; language = 'zh-cn'; code = 'execution_invalid_binding'; key = '' }
        @{ name = 'reset before append'; source = $base.Replace("$append`n$reset", "$reset`n$append"); language = 'zh-tw'
            code = 'execution_unsupported_call'; key = 'Managers.localization:reset_cache' }
        @{ name = 'missing reset'; source = $base.Replace("$append`n$reset", $append); language = 'zh-tw'
            code = 'execution_unsupported_call'; key = 'Managers.localization:reset_cache' }
        @{ name = 'second append'; source = $base.Replace($append, "$append`n$append"); language = 'en'
            code = 'execution_unsupported_call'; key = 'Managers.localization:append_backend_localizations' }
        @{ name = 'second language query'; source = $base.Replace($query, "$query`nlocal again = localization_manager:language()"); language = 'en'
            code = 'execution_unsupported_call'; key = 'Managers.localization:language' }
        @{ name = 'unknown manager method'; source = $base.Replace($append, 'localization_manager:add_backend_localizations(backend_localizations)'); language = 'en'
            code = 'execution_unsupported_call'; key = 'Managers.localization:add_backend_localizations' }
        @{ name = 'other Managers member'; source = $base.Replace($query, "local ui = Managers.ui`n$query"); language = 'en'
            code = 'execution_unbound_global'; key = 'Managers.ui' }
        @{ name = 'manager member write'; source = $base.Replace($query, "localization_manager.language = nil`n$query"); language = 'en'
            code = 'execution_global_write'; key = 'Managers.localization.language' }
        @{ name = 'append without a table'; source = $base.Replace($append, 'localization_manager:append_backend_localizations(language)'); language = 'en'
            code = 'execution_unsupported_call'; key = 'Managers.localization:append_backend_localizations' }
        @{ name = 'non-string backend value'; source = $base.Replace('en = "Mission Options",', 'en = 7,'); language = 'en'
            code = 'execution_unsupported_value'; key = 'backend' }
    )
}

function Invoke-LocalizationNativeBackendDriver {
    param([AllowNull()][scriptblock] $Engine, [string] $LuaJitPath, [Parameter(Mandatory)][string] $Source,
        [AllowNull()][string] $Language, [Parameter(Mandatory)][Collections.IDictionary] $Pin)
    $driver = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../skills/auto-update-darktide-mod/assets/localization-exec-driver.lua'))
    & (Get-Module LuaLocalizationExecution) {
        param($Engine, $LuaJitPath, $Source, $Language, $Pin, $Driver)
        $bytes = [Text.Encoding]::UTF8.GetBytes($Source)
        $sources = [Collections.Generic.Dictionary[string,byte[]]]::new([StringComparer]::Ordinal)
        $sources.Add('', $bytes)
        $selfMod = Get-LuaExecutionSelfModIdentity $Source
        if ($null -eq $selfMod) { $selfMod = '-' }
        $packet = New-LuaExecutionPacket 'raw' $selfMod $sources (Get-LuaExecutionGameSourceBindings $Pin '') $Language
        if ($null -ne $Engine) { return & $Engine $Driver (Get-ExecutionHash $bytes) $packet ${function:Invoke-ExecutionProcess} }
        try { Invoke-ExecutionProcess $LuaJitPath $Driver $packet }
        catch {
            if ($_.Exception.Message -cnotmatch '^execution_[a-z_]+:') { throw }
            [ordered]@{ failure = $_.Exception.Message }
        }
    } $Engine $LuaJitPath $Source $Language $Pin $driver
}

function Get-LocalizationNativeBackendMutation {
    param([Parameter(Mandatory)] $Mutation, [string] $Source = (Get-LocalizationNativeBackendSource))
    if (-not $Source.Contains($Mutation.from)) { throw "Native backend mutation anchor is missing: $($Mutation.name)" }
    $index = $Source.IndexOf($Mutation.from, [StringComparison]::Ordinal)
    $Source.Substring(0, $index) + $Mutation.to + $Source.Substring($index + $Mutation.from.Length)
}
