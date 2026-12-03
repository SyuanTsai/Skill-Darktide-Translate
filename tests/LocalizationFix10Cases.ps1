# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0

# These synthetic modules are generated in a temporary fixture root.  Both the
# real LuaJIT run and the fixture replay exercise the same packets and cases.
function Get-LocalizationFix10Cases {
    $inputPath = 'scripts/managers/input/input_utils.lua'
    $input = 'local p=rawget(_G,"Pad1"); local M={}; M.apply_color_to_input_text=function(s,c) return s end; M.data="unsafe"; return M'
    $cleanPath = 'scripts/testmods/fix10_clean.lua'
    $taintedPath = 'scripts/testmods/fix10_tainted.lua'
    $prefix = 'local input=require("scripts/managers/input/input_utils"); '
    @(
        @{ group='F1'; name='clean table.insert'; modules=[ordered]@{
            $inputPath=$input; $cleanPath='local insert=table.insert; return {run=function() local t={}; insert(t,"ok"); return t[1] end}'
        }; source=$prefix + 'local c=require("scripts/testmods/fix10_clean"); return {entry={en=c.run()}}'; success=$true; value='ok' }
        @{ group='F1'; name='clean string.split wrapper'; modules=[ordered]@{
            $inputPath=$input; $cleanPath='local split=string.split; return {run=function() return split("a|b","|")[1] end}'
        }; source=$prefix + 'local c=require("scripts/testmods/fix10_clean"); return {entry={en=c.run()}}'; success=$true; value='a' }
        @{ group='F1'; name='audited table.insert in verification mode'; modules=[ordered]@{
            $inputPath=$input; 'scripts/foundation/utilities/string.lua'='local insert=table.insert; string.trim=function(s) local t={}; insert(t,s); return t[1] end; string.split=function(s) return {s} end; return {}'
        }; source=$prefix + 'return {entry={en=string.trim("ok")}}'; success=$true; value='ok'; verify=$true }
        @{ group='F1'; name='reverse contamination through pairs'; modules=[ordered]@{
            $taintedPath='local pairs=pairs; local p=rawget(_G,"Pad1"); return {f=function() return pairs end}'
        }; source='local list=Color.list; local m=require("scripts/testmods/fix10_tainted"); assert(list==Color.list); return {entry={en=Color.list[1]}}'; success=$true; value='red' }
        @{ group='F1'; name='tainted module data remains blocked'; modules=[ordered]@{
            $inputPath=$input
        }; source=$prefix + 'return {entry={en=input.data}}'; success=$false; value='Pad1' }
        @{ group='F1'; name='game wrapper target remains traversable'; modules=[ordered]@{
            'scripts/foundation/utilities/string.lua'='local p=rawget(_G,"Pad1"); string.split=function(s) return {p and "yes" or s} end; string.trim=function(s) return s end; return {}'
            $cleanPath='local split=string.split; return {run=function() return split("ok","|")[1] end}'
        }; source='local c=require("scripts/testmods/fix10_clean"); return {entry={en=c.run()}}'; success=$false; value='Pad1' }
        @{ group='F1'; name='main and game closures retain guest provenance'; modules=[ordered]@{
            $taintedPath='local data={value="unsafe"}; local p=rawget(_G,"Pad1"); return {f=function() return data.value end}'
        }; source='local m=require("scripts/testmods/fix10_tainted"); local function main_closure() return m.f() end; return {entry={en=main_closure()}}'; success=$false; value='Pad1' }
        @{ group='F2'; name='function presence branch'; modules=[ordered]@{
            $taintedPath='local M={}; if not rawget(_G,"Pad1") then M.fallback=function() end end; return M'
        }; source='local m=require("scripts/testmods/fix10_tainted"); return {entry={en=m.fallback and "no_pad" or "has_pad"}}'; success=$false; value='Pad1' }
        @{ group='F2'; name='function identity branch'; modules=[ordered]@{
            $taintedPath='local M={a=function() end,b=function() end}; if rawget(_G,"Pad1") then M.active=M.a else M.active=M.b end; return M'
        }; source='local m=require("scripts/testmods/fix10_tainted"); return {entry={en=(m.active==m.b) and "no_pad" or "has_pad"}}'; success=$false; value='Pad1' }
        @{ group='F2'; name='audited function identity and call'; modules=[ordered]@{
            $inputPath=$input
        }; source=$prefix + 'local f=input.apply_color_to_input_text; assert(f==input.apply_color_to_input_text); return {entry={en=f("ok",{})}}'; success=$true; value='ok' }
    )
}
