# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $LuaJitPath,
    [Parameter(Mandatory)][string] $LuaJitReceiptPath,
    [switch] $SelfTest,
    [switch] $RegenerateFixtures
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$scripts = Join-Path $PSScriptRoot '../../skills/auto-update-darktide-mod/scripts'
Import-Module (Join-Path $scripts 'LuaLocalizationScanner.psm1') -Force
$scanner = Get-Module LuaLocalizationScanner
$check = & $scanner {
    param($Path, $Receipt)
    Test-LuaJitTool -LuaJitPath $Path -LuaJitReceiptPath $Receipt
} $LuaJitPath $LuaJitReceiptPath
if ($check.status -cne 'pass') { throw "$($check.id): $($check.actual) $($check.remediation)" }
if (-not $SelfTest -and -not $RegenerateFixtures) { throw 'Specify -SelfTest or -RegenerateFixtures.' }
$runtime = @{ LuaJitPath = $check.executablePath; LuaJitReceiptPath = $LuaJitReceiptPath }

function Run-Lua([string] $Source) {
    Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($Source)) @runtime
}

function Assert-RuntimeBeExactly($Actual, $Expected) {
    $equal = if ($null -eq $Actual -or $null -eq $Expected) {
        $null -eq $Actual -and $null -eq $Expected
    } elseif ($Actual.GetType() -ne $Expected.GetType()) {
        $false
    } elseif ($Actual -is [string]) {
        [string]::Equals($Actual, $Expected, [StringComparison]::Ordinal)
    } else {
        $Actual.Equals($Expected)
    }
    if (-not $equal) {
        $actualType = if ($null -eq $Actual) { 'null' } else { $Actual.GetType().FullName }
        $expectedType = if ($null -eq $Expected) { 'null' } else { $Expected.GetType().FullName }
        throw "Expected <$Expected> ($expectedType), got <$Actual> ($actualType)."
    }
}

