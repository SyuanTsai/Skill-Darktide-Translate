# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0

# Synthetic dependencies model the chunk-level absent read without copying game code.
function Get-LocalizationFix16Cases {
    $input = 'scripts/managers/input/input_utils.lua'
    $absent = 'scripts/testmods/fix16_absent.lua'
    $outer = 'scripts/testmods/fix16_outer.lua'
    $inner = 'scripts/testmods/fix16_inner.lua'
    $inputModules = [ordered]@{
        $input = 'local p=rawget(_G,"Pad1"); return {apply_color_to_input_text=function(t,c) return "[1]"..t end}'
    }
    $guard = 'local mod=get_mod("fixture"); if not mod then return end; '
    $use = 'IU.apply_color_to_input_text("F",{255,255,255,255})'
    $absentModules = [ordered]@{ $absent='local p=rawget(_G,"Pad1"); return {value="tainted"}' }
    $nestedModules = [ordered]@{
        $outer='local function load() require("scripts/testmods/fix16_inner") end; load(); return {}'
        $inner='local p=rawget(_G,"Pad1"); COLORS_INITIALIZED=p and "pad" or "nopad"; return {}'
    }
    @(
        @{name='input top-level control'; modules=$inputModules; source=($guard+'local IU=require("scripts/managers/input/input_utils"); return {entry={en='+$use+'}}'); success=$true; value='[1]F'}
        @{name='input lazy return'; modules=$inputModules; source=($guard+'local function key_text(t) local IU=require("scripts/managers/input/input_utils"); return IU.apply_color_to_input_text(t,{255,255,255,255}) end; return {entry={en=key_text("F")}}'); success=$true; value='[1]F'}
        @{name='input lazy upvalue'; modules=$inputModules; source=($guard+'local IU; local function load() IU=require("scripts/managers/input/input_utils") end; load(); return {entry={en='+$use+'}}'); success=$true; value='[1]F'}
        # The real mod stub stays immutable. A guest-owned table exercises the
        # Markers-shaped field function without introducing a new capability.
        @{name='input lazy mod field'; modules=$inputModules; source=($guard+'local mod={}; mod._get_x=function(t) local IU=require("scripts/managers/input/input_utils"); return IU.apply_color_to_input_text(t,{255,255,255,255}) end; return {entry={en=mod._get_x("F")}}'); success=$true; value='[1]F'}
        # Guest-owned MOD fields are recorded (fb821de); driver methods stay immutable.
        @{name='mod stub methods remain immutable'; modules=$inputModules; source=($guard+'mod.localize=function() local IU=require("scripts/managers/input/input_utils"); return IU end; return {entry={en="bad"}}'); code='execution_global_write'; key='mod:localize'; immediate=$true}
        @{name='absent top-level load only'; modules=$absentModules; source='require("scripts/testmods/fix16_absent"); return {entry={en="loaded"}}'; success=$true; value='loaded'}
        @{name='absent lazy load only'; modules=$absentModules; source='local function load() require("scripts/testmods/fix16_absent") end; load(); return {entry={en="loaded"}}'; success=$true; value='loaded'}
        @{name='absent lazy export read'; modules=$absentModules; source='local a; local function load() a=require("scripts/testmods/fix16_absent") end; load(); return {entry={en=a.value}}'; code='execution_absent_engine_global'; key='Pad1'; immediate=$true}
        @{name='nested game lazy load only'; modules=$nestedModules; exportScalar=$true; source='require("scripts/testmods/fix16_outer"); return {entry={en="loaded"}}'; success=$true; value='loaded'}
        @{name='nested game taint belongs to inner scalar writer'; modules=$nestedModules; exportScalar=$true; source='require("scripts/testmods/fix16_outer"); return {entry={en=COLORS_INITIALIZED}}'; code='execution_absent_engine_global'; key='Pad1'; immediate=$true}
    )
}
