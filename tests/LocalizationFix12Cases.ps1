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
    $fix14 = 'scripts/testmods/fix14_export.lua'
    $tainted = 'scripts/testmods/fix14_tainted.lua'
    $clean = 'scripts/testmods/fix14_clean.lua'
    $fix14bA = 'scripts/testmods/fix14b_a.lua'
    $fix14bB = 'scripts/testmods/fix14b_b.lua'
    $taintedSource = 'local p=rawget(_G,"Pad1"); return {p and "present" or "absent"}'
    $taintedPrefix = 'local m=require("scripts/testmods/fix14_tainted"); '
    @(
        @{ name='Fix14 Fix14b F1 missing gfind main function'; modules=[ordered]@{}; source='return {entry={en=string.gfind("one","%a+")}}'; code='execution_unsupported_call'; key='string.gfind' }
        @{ name='Fix14 Fix14b F1 missing gfind main method'; modules=[ordered]@{}; source='return {entry={en=("one"):gfind("%a+")}}'; code='execution_unsupported_call'; key='string.gfind' }
        @{ name='Fix14 Fix14b F1 missing gfind game table export'; modules=[ordered]@{ $fix14='return {iter=string.gfind("one two","%a+")}' }; source='require("scripts/testmods/fix14_export"); return {entry={en="unexpected"}}'; code='execution_unsupported_call'; key='string.gfind' }
        @{ name='Fix14 Fix14b F1 missing gfind game direct export'; modules=[ordered]@{ $fix14='return string.gfind("one two","%a+")' }; source='require("scripts/testmods/fix14_export"); return {entry={en="unexpected"}}'; code='execution_unsupported_call'; key='string.gfind' }
        @{ name='Fix14 Fix14b F1 missing gfind game method'; modules=[ordered]@{ $fix14='return ("one two"):gfind("%a+")' }; source='require("scripts/testmods/fix14_export"); return {entry={en="unexpected"}}'; code='execution_unsupported_call'; key='string.gfind' }
        @{ name='Fix14 Fix14b F1 gmatch ordinary captures'; modules=[ordered]@{}; source='local function collect(f) local s=""; for a,b in f do s=s..a..b end; return s end; return {entry={en=collect(string.gmatch("a1 b2","(%a)(%d)"))..":"..collect(("a1 b2"):gmatch("(%a)(%d)"))}}'; success=$true; value='a1b2:a1b2' }
        @{ name='Fix14 Fix14b F2 pairs step after retrospective taint'; modules=[ordered]@{ $fix14bA='return {secret="ok"}'; $fix14bB='local a=require("scripts/testmods/fix14b_a"); local p=rawget(_G,"Pad1"); return {p and "yes" or "no"}' }; source='local a=require("scripts/testmods/fix14b_a"); local f=pairs(a); require("scripts/testmods/fix14b_b"); local v=select(2,f(nil,nil)); return {entry={en=v}}'; code='execution_absent_engine_global'; key='Pad1' }
        @{ name='Fix14 Fix14b F2 ipairs step after retrospective taint'; modules=[ordered]@{ $fix14bA='return {"ok"}'; $fix14bB='local a=require("scripts/testmods/fix14b_a"); local p=rawget(_G,"Pad1"); return {p and "yes" or "no"}' }; source='local a=require("scripts/testmods/fix14b_a"); local f=ipairs(a); require("scripts/testmods/fix14b_b"); local v=select(2,f(nil,0)); return {entry={en=v}}'; code='execution_absent_engine_global'; key='Pad1' }
        @{ name='Fix14 Fix14b F2 clean pairs iteration and manual step'; modules=[ordered]@{ $fix14bA='return {secret="ok"}' }; source='local a=require("scripts/testmods/fix14b_a"); local s=""; for k,v in pairs(a) do s=s..k..":"..v end; local f=pairs(a); local k=select(1,f(nil,nil)); local v=select(2,f(nil,nil)); return {entry={en=s..":"..k..":"..v}}'; success=$true; value='secret:ok:secret:ok' }
        @{ name='Fix14 Fix14b F2 clean ipairs iteration and manual step'; modules=[ordered]@{ $fix14bA='return {"one","two"}' }; source='local a=require("scripts/testmods/fix14b_a"); local s=""; for i,v in ipairs(a) do s=s..tostring(i)..v end; local f=ipairs(a); local i=select(1,f(nil,0)); local v=select(2,f(nil,0)); return {entry={en=s..":"..tostring(i)..":"..v}}'; success=$true; value='1one2two:1:one' }
        @{ name='Fix14 math table exports and stable bindings'; modules=[ordered]@{ $fix14='return {floor=math.floor,nested={ceil=math.ceil}}' }; source='local m=require("scripts/testmods/fix14_export"); return {entry={en=tostring(m.floor(1.5))..":"..tostring(m.nested.ceil(1.2))..":"..tostring(math.floor==math.floor)..":"..tostring(m.floor==m.floor)}}'; success=$true; value='1:2:true:true' }
        @{ name='Fix14 math direct export'; modules=[ordered]@{ $fix14='return math.abs' }; source='local f=require("scripts/testmods/fix14_export"); return {entry={en=tostring(f(-7))}}'; success=$true; value='7' }
        @{ name='Fix14 math main and game calls'; modules=[ordered]@{ $fix14='return {calc=function() return math.max(math.floor(2.9),math.ceil(2.1)) end}' }; source='local m=require("scripts/testmods/fix14_export"); return {entry={en=tostring(m.calc())..":"..tostring(math.abs(-4))..":"..tostring(math.pi>3)..":"..tostring(math.huge>math.pi)}}'; success=$true; value='3:4:true:true' }
        @{ name='Fix14 math preserves multiple returns'; modules=[ordered]@{ $fix14='return {modf=math.modf}' }; source='local m=require("scripts/testmods/fix14_export"); return {entry={en=tostring(select(2,m.modf(1.5)))..":"..tostring(select(2,math.modf(2.25)))}}'; success=$true; value='0.5:0.25' }
        @{ name='Fix14 math random remains excluded'; modules=[ordered]@{}; source='local f=math.random; return {entry={en="unexpected"}}'; code='execution_unsupported_call'; key='math.random' }
        @{ name='Fix14 math randomseed remains excluded'; modules=[ordered]@{}; source='local f=math.randomseed; return {entry={en="unexpected"}}'; code='execution_unsupported_call'; key='math.randomseed' }
        @{ name='Fix14 gmatch iterator table export'; modules=[ordered]@{ $fix14='return {iter=string.gmatch("one two","%a+")}' }; source='local m=require("scripts/testmods/fix14_export"); return {entry={en=m.iter()..":"..m.iter()}}'; success=$true; value='one:two' }
        @{ name='Fix14 gmatch iterator direct export'; modules=[ordered]@{ $fix14='return ("one"):gmatch("%a+")' }; source='local f=require("scripts/testmods/fix14_export"); return {entry={en=f()}}'; success=$true; value='one' }
        @{ name='Fix14 gmatch ordinary iteration'; modules=[ordered]@{ $fix14='return {count=function() local n=0; for x in string.gmatch("one two","%a+") do n=n+1 end; return n end}' }; source='local m=require("scripts/testmods/fix14_export"); local n=0; for x in ("a b"):gmatch("%a+") do n=n+1 end; return {entry={en=tostring(n)..":"..tostring(m.count())}}'; success=$true; value='2:2' }
        @{ name='Fix14 registered guest binding exports'; modules=[ordered]@{ $fix14='return {a=type,b=pairs({}),c=ipairs({}),d=rawset,e=require,f=get_mod,g=Localize,h=get_mod("fixture").localize,i=settings,j=require("scripts/utilities/ui/text").localize_to_upper,k=string.upper,l=table.concat}' }; source='local mod=get_mod("fixture"); if not mod then return end; local m=require("scripts/testmods/fix14_export"); return {entry={en=type(m.a)..":"..type(m.b)..":"..type(m.c)..":"..type(m.d)..":"..type(m.e)..":"..type(m.f)..":"..type(m.g)..":"..type(m.h)..":"..type(m.i)..":"..type(m.j)..":"..type(m.k)..":"..type(m.l)}}'; success=$true; value='function:function:function:function:function:function:function:function:function:function:function:function' }
        @{ name='Fix14 proxy iterator ordinary behavior'; modules=[ordered]@{ $clean='return {"one","two"}' }; source='local c=require("scripts/testmods/fix14_clean"); local value=""; for i,v in ipairs(c) do value=value..v end; return {entry={en=value}}'; success=$true; value='onetwo' }
        foreach ($test in @(
            @{ name='math abs proxy'; call='math.abs(m)' }
            @{ name='math second argument proxy'; call='math.max(1,m)' }
            @{ name='gmatch iterator proxy'; call='local f=string.gmatch("one","%a+"); f(m)' }
            @{ name='gmatch method iterator proxy'; call='local f=("one"):gmatch("%a+"); f(m)' }
            @{ name='type ignored argument proxy'; call='type("ok",m)' }
            @{ name='pairs ignored argument proxy'; call='pairs({},m)' }
            @{ name='ipairs ignored argument proxy'; call='ipairs({},m)' }
            @{ name='pairs proxy iterator state'; call='local c=require("scripts/testmods/fix14_clean"); local f=pairs(c); f(m,nil)' }
            @{ name='pairs proxy iterator key'; call='local c=require("scripts/testmods/fix14_clean"); local f=pairs(c); f(c,m)' }
            @{ name='pairs proxy iterator extra'; call='local c=require("scripts/testmods/fix14_clean"); local f=pairs(c); f(c,nil,m)' }
            @{ name='ipairs proxy iterator state'; call='local c=require("scripts/testmods/fix14_clean"); local f=ipairs(c); f(m,0)' }
            @{ name='rawset value proxy'; call='rawset({},"key",m)' }
            @{ name='exported rawset value proxy'; call='local c=require("scripts/testmods/fix14_export"); c.raw({},"key",m)' }
            @{ name='exported settings argument proxy'; call='local c=require("scripts/testmods/fix14_export"); c.settings("mod",m)' }
            @{ name='require path proxy'; call='require(m)' }
            @{ name='Localize argument proxy'; call='Localize(m)' }
            @{ name='Localize extra proxy'; call='Localize("key",m)' }
            @{ name='TextUtils argument proxy'; call='local t=require("scripts/utilities/ui/text"); t.localize_to_upper(m)' }
            @{ name='get_mod argument proxy'; call='get_mod(m)' }
            @{ name='mod localize argument proxy'; call='mod:localize(m)' }
            @{ name='mod localize receiver proxy'; call='local f=mod.localize; f(m,"key")' }
            @{ name='mod add strings proxy'; call='mod:add_global_localize_strings(m)' }
            @{ name='mod io_dofile proxy'; call='mod:io_dofile(m)' }
            @{ name='symbol concat proxy'; call='local v=Localize("key")..m' }
            @{ name='symbol arithmetic proxy'; call='local v=Localize("key")+m' }
            @{ name='symbol proxy key'; call='local v=Localize("key")[m]' }
            @{ name='math proxy key'; call='local v=math[m]' }
            @{ name='string proxy key'; call='local v=string[m]' }
            @{ name='primitive string proxy key'; call='local v=("one")[m]' }
            @{ name='table proxy key'; call='local v=table[m]' }
            @{ name='mod proxy key'; call='local v=mod[m]' }
            @{ name='module symbol proxy key'; call='local t=require("scripts/utilities/ui/text"); local v=t[m]' }
            @{ name='global proxy key'; call='local v=_G[m]' }
            @{ name='game proxy key'; call='local c=require("scripts/testmods/fix14_clean"); local v=c[m]' }
            @{ name='stub proxy key'; call='local v=Application[m]' }
            @{ name='math proxy write key'; call='math[m]=1' }
            @{ name='math proxy write value'; call='math.x=m' }
            @{ name='string proxy write key'; call='string[m]=1' }
            @{ name='table proxy write key'; call='table[m]=1' }
            @{ name='mod proxy write key'; call='mod[m]=1' }
            @{ name='module symbol proxy write key'; call='local t=require("scripts/utilities/ui/text"); t[m]=1' }
            @{ name='global proxy write key'; call='_G[m]=1' }
            @{ name='game proxy write key'; call='local c=require("scripts/testmods/fix14_clean"); c[m]=1' }
            @{ name='game proxy write value'; call='local c=require("scripts/testmods/fix14_clean"); c.extra=m' }
            @{ name='stub proxy write key'; call='Application[m]=1' }
            @{ name='environment proxy write value'; call='Fix14_unbound=m' }
        )) {
            $modules = [ordered]@{ $tainted=$taintedSource; $clean='return {"one","two"}' }
            if ($test.name -like 'exported *') { $modules[$fix14] = 'return {raw=rawset,settings=settings}' }
            $main = 'local mod=get_mod("fixture"); if not mod then return end; ' + $taintedPrefix +
                'local ok=pcall(function() ' + $test.call + ' end); return {entry={en=tostring(ok)}}'
            @{ name=('Fix14 ' + $test.name); modules=$modules; source=$main; code='execution_absent_engine_global'; key='Pad1' }
        }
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
