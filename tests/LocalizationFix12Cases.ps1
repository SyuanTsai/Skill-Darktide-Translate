# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0

# Synthetic sources shared by the real LuaJIT and fixture-replay suites.
function Get-LocalizationFix12Cases {
    $mut = 'scripts/testmods/fix12_mut.lua'
    $reader = 'scripts/testmods/fix12_reader.lua'
    $writer = 'scripts/testmods/fix12_writer.lua'
    $color = 'scripts/foundation/utilities/color.lua'
    $source = 'local m=require("scripts/testmods/fix12_mut"); return {entry={en=m.outer()}}'
    $prefix = 'local state={alpha=1}; local M={state=state}; '
    $error = 'M.inner=function() state.alpha=9; error(tostring(state.alpha),0) end; '
    $pcall = 'M.outer=function() local _,err=pcall(M.inner); state.alpha=1; return err end; return M'
    $probe = 'scripts/testmods/fix12_probe.lua'
    $relay = 'scripts/testmods/fix13_relay.lua'
    $helper = 'scripts/testmods/fix13_helper.lua'
    @(
        @{ name='Fix13 F1 tail rawget tainted global'; modules=[ordered]@{ $writer='local p=rawget(_G,"Pad1"); COLORS_INITIALIZED=p and "present" or "absent"; return {}'; $reader='return {read=function() return rawget(_G,"COLORS_INITIALIZED") end}'; $relay='local r=require("scripts/testmods/fix12_reader"); local v=r.read(); return {}' }; source='require("scripts/testmods/fix12_writer"); require("scripts/testmods/fix13_relay"); return {entry={en="ok"}}'; code='execution_absent_engine_global'; key='Pad1' }
        @{ name='Fix13 F1 tail tainted wrapped function'; modules=[ordered]@{ $writer='local p=rawget(_G,"Pad1"); FIX11_FUNCTION=function() return "no" end; return {}'; $reader='return {run=function(f) return f() end}'; $relay='local r=require("scripts/testmods/fix12_reader"); local f=FIX11_FUNCTION; local v=r.run(f); return {}' }; source='require("scripts/testmods/fix12_writer"); require("scripts/testmods/fix13_relay"); return {entry={en="ok"}}'; code='execution_absent_engine_global'; key='Pad1' }
        @{ name='Fix13 F1 caught error restores loading reader'; modules=[ordered]@{ $reader='return {boom=function() error("expected",0) end}'; $relay='local r=require("scripts/testmods/fix12_reader"); local ok=pcall(r.boom); local v=rawget(_G,"Pad1"); return {}' }; source='require("scripts/testmods/fix13_relay"); return {entry={en="ok"}}'; success=$true; value='ok' }
        @{ name='Fix13 F2 returned factory closure'; modules=[ordered]@{ $reader='return {make=function() return function() return rawget(_G,"Pad1") end end}'; $writer='local r=require("scripts/testmods/fix12_reader"); local fn=r.make(); local v=fn(); return {}' }; source='require("scripts/testmods/fix12_writer"); return {entry={en="ok"}}'; code='execution_absent_engine_global'; key='Pad1' }
        @{ name='Fix13 F2 callback owned by loading module'; modules=[ordered]@{ $helper='return {apply=function(cb) return cb() end}'; $writer='local h=require("scripts/testmods/fix13_helper"); local v=h.apply(function() return rawget(_G,"Pad1") end); return {}' }; source='require("scripts/testmods/fix12_writer"); return {entry={en="ok"}}'; success=$true; value='ok' }
        @{ name='Fix13 F2 similar source names remain distinct'; modules=[ordered]@{ 'scripts/testmods/fix13_a.lua'='return {make=function() return function() return rawget(_G,"Pad1") end end}'; 'scripts/testmods/fix13_a_extra.lua'='local a=require("scripts/testmods/fix13_a"); local f=a.make(); local v=f(); return {}' }; source='require("scripts/testmods/fix13_a_extra"); return {entry={en="ok"}}'; code='execution_absent_engine_global'; key='Pad1' }
        @{ name='F1 pcall unwind'; modules=[ordered]@{ $mut=($prefix+$error+$pcall) }; source=$source; code='execution_game_data_mutated' }
        @{ name='F1 runtime error unwind'; modules=[ordered]@{ $mut=($prefix+'M.inner=function() state.alpha=9; local n=nil; return n+1 end; '+$pcall) }; source=$source; code='execution_game_data_mutated' }
        @{ name='F1 error escapes wrapper'; modules=[ordered]@{ $mut=($prefix+$error+'M.outer=function() return M.inner() end; return M') }; source=$source; code='execution_game_data_mutated' }
        @{ name='F1 pure unwind evidence'; modules=[ordered]@{ $color='Color={list={"red"}}; Color.red=function() local function inner() Color.list[1]="bad"; error("bad",0) end; local _,err=pcall(inner); Color.list[1]="red"; return err end; return Color' }; source='return {entry={en=Color.red()}}'; verify=$true; pureMutations=1; code='execution_game_data_mutated' }
        @{ name='F1 pure unwind restores evidence state'; modules=[ordered]@{ $color='Color={list={"red"}}; Color.red=function() error("expected",0) end; return Color'; $mut='return {outer=function() local ok=pcall(Color.red); rawset(Application,"warning",function() end); return tostring(ok) end}' }; source=$source; verify=$true; pureCalls=1; pureMutations=0; code='execution_game_data_mutated'; key='Application.warning' }
        @{ name='F1 clean pcall unwind restores tracing'; modules=[ordered]@{ $mut='return {outer=function() local ok=pcall(function() error("expected",0) end); local ok2=pcall(function() return "ok" end); return tostring(ok)..tostring(ok2) end}' }; source=$source; success=$true; value='falsetrue' }
        @{ name='F1 coroutine global during load'; modules=[ordered]@{ $probe='local c=coroutine; return {}' }; source='require("scripts/testmods/fix12_probe"); return {entry={en="ok"}}'; code='execution_unbound_global'; key='coroutine' }
        @{ name='F1 coroutine _G during load'; modules=[ordered]@{ $probe='local c=_G.coroutine; return {}' }; source='require("scripts/testmods/fix12_probe"); return {entry={en="ok"}}'; code='execution_unbound_global'; key='coroutine' }
        @{ name='F1 coroutine rawget during load'; modules=[ordered]@{ $probe='local c=rawget(_G,"coroutine"); return {}' }; source='require("scripts/testmods/fix12_probe"); return {entry={en="ok"}}'; code='execution_unbound_global'; key='coroutine' }
        @{ name='F1 coroutine require during load'; modules=[ordered]@{ $probe='local c=require("coroutine"); return {}' }; source='require("scripts/testmods/fix12_probe"); return {entry={en="ok"}}'; code='execution_unsupported_require'; key='coroutine' }
        @{ name='F1 coroutine global during call'; modules=[ordered]@{ $probe='return {read=function() return coroutine end}' }; source='local p=require("scripts/testmods/fix12_probe"); p.read(); return {entry={en="ok"}}'; code='execution_unbound_global'; key='coroutine' }
        @{ name='F1 coroutine _G during call'; modules=[ordered]@{ $probe='return {read=function() return _G.coroutine end}' }; source='local p=require("scripts/testmods/fix12_probe"); p.read(); return {entry={en="ok"}}'; code='execution_unbound_global'; key='coroutine' }
        @{ name='F1 coroutine rawget during call'; modules=[ordered]@{ $probe='return {read=function() return rawget(_G,"coroutine") end}' }; source='local p=require("scripts/testmods/fix12_probe"); p.read(); return {entry={en="ok"}}'; code='execution_unbound_global'; key='coroutine' }
        @{ name='F1 coroutine require during call'; modules=[ordered]@{ $probe='return {read=function() return require("coroutine") end}' }; source='local p=require("scripts/testmods/fix12_probe"); p.read(); return {entry={en="ok"}}'; code='execution_unsupported_require'; key='coroutine' }
        @{ name='F2 dynamic closure read'; modules=[ordered]@{ $reader='return {read=function() local inner=function() return rawget(_G,"Pad1") end; return inner() end}'; $writer='local r=require("scripts/testmods/fix12_reader"); local v=r.read(); return {}' }; source='require("scripts/testmods/fix12_writer"); return {entry={en="ok"}}'; code='execution_absent_engine_global'; key='Pad1' }
        @{ name='F2 own load closure'; modules=[ordered]@{ $writer='local inner=function() return rawget(_G,"Pad1") end; local v=inner(); return {}' }; source='require("scripts/testmods/fix12_writer"); return {entry={en="ok"}}'; success=$true; value='ok' }
        @{ name='F2 main callback direct'; modules=[ordered]@{ $writer='return {run=function(cb) return cb() end}' }; source='local m=require("scripts/testmods/fix12_writer"); m.run(function() return "ok" end); return {entry={en="ok"}}'; code='execution_game_callback_rejected' }
        @{ name='F2 main callback in table'; modules=[ordered]@{ $writer='return {run=function(arg) return arg.cb() end}' }; source='local m=require("scripts/testmods/fix12_writer"); m.run({cb=function() return "ok" end}); return {entry={en="ok"}}'; code='execution_game_callback_rejected' }
        @{ name='F2 main callback in nested table'; modules=[ordered]@{ $writer='return {run=function(arg) return arg.nested.cb() end}' }; source='local m=require("scripts/testmods/fix12_writer"); m.run({nested={cb=function() return "ok" end}}); return {entry={en="ok"}}'; code='execution_game_callback_rejected' }
        @{ name='F2 sort main callback cannot write game global'; modules=[ordered]@{ $writer='return {}' }; source='local m=require("scripts/testmods/fix12_writer"); table.sort({2,1},function(a,b) COLORS_INITIALIZED="bad"; return a<b end); return {entry={en="ok"}}'; code='execution_global_write'; key='COLORS_INITIALIZED' }
        @{ name='F2 sort main callback cannot read absent global'; modules=[ordered]@{ $writer='return {}' }; source='local m=require("scripts/testmods/fix12_writer"); table.sort({2,1},function(a,b) return rawget(_G,"Pad1") and a<b end); return {entry={en="ok"}}'; code='execution_absent_engine_global'; key='Pad1' }
        @{ name='F2 sort main callback remains usable'; modules=[ordered]@{ $writer='return {}' }; source='local m=require("scripts/testmods/fix12_writer"); local t={2,1}; table.sort(t,function(a,b) return a<b end); return {entry={en=tostring(t[1])}}'; success=$true; value='1' }
        @{ name='F3 stub rawset'; modules=[ordered]@{ $mut='return {outer=function() rawset(Application,"warning",function() end); return "bad" end}' }; source=$source; code='execution_game_data_mutated'; key='Application.warning' }
        @{ name='F3 stub rawset pure evidence'; modules=[ordered]@{ $color='Color={list={"red"}}; Color.red=function() rawset(Application,"warning",function() end); return "bad" end; return Color' }; source='return {entry={en=Color.red()}}'; verify=$true; pureMutations=1; code='execution_game_data_mutated'; key='Application.warning' }
        # These exact code/key pairs were measured with the 27433e0 driver in
        # real LuaJIT. Reads and calls must both fail at the original boundary.
        foreach ($context in @('main', 'game-load', 'game-call')) {
            foreach ($route in @(
                @{ name='direct'; expression='xpcall' }
                @{ name='_G'; expression='_G.xpcall' }
                @{ name='rawget'; expression='rawget(_G,"xpcall")' }
                @{ name='require'; expression='require("xpcall")' }
            )) {
                foreach ($action in @('read', 'call')) {
                    $expression = $route.expression
                    if ($action -ceq 'call') { $expression += '(function() return 1 end,tostring)' }
                    $module = 'return {}'
                    if ($context -ceq 'main') {
                        $main = 'local v=' + $expression + '; return {entry={en="ok"}}'
                    } elseif ($context -ceq 'game-load') {
                        $module = 'local v=' + $expression + '; return {}'
                        $main = 'require("scripts/testmods/fix12_probe"); return {entry={en="ok"}}'
                    } else {
                        $module = 'return {probe=function() local v=' + $expression + '; return "ok" end}'
                        $main = 'local p=require("scripts/testmods/fix12_probe"); p.probe(); return {entry={en="ok"}}'
                    }
                    $code = if ($route.name -ceq 'require') { 'execution_unsupported_require' }
                        elseif ($context -ceq 'main' -and $route.name -ceq 'rawget') { 'execution_unsupported_call' }
                        else { 'execution_unbound_global' }
                    $key = if ($context -ceq 'main' -and $route.name -ceq '_G') { '_G.xpcall' }
                        elseif ($context -ceq 'main' -and $route.name -ceq 'rawget') { 'rawget' }
                        else { 'xpcall' }
                    @{ name="xpcall $context $($route.name) $action"; modules=[ordered]@{ $probe=$module }; source=$main; code=$code; key=$key }
                }
            }
        }
        foreach ($case in @(Get-LocalizationFix13CapabilityCases)) { $case }
    )
}