function Assert-RuntimeBe($Actual, $Expected) {
    if ($Actual -is [string] -and $Expected -is [string]) {
        if (-not [string]::Equals($Actual, $Expected, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Expected <$Expected> (System.String), got <$Actual> (System.String)."
        }
    } else {
        Assert-RuntimeBeExactly $Actual $Expected
    }
}

function Assert-RuntimeMatch($Actual, $Expected) {
    if ($Actual -isnot [string] -or $Expected -isnot [string] -or
        -not [regex]::IsMatch($Actual, $Expected, [Text.RegularExpressions.RegexOptions]::IgnoreCase)) {
        throw "Expected string <$Actual> to match pattern <$Expected>."
    }
}

function Invoke-RuntimeCase([string] $Name, [scriptblock] $Body) {
    try { & $Body }
    catch { throw "Runtime case '$Name' failed. $($_.Exception.Message)" }
    $script:passed++
}

$passed = 0
if ($SelfTest) {
    Import-Module (Join-Path $scripts 'LuaLocalizationExecution.psm1') -Force

    # Scenario: Given independent OLD and NEW fixtures, execute the whitelist bindings.
    # Purpose: Assert sorted reproducible data including global strings and symbolic operands.
    Invoke-RuntimeCase 'InterT20_Records literal and symbolic sections reproducibly' {
        $bytes = [IO.File]::ReadAllBytes("$PSScriptRoot/../fixtures/localization-execution/new.lua")
        $one = Invoke-LuaLocalizationExecution -Bytes $bytes @runtime
        $two = Invoke-LuaLocalizationExecution -Bytes $bytes @runtime
        Assert-RuntimeBeExactly ($one.succeeded) $true
        Assert-RuntimeBeExactly ($one.outputSha256) $two.outputSha256
        Assert-RuntimeBeExactly ($one.output.globalStrings['global/planet'].en) 'Planet'
        Assert-RuntimeBeExactly ($one.output.units['return/button'].en['$sym']) '{"kind":"concat","parts":["Go ",{"kind":"call","name":"Localize","args":["loc_near"]}]}'
        Assert-RuntimeMatch ($one.output.units['return/extra'].en['$sym']) '"name":"TextUtils\.localize_to_upper","args":\["orbit"\]'
    }

    # Scenario: Guest catches a native operation on a protected object.
    # Purpose: Every protected argument position must set a sticky, named violation.
    Invoke-RuntimeCase 'UnitT00_Rejects protected operations' {
        foreach ($target in 'string','math','table','get_mod("m")','Localize("id")','require("scripts/utilities/ui/text")') {
            foreach ($call in 'pairs(t)','next(t)','ipairs(t)','rawget(t,"upper")','rawequal({},t)','getmetatable(t)','setmetatable({},t)') {
                $run = Run-Lua "local mod=get_mod('m'); if not mod then return end; local t=$target; pcall(function() return $call end); return {}"
                Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_unsupported_call'
                Assert-RuntimeBeExactly ($run.blockers[0].key) ($call.Split('(')[0])
            }
        }
    }

    # Scenario: Guest code branches on the type and equality of independent symbolic calls.
    # Purpose: Match the supported string observations without exposing the internal rope.
    Invoke-RuntimeCase 'UnitT02_Reports string type and structural equality' {
        $run = Run-Lua 'assert(type(Localize("a"))=="string" and Localize("a")==Localize("a") and Localize("a")~=Localize("b")); return {}'
        Assert-RuntimeBeExactly ($run.succeeded) $true
    }

    # Scenario: Compare a temporary rope with a literal string and return the selected branch.
    # Purpose: Capture the native false comparison and count even symbols absent from returned values.
    Invoke-RuntimeCase 'InterT21_Reports cross-type equality and temporary symbolic nodes' {
        $run = Run-Lua 'local label=Localize("loc_dynamic") .. ""; return {entry={en=label=="Old runtime" and "match" or "fallback"}}'
        Assert-RuntimeBeExactly ($run.succeeded) $true
        Assert-RuntimeBeExactly ($run.output.units['return/entry'].en) 'fallback'
        Assert-RuntimeBe ($run.output.symbolCount) 2
    }

    # Scenario: A chunk creates many symbolic nodes that never appear in its returned table.
    # Purpose: Retained temporary nodes count toward the execution budget.
    Invoke-RuntimeCase 'InterT51_Charges temporary symbolic nodes to the budget' {
        $run = Run-Lua 'for i=1,70000 do local label=Localize("loc_limit") end; return {}'
        Assert-RuntimeBeExactly ($run.succeeded) $false
        Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_budget_exceeded'
    }

    # Scenario: Use a rope as a table key and return the table.
    # Purpose: Serialization must reject the otherwise valid Lua table key.
    Invoke-RuntimeCase 'InterT22_Rejects a published symbolic table key' {
        $run = Run-Lua 'local t={}; t[Localize("a")]={en="value"}; return t'
        Assert-RuntimeBeExactly ($run.succeeded) $false
        Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_unsupported_value'
    }

    # Scenario: A protected call errors after a symbol is created during argument evaluation or inside the call.
    # Purpose: A caught error must invalidate execution regardless of its source or message.
    foreach ($testCase in @(
        @{ Case='math'; Call='pcall(math.abs, Localize("loc_numeric"))' }
        @{ Case='gsub'; Call='pcall(string.gsub, "key", "key", { key = Localize("loc_entry") })' }
        @{ Case='comparison'; Call='pcall(function() return Localize("loc_entry") < "x" end)' }
        @{ Case='concat'; Call='pcall(function() return table.concat({Localize("loc_entry")}) end)' }
        @{ Case='guest error'; Call='pcall(function() local value=Localize("loc_entry"); error("x",0) end)' }
    )) {
        Invoke-RuntimeCase "InterT23_Rejects a protected error with symbols through $($testCase.Case)" {
            $Case = $testCase.Case
            $Call = $testCase.Call
            $run = Run-Lua "local ok=$Call; return { entry={en=ok and 'word' or 'fallback'} }"
            Assert-RuntimeBeExactly ($run.succeeded) $false
            Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_unsupported_value'
            Assert-RuntimeBeExactly ($run.blockers[0].key) 'pcall_error'
        }
    }

    # Scenario: A protected error occurs before any symbols are created.
    # Purpose: Preserve the native return tuple and allow the guest to continue.
    Invoke-RuntimeCase 'InterT24_Preserves native pcall semantics without symbols' {
        $run = Run-Lua 'assert(not pcall(error,"x",0)); return {entry={en=select(2,pcall(error,"x",0))}}'
        Assert-RuntimeBeExactly ($run.succeeded) $true
        Assert-RuntimeBe ($run.output.symbolCount) 0
        Assert-RuntimeBeExactly ($run.output.units['return/entry'].en) 'x'
    }

    # Scenario: A chunk guards its own MOD or looks up a name without proof of ownership.
    # Purpose: Only the guarded literal authorizes a stub, matched by Lua byte identity.
    foreach ($testCase in @(
        @{ Case='other name'; Prefix='local mod=get_mod("self"); if not mod then return end; '; Name='optional' }
        @{ Case='no guard'; Prefix='local mod=get_mod("self"); '; Name='self' }
        @{ Case='case mismatch'; Prefix='local mod=get_mod("self"); if not mod then return end; '; Name='Self' }
    )) {
        Invoke-RuntimeCase "InterT25_Rejects unproven get_mod calls through $($testCase.Case)" {
            $Case = $testCase.Case
            $Prefix = $testCase.Prefix
            $Name = $testCase.Name
            $run = Run-Lua ($Prefix + 'local ok=pcall(get_mod,"' + $Name + '"); return {entry={en=ok and "fallback" or "word"}}')
            Assert-RuntimeBeExactly ($run.succeeded) $false
            Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_unsupported_call'
            Assert-RuntimeBeExactly ($run.blockers[0].key) "get_mod:$Name"
        }
    }

    # Scenario: A quoted escape and a plain string identify the same MOD.
    # Purpose: Pass the decoded self name to the driver and accept subsequent self lookups.
    Invoke-RuntimeCase 'InterT26_Allows the guarded self name' {
        $run = Run-Lua 'local mod=get_mod("\115elf"); if not mod then return end; return {entry={en=get_mod("self") and "word" or "fallback"}}'
        Assert-RuntimeBeExactly ($run.succeeded) $true
        Assert-RuntimeBeExactly ($run.output.units['return/entry'].en) 'word'
    }

    # Scenario: A helper replaces the global lookup in an otherwise matching guard.
    # Purpose: A shadowed declaration must not authorize subsequent calls to the real sandbox binding.
    Invoke-RuntimeCase 'InterT27_Rejects a guard that calls a shadowed get_mod' {
        $run = Run-Lua 'local lookup=get_mod; local get_mod=function() return true end; local mod=get_mod("self"); if not mod then return end; return {entry={en=lookup("self") and "fallback" or "word"}}'
        Assert-RuntimeBeExactly ($run.succeeded) $false
        Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_unsupported_call'
        Assert-RuntimeBeExactly ($run.blockers[0].key) 'get_mod:self'
    }

    # Scenario: Guest code uses protected-operation wrappers with tables it created itself.
    # Purpose: The wrappers must preserve native table iteration, raw access, equality, and metatable semantics.
    Invoke-RuntimeCase 'UnitT03_Preserves native operations for guest tables' {
        $source = 'local mt={}; local t=setmetatable({"first",named="value"},mt); ' +
            'local found=false; for k,v in pairs(t) do if k=="named" and v=="value" then found=true end end; ' +
            'local indexed=false; for i,v in ipairs(t) do indexed=i==1 and v=="first"; break end; ' +
            'assert(next(t)~=nil and rawget(t,"named")=="value" and rawequal(t,t) ' +
            'and getmetatable(t)==mt and found and indexed); return {entry={en="value"}}'
        $run = Run-Lua $source
        Assert-RuntimeBeExactly ($run.succeeded) $true
        Assert-RuntimeBeExactly ($run.output.units['return/entry'].en) 'value'
    }

    # Scenario: A guest passes an invalid argument list or receiver to a localization binding.
    # Purpose: Record the exact unsupported call even when the guest catches the error.
    foreach ($testCase in @(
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
    )) {
        Invoke-RuntimeCase "InterT28_Rejects invalid binding calls through $($testCase.Case)" {
            $Case = $testCase.Case
            $Call = $testCase.Call
            $Binding = $testCase.Binding
            $prefix = 'local mod=get_mod("self"); if not mod then return end; local text=require("scripts/utilities/ui/text"); '
            $run = Run-Lua ($prefix + "pcall(function() return $Call end); return {}")
            Assert-RuntimeBeExactly ($run.succeeded) $false
            Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_unsupported_call'
            Assert-RuntimeBeExactly ($run.blockers[0].key) $Binding
        }
    }

    # Scenario: A metatable configures weak values or explicitly defines a false __mode.
    # Purpose: Reject any raw __mode field before garbage collection can change the symbolic result.
    foreach ($testCase in @(
        @{ Mode='"v"' }
        @{ Mode='false' }
    )) {
        Invoke-RuntimeCase "InterT29_Rejects guest __mode set to $($testCase.Mode)" {
            $Mode = $testCase.Mode
            $run = Run-Lua ('local t=setmetatable({v=Localize("loc_x")},{__mode=' + $Mode + '}); ' +
                'for i=1,100000 do local tmp={i} end; return {entry={en=t.v or "fallback"}}')
            Assert-RuntimeBeExactly ($run.succeeded) $false
            Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_unsupported_call'
            Assert-RuntimeBeExactly ($run.blockers[0].key) 'setmetatable:__mode'
        }
    }

    # Scenario: A guest tries to inspect a symbolic string within pcall.
    # Purpose: An unsupported observation must invalidate the entire proof.
    Invoke-RuntimeCase 'UnitT01_Rejects symbolic string observations' {
        foreach ($expr in 's:upper()','#s','tostring(s)','string.format("%s",s)','s+1','s<Localize("b")') {
            Assert-RuntimeBeExactly ((Run-Lua "local s=Localize('a'); pcall(function() return $expr end); return {}").blockers[0].code) 'execution_unsupported_value'
        }
    }

    # Scenario: Given one restricted operation, execute a fresh chunk.
    # Purpose: Identify the exact boundary even if the source catches the exception.
    foreach ($testCase in @(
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
    )) {
        Invoke-RuntimeCase "UnitT30_Rejects $($testCase.case)" {
            $case = $testCase.case
            $src = $testCase.src
            $code = $testCase.code
            $result = Run-Lua $src
            Assert-RuntimeBeExactly ($result.succeeded) $false
            Assert-RuntimeBeExactly ($result.blockers[0].code) $code
        }
    }

    # Scenario: Given an assembled table, execute it and record its final values.
    # Purpose: Preserve native length, numeric normalization and date-shaped strings.
    Invoke-RuntimeCase 'UnitT35_Records dynamic writes with native table semantics' {
        $result = Run-Lua 'local a={1,2}; local t={}; t.en=#a; t["zh-tw"]="2026-01-01T00:00:00Z"; return { entry=t }'
        Assert-RuntimeBeExactly ($result.succeeded) $true
        Assert-RuntimeBeExactly ($result.output.units['return/entry'].en) '2'
        Assert-RuntimeBeExactly ($result.output.units['return/entry']['zh-tw']) '2026-01-01T00:00:00Z'
    }

    # Scenario: Given a temporary list used to format English, sort and append before returning a literal unit.
    # Purpose: Track collisions on localization data while permitting normal library operations on helper tables.
    Invoke-RuntimeCase 'UnitT37_Preserves helper table operations' {
        $result = Run-Lua 'local a={"b","a"}; table.sort(a); table.insert(a,"c"); a[1]="A"; return { entry={en=table.concat(a)} }'
        Assert-RuntimeBeExactly ($result.succeeded) $true
        Assert-RuntimeBeExactly ($result.output.units['return/entry'].en) 'Abc'
    }

    # Scenario: Given an explicitly hashed sidecar, load its supplied bytes.
    # Purpose: Bind path identity and content without filesystem lookup.
    Invoke-RuntimeCase 'InterT40_Loads a bound sidecar' {
        $side = [Text.Encoding]::UTF8.GetBytes('return { a={en="bound"} }')
        $binding = @{ path='data/x'; bytes=$side; sha256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($side)).ToLowerInvariant() }
        $source = [Text.Encoding]::UTF8.GetBytes('local mod=get_mod("m"); if not mod then return end; return mod:io_dofile("data/x")')
        $result = Invoke-LuaLocalizationExecution -Bytes $source -Sideloads @($binding) @runtime
        Assert-RuntimeBeExactly ($result.output.units['return/a'].en) 'bound'
    }

    # Scenario: A symbol is created in the main chunk and a nested sidecar makes an equality comparison.
    # Purpose: Inspect loaded sidecars in execution order and report the originally bound source position.
    Invoke-RuntimeCase 'InterT41_Finds observations in loaded nested sidecars' {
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
        Assert-RuntimeBeExactly ($run.succeeded) $true
        Assert-RuntimeBe ($run.output.symbolCount) 1
        Assert-RuntimeBeExactly ($run.symbolObservation) '== at data/nested character 9'
    }

    # Scenario: A sidecar declares and guards a different MOD.
    # Purpose: A sidecar inherits the main name and cannot establish its own stub.
    Invoke-RuntimeCase 'InterT42_Rejects a sidecar guard for another MOD' {
        $side = [Text.Encoding]::UTF8.GetBytes('local mod=get_mod("other"); if not mod then return end; return {}')
        $binding = @{ path='data/x'; bytes=$side; sha256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($side)).ToLowerInvariant() }
        $source = [Text.Encoding]::UTF8.GetBytes('local mod=get_mod("self"); if not mod then return end; return mod:io_dofile("data/x")')
        $run = Invoke-LuaLocalizationExecution -Bytes $source -Sideloads @($binding) @runtime
        Assert-RuntimeBeExactly ($run.succeeded) $false
        Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_unsupported_call'
        Assert-RuntimeBeExactly ($run.blockers[0].key) 'get_mod:other'
    }

    # Scenario: Guest code probes unavailable runtime, native, loader, and environment capabilities.
    # Purpose: Every escape attempt must fail with a stable execution blocker, including when guest pcall catches it.
    foreach ($testCase in @(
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
    )) {
        Invoke-RuntimeCase "UnitT70_Rejects sandbox capability $($testCase.case)" {
            $case = $testCase.case
            $src = $testCase.src
            $code = $testCase.code
            $result = Run-Lua $src
            Assert-RuntimeBeExactly ($result.succeeded) $false
            Assert-RuntimeBeExactly ($result.blockers[0].code) $code
            Assert-RuntimeBeExactly ((Run-Lua 'return {clean={en="ok"}}').output.units['return/clean'].en) 'ok'
        }
    }

    # Scenario: Guest code reaches string metatable and whitelist table mutation paths.
    # Purpose: Shared native tables and metatables must remain unavailable or immutable across later executions.
    foreach ($testCase in @(
        @{ case='string index'; src='return getmetatable("").__index'; code='^execution_unsupported_call$' }
        @{ case='string dump through index'; src='return getmetatable("").__index.dump(function() end)'; code='^execution_unsupported_call$' }
        @{ case='string rep rewrite'; src='pcall(function() getmetatable("").__index.rep=nil end); return {clean={en=string.rep("ok",1)}}'; code='^execution_(unsupported_call|unsupported_value)$' }
        @{ case='string metatable index rewrite'; src='getmetatable("").__index={}; return {}'; code='^execution_(unsupported_call|unsupported_value)$' }
        @{ case='setmetatable string'; src='setmetatable("",{}); return {}'; code='^execution_unsupported_call$' }
        @{ case='rawset string'; src='rawset(string,"dump",function() end); return {}'; code='^execution_unbound_global$' }
        @{ case='table insert rewrite'; src='pcall(function() table.insert=nil end); local t={}; table.insert(t,"ok"); return {clean={en=t[1]}}'; code='^execution_global_write$' }
    )) {
        Invoke-RuntimeCase "UnitT80_Rejects whitelist mutation $($testCase.case)" {
            $case = $testCase.case
            $src = $testCase.src
            $code = $testCase.code
            $first = Run-Lua $src
            $second = Run-Lua $src
            Assert-RuntimeBeExactly ($first.succeeded) $false
            Assert-RuntimeMatch ($first.blockers[0].code) $code
            Assert-RuntimeMatch ($second.blockers[0].code) $code
            Assert-RuntimeBeExactly ((Run-Lua 'local t={}; table.insert(t,"ok"); return {clean={en=string.rep(t[1],1)}}').output.units['return/clean'].en) 'ok'
        }
    }

    # Scenario: A bound sidecar attempts environment and whitelist escapes before returning localization data.
    # Purpose: io_dofile must use the same fail-closed sandbox and leave later independent runs clean.
    Invoke-RuntimeCase 'InterT90_Rejects sandbox escapes in a bound sidecar' {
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
            Assert-RuntimeBeExactly ($result.succeeded) $false
            Assert-RuntimeMatch ($result.blockers[0].code) '^execution_(unbound_global|global_write|unsupported_require)$'
        }
        Assert-RuntimeBeExactly ((Run-Lua 'return {clean={en="ok"}}').output.units['return/clean'].en) 'ok'
    }

    # Scenario: One sidecar catches a whitelist mutation failure, then the same driver process executes a clean sidecar.
    # Purpose: The failed mutation must not damage the whitelist used by the second execution or later processes.
    Invoke-RuntimeCase 'InterT95_Preserves whitelist tables after same-process sidecar failure' {
        $pollute = [Text.Encoding]::UTF8.GetBytes('table.insert=nil; return {}')
        $clean = [Text.Encoding]::UTF8.GetBytes('local t={}; table.insert(t,"ok"); return {clean={en=t[1]}}')
        $bindings = @(
            @{ path='data/pollute'; bytes=$pollute; sha256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($pollute)).ToLowerInvariant() },
            @{ path='data/clean'; bytes=$clean; sha256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($clean)).ToLowerInvariant() }
        )
        $source = [Text.Encoding]::UTF8.GetBytes('local mod=get_mod("m"); if not mod then return end; pcall(function() mod:io_dofile("data/pollute") end); return mod:io_dofile("data/clean")')
        $result = Invoke-LuaLocalizationExecution -Bytes $source -Sideloads $bindings @runtime
        Assert-RuntimeBeExactly ($result.succeeded) $false
        Assert-RuntimeBeExactly ($result.blockers[0].code) 'execution_global_write'
        $cleanSource = [Text.Encoding]::UTF8.GetBytes('local mod=get_mod("m"); if not mod then return end; return mod:io_dofile("data/clean")')
        foreach ($attempt in 1..2) {
            Assert-RuntimeBeExactly ((Invoke-LuaLocalizationExecution -Bytes $cleanSource -Sideloads $bindings @runtime).output.units['return/clean'].en) 'ok'
        }
    }
}

