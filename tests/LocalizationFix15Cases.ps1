# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0

# Handwritten modules exercise the same reader boundary as the pinned sources.
function Get-LocalizationFix15Cases {
    $string = 'scripts/foundation/utilities/string.lua'
    $color = 'scripts/foundation/utilities/color.lua'
    $data = 'scripts/testmods/fix15_data.lua'
    $a = 'scripts/testmods/fix15_a.lua'
    $b = 'scripts/testmods/fix15_b.lua'
    $c = 'scripts/testmods/fix15_c.lua'
    $trim = 'string.trim=function(s) return string.sub(s,1,-1) end; string.split=function(s) return {s} end; return {}'
    $datum = 'return {events={"b","a"}, key="original"}'
    $modules = [ordered]@{ $string=$trim; $data=$datum }
    $path = 'scripts/testmods/fix15_data'
    $guard = 'local mod=get_mod("fixture"); if not mod then return end; '
    $plain = 'local S=require("' + $path + '"); '
    $direct = 'local S=require((string.trim("' + $path + '"))); '
    $cached = 'local req=require; string.trim("x"); local S=req("' + $path + '"); '
    $read = 'return {entry={en=S.events[1]..":"..S.events[2]..":"..S.key}}'
    @(
        @{name='read baseline'; modules=$modules; source=($guard+$plain+$read); success=$true; value='b:a:original'}
        foreach ($form in @(@{name='direct'; prefix=$direct}, @{name='cached'; prefix=$cached})) {
            @{name=($form.name+' read'); modules=$modules; source=($guard+$form.prefix+$read); success=$true; value='b:a:original'}
            foreach ($op in @(
                @{name='insert remove'; text='table.insert(S.events,1,"x"); local n=tostring(#S.events); table.remove(S.events,1); return {entry={en=n}}'}
                @{name='sort restore'; text='local a=S.events[1]; local b=S.events[2]; table.sort(S.events); S.events[1]=a; S.events[2]=b; return {entry={en="unexpected"}}'}
                @{name='assignment restore'; text='local old=S.key; S.key="changed"; S.key=old; return {entry={en="unexpected"}}'}
            )) {
                @{name=($form.name+' '+$op.name); modules=$modules; source=($guard+$form.prefix+$op.text); code='execution_game_data_mutated'; immediate=$true}
            }
            foreach ($op in @(
                @{name='insert boundary'; text='local ok=pcall(table.insert,S.events,1,"x"); if ok then get_mod("unexpected") end; return {entry={en="stopped"}}'}
                @{name='sort boundary'; text='local ok=pcall(table.sort,S.events); if ok then get_mod("unexpected") end; return {entry={en="stopped"}}'}
                @{name='assignment boundary'; text='local ok=pcall(function() S.key="changed"; S.key="original" end); if ok then get_mod("unexpected") end; return {entry={en="stopped"}}'}
            )) {
                @{name=($form.name+' '+$op.name); modules=$modules; source=($guard+$form.prefix+$op.text); code='execution_game_data_mutated'; immediate=$true}
            }
        }
        @{name='rawget proxy after tail'; modules=$modules; source=($guard+$cached+'local events=rawget(S,"events"); table.insert(events,1,"x"); return {entry={en="unexpected"}}'); code='execution_game_data_mutated'; immediate=$true}
        @{name='main absent rawget after tail'; modules=$modules; source=($guard+'string.trim("x"); local p=rawget(_G,"Pad1"); return {entry={en="unexpected"}}'); code='execution_absent_engine_global'; key='Pad1'; immediate=$true}
        @{name='taint belongs to loading caller after nested tail'; modules=[ordered]@{
            $a='require("scripts/testmods/fix15_b"); FIX11_FUNCTION(); local p=rawget(_G,"Pad1"); return {value="a"}'
            $b='COLORS_INITIALIZED="clean"; FIX11_FUNCTION=function() return string.sub("ok",1) end; return {}'
        }; exportScalar=$true; source='require("scripts/testmods/fix15_a"); return {entry={en=COLORS_INITIALIZED}}'; success=$true; value='clean'}
        # The old driver failed during A's load after this tail call; checking
        # only a.value could therefore pass without proving export taint.
        # The paired load-only case distinguishes that premature failure.
        @{name='loading caller taint does not block an unread export'; modules=[ordered]@{
            $a='local b=require("scripts/testmods/fix15_b"); b.tail(); local p=rawget(_G,"Pad1"); return {value="a"}'
            $b='return {tail=function() return string.sub("ok",1) end, value="clean"}'
        }; source='require("scripts/testmods/fix15_a"); return {entry={en="loaded"}}'; success=$true; value='loaded'}
        @{name='loading caller taint blocks its own export'; modules=[ordered]@{
            $a='local b=require("scripts/testmods/fix15_b"); b.tail(); local p=rawget(_G,"Pad1"); return {value="a"}'
            $b='return {tail=function() return string.sub("ok",1) end, value="clean"}'
        }; source='local a=require("scripts/testmods/fix15_a"); return {entry={en=a.value}}'; code='execution_absent_engine_global'; key='Pad1'; immediate=$true}
        @{name='three game tail calls then main require'; modules=[ordered]@{
            $data=$datum
            $a='local b=require("scripts/testmods/fix15_b"); return {run=function() return b.run() end}'
            $b='local c=require("scripts/testmods/fix15_c"); return {run=function() return c.run() end}'
            $c='return {run=function() return string.sub("ok",1) end}'
        }; source='local a=require("scripts/testmods/fix15_a"); a.run(); local S=require("scripts/testmods/fix15_data"); local ok=pcall(table.insert,S.events,1,"x"); if ok then get_mod("unexpected") end; return {entry={en="stopped"}}'; code='execution_game_data_mutated'; immediate=$true}
        @{name='Color list-member tail call then main require'; modules=[ordered]@{
            $data=$datum
            $color='Color={list={"red"}}; Color.red=function() return Color() end; setmetatable(Color,{__call=function() return "ok" end}); return Color'
        }; source='local mod=get_mod("fixture"); if not mod then return end; Color.red(); local S=require("scripts/testmods/fix15_data"); local ok=pcall(table.insert,S.events,1,"x"); if ok then get_mod("unexpected") end; return {entry={en="stopped"}}'; code='execution_game_data_mutated'; immediate=$true}
        @{name='main pcall catches tail chain error'; modules=[ordered]@{
            $data=$datum
            $a='local b=require("scripts/testmods/fix15_b"); return {run=function() return b.run() end}'
            $b='local c=require("scripts/testmods/fix15_c"); return {run=function() return c.run() end}'
            $c='return {run=function() error("chain failure",0) end}'
        }; source='local mod=get_mod("fixture"); if not mod then return end; local a=require("scripts/testmods/fix15_a"); local caught=pcall(a.run); local S=require("scripts/testmods/fix15_data"); local inserted=pcall(table.insert,S.events,1,"x"); if inserted then get_mod("unexpected") end; return {entry={en="stopped"}}'; code='execution_game_error'; key=$a; immediate=$true; observeMutation=$true}
        @{name='game pcall catches tail chain error then main require'; modules=[ordered]@{
            $data=$datum
            $a='local b=require("scripts/testmods/fix15_b"); return {run=function() local ok=pcall(b.run); return ok and "bad" or "caught" end}'
            $b='local c=require("scripts/testmods/fix15_c"); return {run=function() return c.run() end}'
            $c='return {run=function() error("chain failure",0) end}'
        }; source='local a=require("scripts/testmods/fix15_a"); local result=a.run(); local S=require("scripts/testmods/fix15_data"); local ok=pcall(table.insert,S.events,1,result); if ok then get_mod("unexpected") end; return {entry={en="stopped"}}'; code='execution_game_data_mutated'; immediate=$true}
    )
}

