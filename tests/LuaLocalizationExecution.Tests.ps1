# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
Describe 'Controlled LuaJIT localization execution' {
    BeforeAll {
        Import-Module "$PSScriptRoot/../skills/auto-update-darktide-mod/scripts/LuaLocalizationExecution.psm1" -Force
        $config = Get-Content "$PSScriptRoot/../config/test-environment.json" -Raw | ConvertFrom-Json
        $root = [Environment]::GetEnvironmentVariable($config.toolRoot.environmentOverride)
        if (-not $root) { $root = if ($IsWindows) { $config.toolRoot.windows } else { Join-Path $HOME '.local/share/ai-test-env' } }
        $pin = (Get-Content "$PSScriptRoot/../skills/auto-update-darktide-mod/assets/luajit-pin.json" -Raw | ConvertFrom-Json).luajit
        $name = if ($IsWindows) { 'luajit.exe' } else { 'luajit' }
        $runtime = @{ LuaJitPath = Join-Path $root "luajit/$($pin.commit)/$name"; LuaJitReceiptPath = Join-Path $root 'install-receipt.json' }
        function Run-Lua([string] $Source) {
            Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($Source)) @runtime
        }
    }
    # Scenario: Given source and no receipt, when execution is requested.
    # Purpose: A PATH executable cannot supply execution evidence.
    It 'UnitT10_Requires an integrity receipt' {
        $result = Invoke-LuaLocalizationExecution -Bytes ([byte[]](65))
        $result.blockers[0].code | Should -BeExactly 'execution_unavailable'
        $result.blockers[0].stage | Should -BeExactly 'execution-proof'
    }
    # Scenario: Given independent OLD and NEW fixtures, execute the whitelist bindings.
    # Purpose: Assert sorted reproducible data including global strings and symbolic operands.
    It 'InterT20_Records literal and symbolic sections reproducibly' {
        $bytes = [IO.File]::ReadAllBytes("$PSScriptRoot/fixtures/localization-execution/new.lua")
        $one = Invoke-LuaLocalizationExecution -Bytes $bytes @runtime
        $two = Invoke-LuaLocalizationExecution -Bytes $bytes @runtime
        $one.succeeded | Should -BeTrue
        $one.outputSha256 | Should -BeExactly $two.outputSha256
        $one.output.globalStrings['global/planet'].en | Should -BeExactly Planet
        $one.output.units['return/button'].en['$sym'] | Should -BeExactly '{"kind":"concat","parts":["Go ",{"kind":"call","name":"Localize","args":["loc_near"]}]}'
        $one.output.units['return/extra'].en['$sym'] | Should -Match '"name":"TextUtils\.localize_to_upper","args":\["orbit"\]'
    }
    # Scenario: Guest catches a native operation on a protected object.
    # Purpose: Every protected argument position must set a sticky, named violation.
    It 'UnitT00_Rejects protected operations' {
        foreach ($target in 'string','math','table','get_mod("m")','Localize("id")','require("scripts/utilities/ui/text")') {
            foreach ($call in 'pairs(t)','next(t)','ipairs(t)','rawget(t,"upper")','rawequal({},t)','getmetatable(t)','setmetatable({},t)') {
                $run = Run-Lua "local mod=get_mod('m'); if not mod then return end; local t=$target; pcall(function() return $call end); return {}"
                $run.blockers[0].code | Should -BeExactly execution_unsupported_call
                $run.blockers[0].key | Should -BeExactly ($call.Split('(')[0])
            }
        }
    }
    # Scenario: Guest code branches on the type and equality of independent symbolic calls.
    # Purpose: Match the supported string observations without exposing the internal rope.
    It 'UnitT02_Reports string type and structural equality' {
        $run = Run-Lua 'assert(type(Localize("a"))=="string" and Localize("a")==Localize("a") and Localize("a")~=Localize("b")); return {}'
        $run.succeeded | Should -BeTrue
    }
    # Scenario: Compare a temporary rope with a literal string and return the selected branch.
    # Purpose: Capture the native false comparison and count even symbols absent from returned values.
    It 'InterT21_Reports cross-type equality and temporary symbolic nodes' {
        $run = Run-Lua 'local label=Localize("loc_dynamic") .. ""; return {entry={en=label=="Old runtime" and "match" or "fallback"}}'
        $run.succeeded | Should -BeTrue
        $run.output.units['return/entry'].en | Should -BeExactly fallback
        $run.output.symbolCount | Should -Be 2
    }
    # Scenario: Use a rope as a table key and return the table.
    # Purpose: Serialization must reject the otherwise valid Lua table key.
    It 'InterT22_Rejects a published symbolic table key' {
        $run = Run-Lua 'local t={}; t[Localize("a")]={en="value"}; return t'
        $run.succeeded | Should -BeFalse
        $run.blockers[0].code | Should -BeExactly execution_unsupported_value
    }
    # Scenario: A protected call errors after a symbol is created during argument evaluation or inside the call.
    # Purpose: A caught error must invalidate execution regardless of its source or message.
    It 'InterT23_Rejects a protected error with symbols through <Case>' -ForEach @(
        @{ Case='math'; Call='pcall(math.abs, Localize("loc_numeric"))' }
        @{ Case='gsub'; Call='pcall(string.gsub, "key", "key", { key = Localize("loc_entry") })' }
        @{ Case='comparison'; Call='pcall(function() return Localize("loc_entry") < "x" end)' }
        @{ Case='concat'; Call='pcall(function() return table.concat({Localize("loc_entry")}) end)' }
        @{ Case='guest error'; Call='pcall(function() local value=Localize("loc_entry"); error("x",0) end)' }
    ) {
        $run = Run-Lua "local ok=$Call; return { entry={en=ok and 'word' or 'fallback'} }"
        $run.succeeded | Should -BeFalse
        $run.blockers[0].code | Should -BeExactly execution_unsupported_value
        $run.blockers[0].key | Should -BeExactly pcall_error
    }
    # Scenario: A protected error occurs before any symbols are created.
    # Purpose: Preserve the native return tuple and allow the guest to continue.
    It 'InterT24_Preserves native pcall semantics without symbols' {
        $run = Run-Lua 'assert(not pcall(error,"x",0)); return {entry={en=select(2,pcall(error,"x",0))}}'
        $run.succeeded | Should -BeTrue
        $run.output.symbolCount | Should -Be 0
        $run.output.units['return/entry'].en | Should -BeExactly x
    }
    # Scenario: A chunk guards its own MOD or looks up a name without proof of ownership.
    # Purpose: Only the guarded literal authorizes a stub, matched by Lua byte identity.
    It 'InterT25_Rejects unproven get_mod calls through <Case>' -ForEach @(
        @{ Case='other name'; Prefix='local mod=get_mod("self"); if not mod then return end; '; Name='optional' }
        @{ Case='no guard'; Prefix='local mod=get_mod("self"); '; Name='self' }
        @{ Case='case mismatch'; Prefix='local mod=get_mod("self"); if not mod then return end; '; Name='Self' }
    ) {
        $run = Run-Lua ($Prefix + 'local ok=pcall(get_mod,"' + $Name + '"); return {entry={en=ok and "fallback" or "word"}}')
        $run.succeeded | Should -BeFalse
        $run.blockers[0].code | Should -BeExactly execution_unsupported_call
        $run.blockers[0].key | Should -BeExactly "get_mod:$Name"
    }
    # Scenario: A quoted escape and a plain string identify the same MOD.
    # Purpose: Pass the decoded self name to the driver and accept subsequent self lookups.
    It 'InterT26_Allows the guarded self name' {
        $run = Run-Lua 'local mod=get_mod("\115elf"); if not mod then return end; return {entry={en=get_mod("self") and "word" or "fallback"}}'
        $run.succeeded | Should -BeTrue
        $run.output.units['return/entry'].en | Should -BeExactly word
    }
    # Scenario: A helper replaces the global lookup in an otherwise matching guard.
    # Purpose: A shadowed declaration must not authorize subsequent calls to the real sandbox binding.
    It 'InterT27_Rejects a guard that calls a shadowed get_mod' {
        $run = Run-Lua 'local lookup=get_mod; local get_mod=function() return true end; local mod=get_mod("self"); if not mod then return end; return {entry={en=lookup("self") and "fallback" or "word"}}'
        $run.succeeded | Should -BeFalse
        $run.blockers[0].code | Should -BeExactly execution_unsupported_call
        $run.blockers[0].key | Should -BeExactly 'get_mod:self'
    }
    # Scenario: Guest code uses protected-operation wrappers with tables it created itself.
    # Purpose: The wrappers must preserve native table iteration, raw access, equality, and metatable semantics.
    It 'UnitT03_Preserves native operations for guest tables' {
        $source = 'local mt={}; local t=setmetatable({"first",named="value"},mt); ' +
            'local found=false; for k,v in pairs(t) do if k=="named" and v=="value" then found=true end end; ' +
            'local indexed=false; for i,v in ipairs(t) do indexed=i==1 and v=="first"; break end; ' +
            'assert(next(t)~=nil and rawget(t,"named")=="value" and rawequal(t,t) ' +
            'and getmetatable(t)==mt and found and indexed); return {entry={en="value"}}'
        $run = Run-Lua $source
        $run.succeeded | Should -BeTrue
        $run.output.units['return/entry'].en | Should -BeExactly value
    }
    # Scenario: A guest passes an invalid argument list or receiver to a localization binding.
    # Purpose: Record the exact unsupported call even when the guest catches the error.
    It 'InterT28_Rejects invalid binding calls through <Case>' -ForEach @(
        @{ Case='Localize extra'; Call='Localize("loc_tpl", true)'; Binding='Localize' }
        @{ Case='Localize missing'; Call='Localize()'; Binding='Localize' }
        @{ Case='Localize number'; Call='Localize(42)'; Binding='Localize' }
        @{ Case='upper extra nil'; Call='text.localize_to_upper("loc_x", nil)'; Binding='TextUtils.localize_to_upper' }
        @{ Case='upper wrong type'; Call='text.localize_to_upper({})'; Binding='TextUtils.localize_to_upper' }
        @{ Case='mod localize extra'; Call='mod:localize("fmt", "Old")'; Binding='mod:localize' }
        @{ Case='mod localize wrong type'; Call='mod:localize(false)'; Binding='mod:localize' }
        @{ Case='mod localize receiver'; Call='mod.localize({}, "x")'; Binding='mod:localize' }
        @{ Case='registration extra'; Call='mod:add_global_localize_strings({}, nil)'; Binding='mod:add_global_localize_strings' }
        @{ Case='registration wrong type'; Call='mod:add_global_localize_strings("x")'; Binding='mod:add_global_localize_strings' }
        @{ Case='registration receiver'; Call='mod.add_global_localize_strings({}, {})'; Binding='mod:add_global_localize_strings' }
        @{ Case='side load extra'; Call='mod:io_dofile("data/x", nil)'; Binding='mod:io_dofile' }
        @{ Case='side load wrong type'; Call='mod:io_dofile(42)'; Binding='mod:io_dofile' }
        @{ Case='side load receiver'; Call='mod.io_dofile({}, "data/x")'; Binding='mod:io_dofile' }
        @{ Case='get_mod extra'; Call='get_mod("self", nil)'; Binding='get_mod' }
        @{ Case='get_mod wrong type'; Call='get_mod(false)'; Binding='get_mod' }
        @{ Case='require extra'; Call='require("scripts/utilities/ui/text", nil)'; Binding='require' }
        @{ Case='require wrong type'; Call='require({})'; Binding='require' }
    ) {
        $prefix = 'local mod=get_mod("self"); if not mod then return end; local text=require("scripts/utilities/ui/text"); '
        $run = Run-Lua ($prefix + "pcall(function() return $Call end); return {}")
        $run.succeeded | Should -BeFalse
        $run.blockers[0].code | Should -BeExactly execution_unsupported_call
        $run.blockers[0].key | Should -BeExactly $Binding
    }
    # Scenario: A metatable configures weak values or explicitly defines a false __mode.
    # Purpose: Reject any raw __mode field before garbage collection can change the symbolic result.
    It 'InterT29_Rejects guest __mode set to <Mode>' -ForEach @(
        @{ Mode='"v"' }
        @{ Mode='false' }
    ) {
        $run = Run-Lua ('local t=setmetatable({v=Localize("loc_x")},{__mode=' + $Mode + '}); ' +
            'for i=1,100000 do local tmp={i} end; return {entry={en=t.v or "fallback"}}')
        $run.succeeded | Should -BeFalse
        $run.blockers[0].code | Should -BeExactly execution_unsupported_call
        $run.blockers[0].key | Should -BeExactly 'setmetatable:__mode'
    }
    # Scenario: A guest tries to inspect a symbolic string within pcall.
    # Purpose: An unsupported observation must invalidate the entire proof.
    It 'UnitT01_Rejects symbolic string observations' {
        foreach ($expr in 's:upper()','#s','tostring(s)','string.format("%s",s)','s+1','s<Localize("b")') {
            (Run-Lua "local s=Localize('a'); pcall(function() return $expr end); return {}").blockers[0].code | Should -BeExactly execution_unsupported_value
        }
    }
    # Scenario: Given one restricted operation, execute a fresh chunk.
    # Purpose: Identify the exact boundary even if the source catches the exception.
    It 'UnitT30_Rejects <case>' -ForEach @(
        @{ case='read'; src='return missing'; code='execution_unbound_global' }
        @{ case='write'; src='Localize = 1'; code='execution_global_write' }
        @{ case='os'; src='return os.execute()'; code='execution_unbound_global' }
        @{ case='io'; src='return io.open()'; code='execution_unbound_global' }
        @{ case='dump'; src='return string.dump()'; code='execution_unsupported_call' }
        @{ case='load'; src='return load("return 1")'; code='execution_unbound_global' }
        @{ case='bytecode'; src=([char]27 + 'LJ'); code='execution_bytecode' }
        @{ case='budget'; src='while true do end'; code='execution_budget_exceeded' }
        @{ case='unbound'; src='local mod=get_mod("m"); if not mod then return end; return mod:io_dofile("x")'; code='execution_unbound_sideload' }
        @{ case='require'; src='pcall(require,"x"); return {}'; code='execution_unsupported_require' }
        @{ case='duplicate'; src='return { a={ en="x", en="y" } }'; code='execution_key_collision' }
        @{ case='write twice'; src='local t={}; t.en="x"; t.en="y"; return {a=t}'; code='execution_key_collision' }
        @{ case='registration conflict'; src='local mod=get_mod("fixture"); if not mod then return end; mod:add_global_localize_strings({a={en="A"}}); mod:add_global_localize_strings({a={en="B"}}); return {}'; code='execution_key_collision' }
    ) {
        $result = Run-Lua $src
        $result.succeeded | Should -BeFalse
        $result.blockers[0].code | Should -BeExactly $code
    }
    # Scenario: Given an assembled table, execute it and record its final values.
    # Purpose: Preserve native length, numeric normalization and date-shaped strings.
    It 'UnitT35_Records dynamic writes with native table semantics' {
        $result = Run-Lua 'local a={1,2}; local t={}; t.en=#a; t["zh-tw"]="2026-01-01T00:00:00Z"; return { entry=t }'
        $result.succeeded | Should -BeTrue
        $result.output.units['return/entry'].en | Should -BeExactly '2'
        $result.output.units['return/entry']['zh-tw'] | Should -BeExactly '2026-01-01T00:00:00Z'
    }
    # Scenario: Given a temporary list used to format English, sort and append before returning a literal unit.
    # Purpose: Track collisions on localization data while permitting normal library operations on helper tables.
    It 'UnitT37_Preserves helper table operations' {
        $result = Run-Lua 'local a={"b","a"}; table.sort(a); table.insert(a,"c"); a[1]="A"; return { entry={en=table.concat(a)} }'
        $result.succeeded | Should -BeTrue
        $result.output.units['return/entry'].en | Should -BeExactly 'Abc'
    }
    # Scenario: Given an explicitly hashed sidecar, load its supplied bytes.
    # Purpose: Bind path identity and content without filesystem lookup.
    It 'InterT40_Loads a bound sidecar' {
        $side = [Text.Encoding]::UTF8.GetBytes('return { a={en="bound"} }')
        $binding = @{ path='data/x'; bytes=$side; sha256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($side)).ToLowerInvariant() }
        $source = [Text.Encoding]::UTF8.GetBytes('local mod=get_mod("m"); if not mod then return end; return mod:io_dofile("data/x")')
        $result = Invoke-LuaLocalizationExecution -Bytes $source -Sideloads @($binding) @runtime
        $result.output.units['return/a'].en | Should -BeExactly bound
    }
    # Scenario: A symbol is created in the main chunk and a nested sidecar makes an equality comparison.
    # Purpose: Inspect loaded sidecars in execution order and report the originally bound source position.
    It 'InterT41_Finds observations in loaded nested sidecars' {
        $bindings = @(foreach ($file in @(
            @{ path='data/unused'; source='return 1 ~= 2' }
            @{ path='data/first'; source='return get_mod("m"):io_dofile("data/nested")' }
            @{ path='data/nested'; source='return 1 == 1' }
        )) {
            $bytes = [Text.Encoding]::UTF8.GetBytes($file.source)
            @{ path=$file.path; bytes=$bytes; sha256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant() }
        })
        $source = [Text.Encoding]::UTF8.GetBytes('local mod=get_mod("m"); if not mod then return end; local label=Localize("a"); mod:io_dofile("data/first"); return {}')
        $run = Invoke-LuaLocalizationExecution -Bytes $source -Sideloads $bindings @runtime
        $run.succeeded | Should -BeTrue
        $run.output.symbolCount | Should -Be 1
        $run.symbolObservation | Should -BeExactly '== at data/nested character 9'
    }
    # Scenario: A sidecar declares and guards a different MOD.
    # Purpose: A sidecar inherits the main name and cannot establish its own stub.
    It 'InterT42_Rejects a sidecar guard for another MOD' {
        $side = [Text.Encoding]::UTF8.GetBytes('local mod=get_mod("other"); if not mod then return end; return {}')
        $binding = @{ path='data/x'; bytes=$side; sha256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($side)).ToLowerInvariant() }
        $source = [Text.Encoding]::UTF8.GetBytes('local mod=get_mod("self"); if not mod then return end; return mod:io_dofile("data/x")')
        $run = Invoke-LuaLocalizationExecution -Bytes $source -Sideloads @($binding) @runtime
        $run.succeeded | Should -BeFalse
        $run.blockers[0].code | Should -BeExactly execution_unsupported_call
        $run.blockers[0].key | Should -BeExactly 'get_mod:other'
    }
    # Scenario: Given changed sidecar bytes under an earlier digest, submit the binding.
    # Purpose: Reject content substitution before starting the interpreter.
    It 'UnitT50_Rejects an inconsistent sidecar digest' {
        $binding = @{ path='data/x'; bytes=[Text.Encoding]::UTF8.GetBytes('return {}'); sha256='0' * 64 }
        $result = Invoke-LuaLocalizationExecution -Bytes $binding.bytes -Sideloads @($binding) @runtime
        $result.blockers[0].code | Should -BeExactly execution_invalid_binding
    }
    # Scenario: Given different results from successive process runs, request one proof.
    # Purpose: A single successful run cannot authorize a nondeterministic source.
    It 'UnitT60_Rejects disagreement between process runs' {
        InModuleScope LuaLocalizationExecution {
            Mock Get-LuaJitInstallIntegrity { @{ executable='test'; reason=''; evidence=@{} } }
            Mock Invoke-ExecutionProcess { @{ sha256=[guid]::NewGuid().ToString(); data=@{} } }
            $result = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes('return {}'))
            $result.blockers[0].code | Should -BeExactly execution_nondeterministic
            $result.outputSha256 | Should -BeNullOrEmpty
        }
    }
    # Scenario: Guest code probes unavailable runtime, native, loader, and environment capabilities.
    # Purpose: Every escape attempt must fail with a stable execution blocker, including when guest pcall catches it.
    It 'UnitT70_Rejects sandbox capability <case>' -ForEach @(
        @{ case='_G'; src='return _G'; code='execution_unbound_global' }
        @{ case='debug'; src='return debug'; code='execution_unbound_global' }
        @{ case='getfenv'; src='return getfenv'; code='execution_unbound_global' }
        @{ case='setfenv'; src='return setfenv'; code='execution_unbound_global' }
        @{ case='package'; src='return package'; code='execution_unbound_global' }
        @{ case='package.loaded'; src='return package.loaded'; code='execution_unbound_global' }
        @{ case='coroutine'; src='return coroutine'; code='execution_unbound_global' }
        @{ case='newproxy'; src='return newproxy'; code='execution_unbound_global' }
        @{ case='jit'; src='return jit'; code='execution_unbound_global' }
        @{ case='ffi'; src='return ffi'; code='execution_unbound_global' }
        @{ case='require ffi'; src='return require("ffi")'; code='execution_unsupported_require' }
        @{ case='require os'; src='return require("os")'; code='execution_unsupported_require' }
        @{ case='load'; src='return load("return 1")'; code='execution_unbound_global' }
        @{ case='loadstring'; src='return loadstring("return 1")'; code='execution_unbound_global' }
        @{ case='dofile'; src='return dofile("x")'; code='execution_unbound_global' }
        @{ case='pcall unbound'; src='pcall(function() return sandbox_missing end); return {}'; code='execution_unbound_global' }
    ) {
        $result = Run-Lua $src
        $result.succeeded | Should -BeFalse
        $result.blockers[0].code | Should -BeExactly $code
        (Run-Lua 'return {clean={en="ok"}}').output.units['return/clean'].en | Should -BeExactly ok
    }
    # Scenario: Guest code reaches string metatable and whitelist table mutation paths.
    # Purpose: Shared native tables and metatables must remain unavailable or immutable across later executions.
    It 'UnitT80_Rejects whitelist mutation <case>' -ForEach @(
        @{ case='string index'; src='return getmetatable("").__index'; code='^execution_unsupported_call$' }
        @{ case='string dump through index'; src='return getmetatable("").__index.dump(function() end)'; code='^execution_unsupported_call$' }
        @{ case='string rep rewrite'; src='pcall(function() getmetatable("").__index.rep=nil end); return {clean={en=string.rep("ok",1)}}'; code='^execution_(unsupported_call|unsupported_value)$' }
        @{ case='string metatable index rewrite'; src='getmetatable("").__index={}; return {}'; code='^execution_(unsupported_call|unsupported_value)$' }
        @{ case='setmetatable string'; src='setmetatable("",{}); return {}'; code='^execution_unsupported_call$' }
        @{ case='rawset string'; src='rawset(string,"dump",function() end); return {}'; code='^execution_unbound_global$' }
        @{ case='table insert rewrite'; src='pcall(function() table.insert=nil end); local t={}; table.insert(t,"ok"); return {clean={en=t[1]}}'; code='^execution_global_write$' }
    ) {
        $first = Run-Lua $src
        $second = Run-Lua $src
        $first.succeeded | Should -BeFalse
        $first.blockers[0].code | Should -Match $code
        $second.blockers[0].code | Should -Match $code
        (Run-Lua 'local t={}; table.insert(t,"ok"); return {clean={en=string.rep(t[1],1)}}').output.units['return/clean'].en |
            Should -BeExactly ok
    }
    # Scenario: A bound sidecar attempts environment and whitelist escapes before returning localization data.
    # Purpose: io_dofile must use the same fail-closed sandbox and leave later independent runs clean.
    It 'InterT90_Rejects sandbox escapes in a bound sidecar' {
        $attempts = @(
            'pcall(function() return _G end); return {a={en="x"}}',
            'table.insert=nil; return {a={en="x"}}',
            'return require("ffi")'
        )
        foreach ($attempt in $attempts) {
            $side = [Text.Encoding]::UTF8.GetBytes($attempt)
            $binding = @{ path='data/escape'; bytes=$side; sha256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($side)).ToLowerInvariant() }
            $source = [Text.Encoding]::UTF8.GetBytes('local mod=get_mod("m"); if not mod then return end; return mod:io_dofile("data/escape")')
            $result = Invoke-LuaLocalizationExecution -Bytes $source -Sideloads @($binding) @runtime
            $result.succeeded | Should -BeFalse
            $result.blockers[0].code | Should -Match '^execution_(unbound_global|global_write|unsupported_require)$'
        }
        (Run-Lua 'return {clean={en="ok"}}').output.units['return/clean'].en | Should -BeExactly ok
    }
    # Scenario: One sidecar catches a whitelist mutation failure, then the same driver process executes a clean sidecar.
    # Purpose: The failed mutation must not damage the whitelist used by the second execution or later processes.
    It 'InterT95_Preserves whitelist tables after same-process sidecar failure' {
        $pollute = [Text.Encoding]::UTF8.GetBytes('table.insert=nil; return {}')
        $clean = [Text.Encoding]::UTF8.GetBytes('local t={}; table.insert(t,"ok"); return {clean={en=t[1]}}')
        $bindings = @(
            @{ path='data/pollute'; bytes=$pollute; sha256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($pollute)).ToLowerInvariant() },
            @{ path='data/clean'; bytes=$clean; sha256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($clean)).ToLowerInvariant() }
        )
        $source = [Text.Encoding]::UTF8.GetBytes('local mod=get_mod("m"); if not mod then return end; pcall(function() mod:io_dofile("data/pollute") end); return mod:io_dofile("data/clean")')
        $result = Invoke-LuaLocalizationExecution -Bytes $source -Sideloads $bindings @runtime
        $result.succeeded | Should -BeFalse
        $result.blockers[0].code | Should -BeExactly execution_global_write
        $cleanSource = [Text.Encoding]::UTF8.GetBytes('local mod=get_mod("m"); if not mod then return end; return mod:io_dofile("data/clean")')
        foreach ($attempt in 1..2) {
            (Invoke-LuaLocalizationExecution -Bytes $cleanSource -Sideloads $bindings @runtime).output.units['return/clean'].en |
                Should -BeExactly ok
        }
    }
}