function Set-LocalizationFix12Pin($Pin, $Case) {
    Set-LocalizationFix11Pin $Pin $Case
}

# The source-owner registry is trustworthy only while neither guest context can
# create chunks, inspect or change execution environments, or access debug.
# Assert the actual blocker code and key for every route and execution phase.
function Get-LocalizationFix13CapabilityCases {
    $probe = 'scripts/testmods/fix13_capability.lua'
    foreach ($name in @('load','loadstring','loadfile','dofile','debug','debug.getinfo','debug.sethook','setfenv','getfenv','string.dump')) {
        $parts = $name.Split('.')
        $root = $parts[0]
        $member = if ($parts.Count -gt 1) { '.' + $parts[1] } else { '' }
        foreach ($context in @('main', 'game-load', 'game-call')) {
            foreach ($route in @('direct', '_G', 'rawget', 'require')) {
                $expression = switch ($route) {
                    'direct' { $name }
                    '_G' { '_G.' + $name }
                    'rawget' { 'rawget(_G,"' + $root + '")' + $member }
                    'require' { 'require("' + $root + '")' + $member }
                }
                $module = 'return {}'
                if ($context -ceq 'main') {
                    $main = 'local v=' + $expression + '; return {entry={en="ok"}}'
                } elseif ($context -ceq 'game-load') {
                    $module = 'local v=' + $expression + '; return {}'
                    $main = 'require("scripts/testmods/fix13_capability"); return {entry={en="ok"}}'
                } else {
                    $module = 'return {probe=function() local v=' + $expression + '; return "ok" end}'
                    $main = 'local p=require("scripts/testmods/fix13_capability"); p.probe(); return {entry={en="ok"}}'
                }
                if ($route -ceq 'require') {
                    $code = 'execution_unsupported_require'; $key = $root
                } elseif ($context -ceq 'main' -and $route -ceq 'rawget') {
                    $code = 'execution_unsupported_call'; $key = 'rawget'
                } elseif ($context -ceq 'main' -and $route -ceq '_G') {
                    $code = 'execution_unbound_global'; $key = '_G.' + $root
                } elseif ($root -ceq 'string') {
                    $code = 'execution_unsupported_call'; $key = 'string.dump'
                } else {
                    $code = 'execution_unbound_global'; $key = $root
                }
                @{ name="Fix13 capability $name $context $route"; modules=[ordered]@{ $probe=$module }; source=$main; code=$code; key=$key }
            }
        }
    }
}