# The driver's first violation is sticky, so the ordinary result cannot expose
# the later mutation failure after a caught game error. A host-only diagnostic
# copy logs calls to fail while executing the same packet; no guest capability
# or production driver is changed. Fixture replay records this observation.
function Get-LocalizationFix15FailureTrace([string] $LuaJit, [string] $Driver, [byte[]] $Packet) {
    $original = [IO.File]::ReadAllText($Driver)
    $needle = 'local function fail(code, key)'
    if (-not $original.Contains($needle)) { throw 'Fix15 diagnostic insertion point changed.' }
    $log = '    io.stderr:write("FIX15_FAIL ", tostring(code), ":", tostring(key), "\n")'
    $temporaryDriver = Join-Path ([IO.Path]::GetTempPath()) ('fix15-trace-' + [guid]::NewGuid().ToString('N') + '.lua')
    [IO.File]::WriteAllText($temporaryDriver, $original.Replace($needle, $needle + "`n" + $log), [Text.UTF8Encoding]::new($false))
    try {
        $start = [Diagnostics.ProcessStartInfo]::new()
        $start.FileName = $LuaJit
        $start.UseShellExecute = $false
        $start.CreateNoWindow = $true
        $start.RedirectStandardInput = $true
        $start.RedirectStandardOutput = $true
        $start.RedirectStandardError = $true
        $start.ArgumentList.Add('-E')
        $start.ArgumentList.Add($temporaryDriver)
        $process = [Diagnostics.Process]::Start($start)
        try {
            $stdout = $process.StandardOutput.ReadToEndAsync()
            $stderr = $process.StandardError.ReadToEndAsync()
            $process.StandardInput.BaseStream.Write($Packet, 0, $Packet.Length)
            $process.StandardInput.Close()
            if (-not $process.WaitForExit(30000)) { $process.Kill($true); throw 'Fix15 diagnostic timed out.' }
            if ($process.ExitCode -ne 2 -or $stdout.Result -cnotmatch '"code":"execution_game_error"') {
                throw 'Fix15 diagnostic did not retain the original sticky game error.'
            }
            return $stderr.Result
        } finally { $process.Dispose() }
    } finally { Remove-Item -LiteralPath $temporaryDriver -Force -ErrorAction SilentlyContinue }
}