# Run the same coverage and workset assertions against the verified interpreter.
# Fixture recording uses their actual OLD, NEW, and OUTPUT byte sequences.
$previousModulePath = $env:PSModulePath
try {
    if (-not (Get-Module -ListAvailable Pester | Where-Object Version -GE ([version]'6.2.0'))) {
        $moduleRoot = Join-Path (Split-Path -Parent $LuaJitReceiptPath) 'modules'
        $env:PSModulePath = $moduleRoot + [IO.Path]::PathSeparator + $previousModulePath
    }
    Import-Module Pester -MinimumVersion 6.2.0
} finally {
    $env:PSModulePath = $previousModulePath
}
$data = @{ ExecutionTestRuntime = $runtime }
if ($RegenerateFixtures) {
    $records = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $data.ExecutionFixtureRecords = $records
}
$config = New-PesterConfiguration
$config.Run.Container = @(
    New-PesterContainer -Path (Join-Path $PSScriptRoot '../LocalizationCoverage.Tests.ps1') -Data $data
    New-PesterContainer -Path (Join-Path $PSScriptRoot '../LocalizationWorkset.Tests.ps1') -Data $data
)
$config.Filter.Tag = 'ExecutionRuntime'
$config.Run.PassThru = $true
$config.TestRegistry.Enabled = $false
$config.Output.Verbosity = 'Normal'
$result = Invoke-Pester -Configuration $config
if ($result.Result -cne 'Passed' -or $result.PassedCount -eq 0 -or $result.SkippedCount -ne 0) {
    throw 'LuaJIT coverage and workset runtime assertions failed.'
}
if ($RegenerateFixtures) {
    if ($records.Count -eq 0) { throw 'Fixture capture produced no execution results.' }
    $driver = Join-Path $scripts '../assets/localization-exec-driver.lua'
    $fixture = [ordered]@{
        schemaVersion = 1
        driverSha256 = (Get-FileHash -LiteralPath $driver -Algorithm SHA256).Hash.ToLowerInvariant()
        results = [ordered]@{}
    }
    foreach ($key in ($records.Keys | Sort-Object -CaseSensitive)) { $fixture.results[$key] = $records[$key] }
    $fixturePath = Join-Path $PSScriptRoot '../fixtures/localization-execution/driver-results.json'
    $json = ($fixture | ConvertTo-Json -Depth 40).Replace("`r`n", "`n")
    [IO.File]::WriteAllText($fixturePath, $json + [char]10)
    Write-Host "Recorded $($records.Count) input/packet results from verified LuaJIT."
}
Write-Host "Passed $($passed + $result.PassedCount) LuaJIT cases ($passed driver and $($result.PassedCount) coverage/workset)."
