# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0

function Get-LocalizationFix15bOperations {
    @(
        @{ builtin='math.deg'; body='return math.deg(math.pi)'; value='180' }
        @{ builtin='math.rad'; body='return math.rad(180)/math.pi'; value='1' }
        @{ builtin='string.len'; body='return string.len("abc")'; value='3' }
        @{ builtin='table.foreach'; body='return table.foreach({x="ok"},function(k,v) return k..v end)'; value='xok' }
        @{ builtin='table.foreachi'; body='return table.foreachi({"ok"},function(k,v) return tostring(k)..v end)'; value='1ok' }
        @{ builtin='table.getn'; body='return table.getn({1,2,3})'; value='3' }
        @{ builtin='table.move'; body='local t={1,2,3}; table.move(t,1,2,2); return table.concat(t,",")'; value='1,1,2' }
        @{ builtin='table.remove'; body='local t={1,2,3}; local v=table.remove(t,1); return tostring(v)..":"..table.concat(t,",")'; value='1:2,3' }
    )
}

function Get-LocalizationFix15bCases {
    $game = 'scripts/testmods/fix15b_builtin.lua'
    $data = 'scripts/testmods/fix15b_data.lua'
    $taint = 'scripts/testmods/fix15b_taint.lua'
    foreach ($operation in @(Get-LocalizationFix15bOperations)) {
        $fn = 'local function exercise() ' + $operation.body + ' end; '
        @{name=('main '+$operation.builtin); builtin=$operation.builtin; modules=[ordered]@{};
          source=($fn+'return {entry={en=tostring(exercise())}}'); success=$true; value=$operation.value}
        $module = $fn + 'local value=exercise(); return {value=tostring(value),run=exercise}'
        foreach ($phase in @('load','call')) {
            $expression = if ($phase -ceq 'load') { 'm.value' } else { 'tostring(m.run())' }
            @{name=('game '+$phase+' '+$operation.builtin); modules=[ordered]@{ $game=$module };
              source=('local m=require("scripts/testmods/fix15b_builtin"); return {entry={en='+$expression+'}}');
              success=$true; value=$operation.value}
        }
    }
    @{name='remove default position'; modules=[ordered]@{};
      source='local t={1,2,3}; local v=table.remove(t); return {entry={en=tostring(v)..":"..table.concat(t,",")}}'; success=$true; value='3:1,2'}
    @{name='remove empty'; modules=[ordered]@{};
      source='local t={}; local v=table.remove(t); return {entry={en=tostring(v)..":"..tostring(#t)}}'; success=$true; value='nil:0'}
    $modules = [ordered]@{ $data='return {events={"a","b","c"}}' }
    $tailModules = [ordered]@{ $data='return {events={"a","b","c"}}';
        $game='return {run=function() return string.sub("x",1) end}' }
    foreach ($prefix in @(
        @{name='direct'; modules=$modules; text='local s=require("scripts/testmods/fix15b_data"); '},
        @{name='after game tail'; modules=$tailModules; text='local g=require("scripts/testmods/fix15b_builtin"); g.run(); local s=require("scripts/testmods/fix15b_data"); '}
    )) {
        foreach ($operation in @(
            @{name='remove'; call='table.remove(s.events,1)'},
            @{name='move'; call='table.move({"x"},1,1,1,s.events)'},
            @{name='foreach callback'; call='table.foreach({1},function() s.events[1]="x" end)'},
            @{name='foreachi callback'; call='table.foreachi({1},function() s.events[1]="x" end)'}
        )) {
            @{name=($prefix.name+' proxy '+$operation.name); modules=$prefix.modules;
              source=($prefix.text+'local ok=pcall(function() '+$operation.call+' end); if ok then get_mod("unexpected") end; return {entry={en="bad"}}');
              code='execution_game_data_mutated'; immediate=$true}
        }
    }
    $copyModules = [ordered]@{ $data='return {events={"a","b","c"}}';
        $game='return {remove=function(t) table.remove(t,1) end,move=function(t) table.move({"x"},1,1,1,t) end}' }
    foreach ($operation in @('remove','move')) {
        @{name=('game proxy argument copy '+$operation); modules=$copyModules;
          source=('local s=require("scripts/testmods/fix15b_data"); local m=require("scripts/testmods/fix15b_builtin"); m.'+$operation+'(s.events); return {entry={en="bad"}}');
          code='execution_game_data_mutated'; immediate=$true}
        @{name=('game ordinary argument copy '+$operation); modules=$copyModules;
          source=('local m=require("scripts/testmods/fix15b_builtin"); m.'+$operation+'({"a","b"}); return {entry={en="bad"}}');
          code='execution_game_argument_mutated'; immediate=$true}
    }
    $taintModules = [ordered]@{ $data='return {"a","b"}';
        $taint='local a=require("scripts/testmods/fix15b_data"); local p=rawget(_G,"Pad1"); return {}' }
    foreach ($operation in @(
        @{name='remove'; call='table.remove(a,1)'},
        @{name='move'; call='table.move({"x"},1,1,1,a)'},
        @{name='move source'; call='table.move(a,1,1,1,{})'},
        @{name='foreach'; call='table.foreach(a,function() end)'},
        @{name='foreachi'; call='table.foreachi(a,function() end)'},
        @{name='getn'; call='table.getn(a)'},
        @{name='math deg'; call='math.deg(a)'},
        @{name='math rad'; call='math.rad(a)'},
        @{name='string'; call='string.len(a)'}
    )) {
        @{name=('tainted proxy '+$operation.name); modules=$taintModules;
          source=('local a=require("scripts/testmods/fix15b_data"); require("scripts/testmods/fix15b_taint"); '+$operation.call+'; return {entry={en="bad"}}');
          code='execution_absent_engine_global'; key='Pad1'; immediate=$true}
    }
    foreach ($method in @('foreach','foreachi')) {
        @{name=('callback guest taint '+$method); modules=[ordered]@{ $game=('table.'+$method+'({1},function() local p=rawget(_G,"Pad1") end); return {value="bad"}') };
          source='local m=require("scripts/testmods/fix15b_builtin"); return {entry={en=m.value}}';
          code='execution_absent_engine_global'; key='Pad1'; immediate=$true}
    }
    $caller = 'scripts/testmods/fix15b_callback_a.lua'
    $callee = 'scripts/testmods/fix15b_callback_b.lua'
    foreach ($tail in @(
        @{name='math.deg'; expression='math.deg(1)'},
        @{name='math.rad'; expression='math.rad(1)'},
        @{name='string.len'; expression='string.len("x")'},
        @{name='table.foreach'; expression='table.foreach({1},function() return 1 end)'},
        @{name='table.foreachi'; expression='table.foreachi({1},function() return 1 end)'},
        @{name='table.getn'; expression='table.getn({1})'},
        @{name='table.move'; expression='table.move({1},1,1,1)'},
        @{name='table.remove'; expression='table.remove({1})'}
    )) {
        @{name=('caller owner after tail '+$tail.name); exportScalar=$true; modules=[ordered]@{
            $caller='local b=require("scripts/testmods/fix15b_callback_b"); b.callback(); local p=rawget(_G,"Pad1"); return {}'
            $callee=('COLORS_INITIALIZED="clean"; return {callback=function() return '+$tail.expression+' end}')
          }; source='require("scripts/testmods/fix15b_callback_a"); return {entry={en=COLORS_INITIALIZED}}'; success=$true; value='clean'}
    }
    foreach ($method in @('foreach','foreachi')) {
        @{name=('caller owner after callback tail '+$method); exportScalar=$true; modules=[ordered]@{
            $caller=('local b=require("scripts/testmods/fix15b_callback_b"); table.'+$method+'({1},b.callback); local p=rawget(_G,"Pad1"); return {}')
            $callee='COLORS_INITIALIZED="clean"; return {callback=function() return table.getn({1}) end}'
          }; source='require("scripts/testmods/fix15b_callback_a"); return {entry={en=COLORS_INITIALIZED}}'; success=$true; value='clean'}
        @{name=('callback owner after builtin '+$method); exportScalar=$true; modules=[ordered]@{
            $caller=('local b=require("scripts/testmods/fix15b_callback_b"); table.'+$method+'({1},b.callback); return {}')
            $callee='COLORS_INITIALIZED="clean"; return {callback=function() local n=table.getn({1}); local p=rawget(_G,"Pad1") end}'
          }; source='require("scripts/testmods/fix15b_callback_a"); return {entry={en=COLORS_INITIALIZED}}';
          code='execution_absent_engine_global'; key='Pad1'; immediate=$true}
    }
}
