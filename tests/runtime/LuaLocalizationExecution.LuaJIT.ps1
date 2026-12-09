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
    . (Join-Path $PSScriptRoot '../LocalizationExecutionFixtureSupport.ps1')
    . (Join-Path $PSScriptRoot '../LocalizationFix10Cases.ps1')
    . (Join-Path $PSScriptRoot '../LocalizationFix11Cases.ps1')
    . (Join-Path $PSScriptRoot '../LocalizationFix12Cases.ps1')
    . (Join-Path $PSScriptRoot '../LocalizationFix15Cases.ps1')
    . (Join-Path $PSScriptRoot '../LocalizationFix15bCases.ps1')
    . (Join-Path $PSScriptRoot '../LocalizationFix16Cases.ps1')
    $gameSourceRoot = Join-Path $PSScriptRoot '../fixtures/game-source'
    $gameSourcePin = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../fixtures/game-source-pin.json') -Raw |
        ConvertFrom-Json -AsHashtable
    function Run-GameSourceLua([string] $Source, [string] $Root = $gameSourceRoot,
        [Collections.IDictionary] $Pin = $gameSourcePin) {
        Set-LocalizationExecutionTestContext -Pin $Pin
        Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($Source)) -LuaJitPath $runtime.LuaJitPath -LuaJitReceiptPath $runtime.LuaJitReceiptPath -GameSourceRoot $Root
    }
    $script:syntheticGameSourceRoots = [Collections.Generic.List[string]]::new()
    function New-SyntheticGameSourceRoot([Collections.IDictionary] $Modules) {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('lua-execution-' + [guid]::NewGuid().ToString('N'))
        $null = [IO.Directory]::CreateDirectory($root)
        $script:syntheticGameSourceRoots.Add([IO.Path]::GetFullPath($root))
        $null = Copy-Item -Path (Join-Path $gameSourceRoot '*') -Destination $root -Recurse -Force
        $pin = $gameSourcePin | ConvertTo-Json -Depth 30 -Compress | ConvertFrom-Json -AsHashtable
        foreach ($path in $Modules.Keys) {
            $fullPath = Join-Path $root ([string]$path -replace '/', [IO.Path]::DirectorySeparatorChar)
            $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $fullPath))
            $bytes = [Text.UTF8Encoding]::new($false).GetBytes([string]$Modules[$path])
            [IO.File]::WriteAllBytes($fullPath, $bytes)
            $pin.files[[string]$path] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        }
        [ordered]@{ root=$root; pin=$pin }
    }

    Invoke-RuntimeCase 'InterT743Fix11_Count hook checks each nested game return' {
        $hookTest = Join-Path $PSScriptRoot 'LocalizationHookBoundary.LuaJIT.lua'
        $driver = Join-Path $scripts '../assets/localization-exec-driver.lua'
        $result = & $runtime.LuaJitPath $hookTest $driver 2>&1
        if ($LASTEXITCODE -ne 0) { throw ($result | Out-String) }
        Assert-RuntimeMatch ($result | Out-String) 'crl=a,b,a'
    }

    Invoke-RuntimeCase 'InterT743Fix11_Host actually enforces its process deadline' {
        $slowDriver = Join-Path ([IO.Path]::GetTempPath()) ('deadline-' + [guid]::NewGuid().ToString('N') + '.lua')
        try {
            [IO.File]::WriteAllText($slowDriver, 'while true do end')
            $executionModule = Get-Module LuaLocalizationExecution | Select-Object -First 1
            & $executionModule {
                param($Executable, $Driver)
                $previous = ${function:Get-LuaExecutionProcessTimeoutMilliseconds}
                try {
                    # A short private test deadline exercises the real pipe and
                    # process timeout without making the suite wait 60 seconds.
                    Set-Item -LiteralPath function:script:Get-LuaExecutionProcessTimeoutMilliseconds -Value { 75 }
                    $clock = [Diagnostics.Stopwatch]::StartNew()
                    $failure = $null
                    try { $null = Invoke-ExecutionProcess $Executable $Driver ([byte[]]::new(0)) }
                    catch { $failure = $_.Exception.Message }
                    if ($failure -cne 'execution_budget_exceeded' -or $clock.Elapsed.TotalSeconds -ge 5) {
                        throw "Process deadline was not enforced: $failure after $($clock.Elapsed.TotalSeconds)s."
                    }
                } finally {
                    Set-Item -LiteralPath function:script:Get-LuaExecutionProcessTimeoutMilliseconds -Value $previous
                }
            } $runtime.LuaJitPath $slowDriver
        } finally {
            Remove-Item -LiteralPath $slowDriver -Force -ErrorAction SilentlyContinue
        }
    }

    Invoke-RuntimeCase 'InterT743Fix10F1_Walks main and game closures created with the localization chunk name' {
        $identityTest = Join-Path $PSScriptRoot 'LocalizationTaintIdentity.LuaJIT.lua'
        $driver = Join-Path $scripts '../assets/localization-exec-driver.lua'
        $result = & $runtime.LuaJitPath $identityTest $driver 2>&1
        if ($LASTEXITCODE -ne 0) { throw ($result | Out-String) }
        Assert-RuntimeMatch ($result | Out-String) 'main/game mark/find, wrappers and registered helpers passed'
    }

    Invoke-RuntimeCase 'InterT743Fix13F2_Rejects unregistered chunk sources' {
        $ownerTest = Join-Path $PSScriptRoot 'LocalizationChunkOwner.LuaJIT.lua'
        $driver = Join-Path $scripts '../assets/localization-exec-driver.lua'
        $result = & $runtime.LuaJitPath $ownerTest $driver 2>&1
        if ($LASTEXITCODE -ne 0) { throw ($result | Out-String) }
        Assert-RuntimeMatch ($result | Out-String) 'unregistered rejected, distinct sources and internal identity passed'
    }

    Invoke-RuntimeCase 'InterT743Fix16_Unregistered main frames cannot acquire reader ownership' {
        $test = Join-Path $PSScriptRoot 'LocalizationMainFrameIdentity.LuaJIT.lua'
        $driver = Join-Path $scripts '../assets/localization-exec-driver.lua'
        $result = & $runtime.LuaJitPath $test $driver 2>&1
        if ($LASTEXITCODE -ne 0) { throw ($result | Out-String) }
        Assert-RuntimeMatch ($result | Out-String) 'unregistered identity skipped by reader and hook'
    }

    Invoke-RuntimeCase 'InterT743Fix13F2_Sideload callbacks retain main ownership' {
        $modulePath = 'scripts/testmods/fix13_side.lua'
        $harness = New-SyntheticGameSourceRoot ([ordered]@{ $modulePath='return {run=function(cb) return cb() end}' })
        $side = [Text.Encoding]::UTF8.GetBytes('local m=require("scripts/testmods/fix13_side"); m.run(function() return "bad" end); return {entry={en="ok"}}')
        $binding = @{ path='data/callback'; bytes=$side; sha256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($side)).ToLowerInvariant() }
        $source = [Text.Encoding]::UTF8.GetBytes('local mod=get_mod("m"); if not mod then return end; return mod:io_dofile("data/callback")')
        Set-LocalizationExecutionTestContext -Pin $harness.pin
        $run = Invoke-LuaLocalizationExecution -Bytes $source -Sideloads @($binding) -GameSourceRoot $harness.root @runtime
        Assert-RuntimeBeExactly ($run.succeeded) $false
        Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_game_callback_rejected'
    }

    foreach ($case in @(Get-LocalizationFix16Cases)) {
        Invoke-RuntimeCase ("InterT743Fix16_$($case.name)") {
            $harness = New-SyntheticGameSourceRoot $case.modules
            Set-LocalizationFix12Pin $harness.pin $case
            $run = Run-GameSourceLua $case.source $harness.root $harness.pin
            $success = $case.ContainsKey('success') -and $case.success
            if ($run.succeeded -ne $success) { throw "$($case.name): $($run.blockers | ConvertTo-Json -Compress)" }
            if ($success) { Assert-RuntimeBeExactly ($run.output.units['return/entry'].en) $case.value }
            else {
                Assert-RuntimeBeExactly ($run.blockers[0].code) $case.code
                if ($case.ContainsKey('key')) { Assert-RuntimeBeExactly ($run.blockers[0].key) $case.key }
            }
        }
    }

    foreach ($case in @(Get-LocalizationFix15bCases)) {
        Invoke-RuntimeCase ("InterT743Fix15b_$($case.name)") {
            $harness = New-SyntheticGameSourceRoot $case.modules
            if ($case.ContainsKey('exportScalar') -and $case.exportScalar) { Set-LocalizationFix12Pin $harness.pin $case }
            $run = Run-GameSourceLua $case.source $harness.root $harness.pin
            $success = $case.ContainsKey('success') -and $case.success
            if ($run.succeeded -ne $success) { throw "$($case.name): $($run.blockers | ConvertTo-Json -Compress)" }
            if ($success) { Assert-RuntimeBeExactly ($run.output.units['return/entry'].en) $case.value }
            else {
                Assert-RuntimeBeExactly ($run.blockers[0].code) $case.code
                if ($case.ContainsKey('key')) { Assert-RuntimeBeExactly ($run.blockers[0].key) $case.key }
            }
        }
    }

    foreach ($case in @(Get-LocalizationFix15Cases)) {
        Invoke-RuntimeCase ("InterT743Fix15_$($case.name)") {
            $harness = New-SyntheticGameSourceRoot $case.modules
            Set-LocalizationFix12Pin $harness.pin $case
            $run = Run-GameSourceLua $case.source $harness.root $harness.pin
            $success = $case.ContainsKey('success') -and $case.success
            if ($run.succeeded -ne $success) { throw "$($case.name): $($run.blockers | ConvertTo-Json -Compress)" }
            if ($success) { Assert-RuntimeBeExactly ($run.output.units['return/entry'].en) $case.value }
            else {
                Assert-RuntimeBeExactly ($run.blockers[0].code) $case.code
                if ($case.ContainsKey('key')) { Assert-RuntimeBeExactly ($run.blockers[0].key) $case.key }
            }
        }
    }

    foreach ($case in @(Get-LocalizationFix12Cases)) {
        Invoke-RuntimeCase ("InterT743Fix12_$($case.name)") {
            $harness = New-SyntheticGameSourceRoot $case.modules
            Set-LocalizationFix12Pin $harness.pin $case
            $verify = $case.ContainsKey('verify') -and $case.verify
            Set-LocalizationExecutionTestContext -Pin $harness.pin -VerifyPureCalls:$verify
            $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($case.source)) -GameSourceRoot $harness.root @runtime
            $success = $case.ContainsKey('success') -and $case.success
            if ($run.succeeded -ne $success) { throw "$($case.name): $($run.blockers | ConvertTo-Json -Compress)" }
            if ($success) { Assert-RuntimeBeExactly ($run.output.units['return/entry'].en) $case.value }
            else {
                Assert-RuntimeBeExactly ($run.blockers[0].code) $case.code
                if ($case.ContainsKey('key')) { Assert-RuntimeBeExactly ($run.blockers[0].key) $case.key }
            }
            if ($case.ContainsKey('pureMutations')) { Assert-RuntimeBe ([long]$run.selfTestEvidence.pureMutations) ([long]$case.pureMutations) }
            if ($case.ContainsKey('pureCalls')) { Assert-RuntimeBe ([long]$run.selfTestEvidence.pureCalls) ([long]$case.pureCalls) }
        }
    }

    foreach ($case in @(Get-LocalizationFix11Cases)) {
        Invoke-RuntimeCase ("InterT743Fix11_$($case.name)") {
            $harness = New-SyntheticGameSourceRoot $case.modules
            Set-LocalizationFix11Pin $harness.pin $case
            $verify = $case.ContainsKey('verify') -and $case.verify
            Set-LocalizationExecutionTestContext -Pin $harness.pin -VerifyPureCalls:$verify
            $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($case.source)) -GameSourceRoot $harness.root @runtime
            if ($run.succeeded -ne $case.success) { throw "$($case.name): $($run.blockers | ConvertTo-Json -Compress)" }
            if ($case.success) {
                Assert-RuntimeBeExactly ($run.output.units['return/entry'].en) $case.value
                if ($verify) { Assert-RuntimeBe ($run.output.selfTestEvidence.pureCalls) $case.pureCalls }
            }
            else {
                $code = if ($case.ContainsKey('code')) { $case.code } else { 'execution_absent_engine_global' }
                $key = if ($case.ContainsKey('key')) { $case.key } else { 'Pad1' }
                Assert-RuntimeBeExactly ($run.blockers[0].code) $code
                Assert-RuntimeBeExactly ($run.blockers[0].key) $key
            }
        }
    }

    foreach ($case in @(Get-LocalizationFix10Cases)) {
        Invoke-RuntimeCase ("InterT743Fix10$($case.group)_$($case.name)") {
            $harness = New-SyntheticGameSourceRoot $case.modules
            foreach ($rule in $harness.pin.callTimePureFunctions) {
                if ($case.modules.Contains($rule.file)) { $rule.sha256 = $harness.pin.files[$rule.file] }
            }
            $verify = $case.ContainsKey('verify') -and $case.verify
            Set-LocalizationExecutionTestContext -Pin $harness.pin -VerifyPureCalls:$verify
            $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($case.source)) -GameSourceRoot $harness.root @runtime
            if ($run.succeeded -ne $case.success) { throw "$($case.name): $($run.blockers | ConvertTo-Json -Compress)" }
            if ($case.success) { Assert-RuntimeBeExactly ($run.output.units['return/entry'].en) $case.value }
            else {
                Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_absent_engine_global'
                Assert-RuntimeBeExactly ($run.blockers[0].key) $case.value
            }
        }
    }

    Invoke-RuntimeCase 'InterT743Fix9F6_Rejects a zero-upvalue branch while allowing audited calls' {
        $path = 'scripts/testmods/fix9_branch.lua'
        $code = 'local M={}; if rawget(_G,"Pad1") then M.f=function() return "yes" end else M.f=function() return "no" end end; return M'
        $harness = New-SyntheticGameSourceRoot ([ordered]@{ $path = $code })
        $run = Run-GameSourceLua 'local m=require("scripts/testmods/fix9_branch"); return {entry={en=m.f()}}' $harness.root $harness.pin
        Assert-RuntimeBeExactly ($run.succeeded) $false
        Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_absent_engine_global'
        Assert-RuntimeBeExactly ($run.blockers[0].key) 'Pad1'
        $path = 'scripts/foundation/utilities/string.lua'
        $code = 'local p=rawget(_G,"Pad1"); string.trim=function(s) return s end; string.split=function(s) return {s} end'
        $harness = New-SyntheticGameSourceRoot ([ordered]@{ $path = $code })
        foreach ($entry in $harness.pin.callTimePureFunctions) { if ($entry.file -ceq $path) { $entry.sha256 = $harness.pin.files[$path] } }
        $run = Run-GameSourceLua 'return {entry={en=string.trim("ok")}}' $harness.root $harness.pin
        Assert-RuntimeBeExactly ($run.succeeded) $true
        Assert-RuntimeBeExactly ($run.output.units['return/entry'].en) 'ok'
    }

    Invoke-RuntimeCase 'InterT743Fix9Pure_Does not taint an audited function through internal proxy bookkeeping' {
        $path = 'scripts/foundation/utilities/string.lua'
        $taintedPath = 'scripts/testmods/fix9_pure_taint.lua'
        $modules = [ordered]@{
            $path = 'local sub=string.sub; string.trim=function(s) return sub(s,1) end; string.split=function(s) return {s} end'
            $taintedPath = 'local p=rawget(_G,"Pad1"); return {p and "present" or "absent"}'
        }
        $harness = New-SyntheticGameSourceRoot $modules
        foreach ($entry in $harness.pin.callTimePureFunctions) {
            if ($entry.file -ceq $path) { $entry.sha256 = $harness.pin.files[$path] }
        }
        $prefix = 'local m=require("scripts/testmods/fix9_pure_taint"); '
        Set-LocalizationExecutionTestContext -Pin $harness.pin -VerifyPureCalls
        $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($prefix + 'return {entry={en=string.trim("ok")}}')) -GameSourceRoot $harness.root @runtime
        Assert-RuntimeBeExactly ($run.succeeded) $true
        Assert-RuntimeBe ($run.output.selfTestEvidence.pureCalls) 1
        Assert-RuntimeBe ($run.output.selfTestEvidence.pureMutations) 0
        Assert-RuntimeBe ($run.output.selfTestEvidence.pureTaintedTouches) 0
        Set-LocalizationExecutionTestContext -Pin $harness.pin -VerifyPureCalls
        $blocked = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($prefix + 'return {entry={en=string.trim(m)}}')) -GameSourceRoot $harness.root @runtime
        Assert-RuntimeBeExactly ($blocked.succeeded) $false
        Assert-RuntimeBeExactly ($blocked.blockers[0].code) 'execution_absent_engine_global'
        Assert-RuntimeBeExactly ($blocked.blockers[0].key) 'Pad1'
    }

    Invoke-RuntimeCase 'InterT743Fix9F6_Rejects a shared unlisted function exported by a tainted module' {
        $modules = [ordered]@{
            'scripts/testmods/fix9_alias_clean.lua' = 'return {f=function() return "bypass" end}'
            'scripts/testmods/fix9_alias_tainted.lua' = 'local a=require("scripts/testmods/fix9_alias_clean"); local p=rawget(_G,"Pad1"); return {f=a.f}'
        }
        $harness = New-SyntheticGameSourceRoot $modules
        $source = 'local a=require("scripts/testmods/fix9_alias_clean"); local f=a.f; ' +
            'local b=require("scripts/testmods/fix9_alias_tainted"); assert(f==b.f); return {entry={en="ok"}}'
        $run = Run-GameSourceLua $source $harness.root $harness.pin
        Assert-RuntimeBeExactly ($run.succeeded) $false
        Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_absent_engine_global'
        Assert-RuntimeBeExactly ($run.blockers[0].key) 'Pad1'
        $source = 'local a=require("scripts/testmods/fix9_alias_clean"); local f=a.f; ' +
            'local b=require("scripts/testmods/fix9_alias_tainted"); return {entry={en=f()}}'
        $run = Run-GameSourceLua $source $harness.root $harness.pin
        Assert-RuntimeBeExactly ($run.succeeded) $false
        Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_absent_engine_global'
        Assert-RuntimeBeExactly ($run.blockers[0].key) 'Pad1'
    }

    Invoke-RuntimeCase 'InterT743Fix9F4_Protects module writes' {
        $cases = @(
            @{name='string closure mutation'; path='scripts/foundation/utilities/string.lua'; code='local cache={n=0}; string.split=function(s) cache.n=cache.n+1; return {s,tostring(cache.n)} end'; source='local v=string.split("a"); return {entry={en=v[2]}}'; reason='execution_game_data_mutated'},
            @{name='string closure absent dependency'; path='scripts/foundation/utilities/string.lua'; code='local p=rawget(_G,"Pad1"); string.trim=function(s) return p and "yes" or "no" end'; source='return {entry={en=string.trim("x")}}'; reason='execution_absent_engine_global'},
            @{name='stub write after loading'; path='scripts/foundation/utilities/string.lua'; code='string.split=function(s) Application.warning=function() end; return s end'; source='return {entry={en=string.split("x")}}'; reason='execution_game_data_mutated'},
            @{name='unexported global closure mutation'; path='scripts/foundation/utilities/error.lua'; code='local cache={n=0}; fassert=function(s) cache.n=cache.n+1; return s end'; source='local a=require("scripts/testmods/fix9_global"); return {entry={en=a.run()}}'; reason='execution_game_data_mutated'},
            @{name='stub closure absent dependency'; path='scripts/foundation/utilities/error.lua'; code='local p=rawget(_G,"Pad1"); Application.warning=function() return p and "yes" or "no" end'; source='local a=require("scripts/testmods/fix9_stub"); return {entry={en=a.run()}}'; reason='execution_absent_engine_global'}
        )
        foreach ($case in $cases) {
            $modules = [ordered]@{ $case.path = $case.code }
            if ($case.name -ceq 'unexported global closure mutation') { $modules['scripts/testmods/fix9_global.lua'] = 'return {run=function() return fassert("x") end}' }
            if ($case.name -ceq 'stub closure absent dependency') { $modules['scripts/testmods/fix9_stub.lua'] = 'return {run=function() return Application.warning() end}' }
            $harness = New-SyntheticGameSourceRoot $modules
            $run = Run-GameSourceLua $case.source $harness.root $harness.pin
            if ($run.succeeded -or $run.blockers[0].code -cne $case.reason) {
                throw "$($case.name): $($run.blockers | ConvertTo-Json -Compress)"
            }
        }
    }

    Invoke-RuntimeCase 'InterT743Fix9F5_Rejects a dirty read through a nested listed function' {
        $path = 'scripts/foundation/utilities/color.lua'
        $code = 'local defs={red={255,0,0,255}}; Color={list={"red"}}; ' +
            'Color.red=function(a,as_array) return {a,defs.red[2],0,a} end; ' +
            'Color.dirty_read=function() defs.red[2]=99; local v=Color.red(255,true)[2]; defs.red[2]=0; return tostring(v) end; return Color'
        $harness = New-SyntheticGameSourceRoot ([ordered]@{ $path = $code })
        $harness.pin.callTimePureFunctions[0].sha256 = $harness.pin.files[$path]
        $direct = Run-GameSourceLua 'return {entry={en=tostring(Color.red(255,true)[2])}}' $harness.root $harness.pin
        Assert-RuntimeBeExactly ($direct.succeeded) $true
        $run = Run-GameSourceLua 'return {entry={en=Color.dirty_read()}}' $harness.root $harness.pin
        Assert-RuntimeBeExactly ($run.succeeded) $false
        Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_game_data_mutated'
    }

    # Scenario: Game-owned data is observed or written after its module has loaded.
    # Purpose: Preserve native observations and detect differences at call boundaries.
    Invoke-RuntimeCase 'InterT743F4_Checks game data at call boundaries' {
        $fixturePath = 'scripts/testmods/freeze_fix8.lua'
        $fixtureBytes = [IO.File]::ReadAllBytes((Join-Path $gameSourceRoot $fixturePath))
        $pin = $gameSourcePin | ConvertTo-Json -Depth 30 -Compress | ConvertFrom-Json -AsHashtable
        $pin.files[$fixturePath] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($fixtureBytes)).ToLowerInvariant()
        $observe = Run-GameSourceLua 'local a=require("scripts/testmods/freeze_fix8"); assert(a.observe() == a.before); return {entry={en="ok"}}' $gameSourceRoot $pin
        Assert-RuntimeBeExactly ($observe.succeeded) $true
        $between = Run-GameSourceLua 'local a=require("scripts/testmods/freeze_fix8"); a.set(9); local v=a.state.alpha; assert(a.peek()==v); a.set(1); return {entry={en=tostring(v)}}' $gameSourceRoot $pin
        Assert-RuntimeBeExactly ($between.succeeded) $false
        Assert-RuntimeBeExactly ($between.blockers[0].code) 'execution_game_data_mutated'
        foreach ($method in @('raw_set','raw_set_string','raw_set_global','replace_metatable','change_metatable_persistent','replace_string','replace_global','add_key','peek_after_set','add_remove_with_call')) {
            $source = 'local a=require("scripts/testmods/freeze_fix8"); pcall(a.' + $method + '); return {entry={en="ok"}}'
            $run = Run-GameSourceLua $source $gameSourceRoot $pin
            if ($run.succeeded -or $run.blockers[0].code -cne 'execution_game_data_mutated') {
                throw "$method : $($run.blockers | ConvertTo-Json -Compress)"
            }
        }
        # A before/after snapshot cannot see a same-value write or a change
        # restored entirely inside one call without an observation boundary.
        foreach ($method in @('restore','same_value','new_key','change_metatable')) {
            $run = Run-GameSourceLua ('local a=require("scripts/testmods/freeze_fix8"); a.' + $method + '(); return {entry={en="ok"}}') $gameSourceRoot $pin
            Assert-RuntimeBeExactly ($run.succeeded) $true
        }
        $added = Run-GameSourceLua 'local a=require("scripts/testmods/freeze_fix8"); a.add_key(); a.remove_key(); return {entry={en="ok"}}' $gameSourceRoot $pin
        Assert-RuntimeBeExactly ($added.blockers[0].code) 'execution_game_data_mutated'
        # The inner call is caught and the outer call restores the state. Only
        # the inner return boundary can detect the temporary mutation.
        $returnBoundary = Run-GameSourceLua 'local a=require("scripts/testmods/freeze_fix8"); a.nested_return_restore(); return {entry={en="ok"}}' $gameSourceRoot $pin
        Assert-RuntimeBeExactly ($returnBoundary.succeeded) $false
        Assert-RuntimeBeExactly ($returnBoundary.blockers[0].code) 'execution_game_data_mutated'
        $driverPath = Join-Path $scripts '../assets/localization-exec-driver.lua'
        $driverText = [IO.File]::ReadAllText($driverPath)
        $fixedHook = 'debug.sethook(executionHook, "crl", 10000)'
        if (-not $driverText.Contains($fixedHook)) { throw 'Expected the count and crl hook.' }
        $oldDriver = Join-Path ([IO.Path]::GetTempPath()) ('hook-cr-' + [guid]::NewGuid().ToString('N') + '.lua')
        try {
            [IO.File]::WriteAllText($oldDriver, $driverText.Replace($fixedHook, 'debug.sethook(executionHook, "cr", 10000)'))
            $lua = $runtime.LuaJitPath
            $oldEngine = {
                param($Driver, $InputSha, $Packet, $RunProcess)
                try { & $RunProcess $lua $oldDriver $Packet }
                catch {
                    if ($_.Exception.Message -cnotmatch '^execution_[a-z_]+:') { throw }
                    [ordered]@{ failure=$_.Exception.Message }
                }
            }.GetNewClosure()
            Set-LocalizationExecutionTestContext -Pin $pin -Engine $oldEngine
            $oldRun = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes(
                'local a=require("scripts/testmods/freeze_fix8"); a.nested_return_restore(); return {entry={en="ok"}}')) -GameSourceRoot $gameSourceRoot @runtime
            Assert-RuntimeBeExactly ($oldRun.succeeded) $true
        } finally {
            Remove-Item -LiteralPath $oldDriver -Force -ErrorAction SilentlyContinue
            Set-LocalizationExecutionTestContext -Pin $gameSourcePin
        }
    }

    # Scenario: A 600-element source list drives two calls and a generated row per entry.
    # Purpose: Verify the actual LuaJIT instruction budget, not just fixture replay.
    Invoke-RuntimeCase 'InterT74306_Generates 600 rows within the budget under LuaJIT' {
        $run = Run-GameSourceLua @'
local api = require("scripts/testmods/proxy_suite")
local loc = {}
for i, name in ipairs(api.list) do
    local value = api.make(i)
    loc[name] = { en = api.format_readonly(name, value) }
end
return loc
'@
        if (-not $run.succeeded) { throw ($run.blockers | ConvertTo-Json -Compress) }
        Assert-RuntimeBe (@($run.output.units.Keys).Count) 600
        Assert-RuntimeBe (@($run.output.generatedKeyWrites).Count) 600
        Assert-RuntimeBeExactly ($run.output.units['return/item600'].en) 'item600:600'
    }

    # Scenario: All supported observations of source data go through shared proxies.
    # Purpose: Preserve identity, native iteration order and data-copy isolation at calls.
    Invoke-RuntimeCase 'InterT74307_Observes live game data through stable proxies under LuaJIT' {
        $run = Run-GameSourceLua @'
local api = require("scripts/testmods/proxy_suite")
assert(api.list == api.list and api.list == api.alias and api.list == api.get_list())
assert(type(api.list) == "table" and #api.list == 600)
assert(select(2, "skip", api.list) == api.list)
local first = unpack(api.list, 1, 2)
local second = select(2, unpack(api.list, 1, 2))
assert(first == "item1" and second == "item2")
assert(rawget(api.list, 1) == "item1" and rawget(api.map, "missing") == nil)
assert(table.concat(api.list, ",", 1, 2) == "item1,item2")
local pairs_order = ""
local next_order = ""
local ipairs_count = 0
for k, v in pairs(api.map) do pairs_order = pairs_order .. k .. v .. "," end
local k = next(api.map)
while k ~= nil do next_order = next_order .. k .. api.map[k] .. ","; k = next(api.map, k) end
for i, value in ipairs(api.list) do assert(value == "item" .. i); ipairs_count = i end
assert(pairs_order == api.order() .. ",")
assert(next_order == api.order() .. "," and ipairs_count == #api.list)
return {entry={en="ok"}}
'@
        if (-not $run.succeeded) { throw ($run.blockers | ConvertTo-Json -Compress) }
        Assert-RuntimeBeExactly ($run.output.units['return/entry'].en) 'ok'
    }

    # A game-owned proxy passed to a mutator must not silently lose the write.
    Invoke-RuntimeCase 'InterT743Fix8c_Rejects mutation of game proxy arguments' {
        $run = Run-GameSourceLua 'local api=require("scripts/testmods/proxy_suite"); local value=api.make(7); api.format("x",value); return {entry={en=tostring(value[1])}}'
        Assert-RuntimeBeExactly ($run.succeeded) $false
        Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_game_argument_mutated'
        Assert-RuntimeBeExactly ($run.blockers[0].key) 'scripts/testmods/proxy_suite.lua.format'
    }

    Invoke-RuntimeCase 'InterT743Fix8d_Documents unchanged proxy argument write limitation' {
        $path = 'scripts/testmods/fix8c_arg_writes.lua'
        $harness = New-SyntheticGameSourceRoot ([ordered]@{
            $path = 'local data={value=7}; return {data=data,same=function(t) t.value=t.value end,restore=function(t) local v=t.value; t.value=9; t.value=v end}'
        })
        foreach ($method in @('same','restore')) {
            $source = 'local a=require("scripts/testmods/fix8c_arg_writes"); a.' + $method + '(a.data); return {entry={en=tostring(a.data.value)}}'
            $run = Run-GameSourceLua $source $harness.root $harness.pin
            Assert-RuntimeBeExactly ($run.succeeded) $true
            Assert-RuntimeBeExactly (@($run.blockers).Count) 0
            Assert-RuntimeBeExactly ($run.output.units['return/entry'].en) '7'
        }
    }

    Invoke-RuntimeCase 'InterT743Fix8c_Separates absent-device taint by module' {
        $pin = $gameSourcePin | ConvertTo-Json -Depth 30 -Compress | ConvertFrom-Json -AsHashtable
        foreach ($path in @('scripts/testmods/fix8b_absent.lua', 'scripts/testmods/fix8c_dependent.lua')) {
            $bytes = [IO.File]::ReadAllBytes((Join-Path $gameSourceRoot $path))
            $pin.files[$path] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        }
        foreach ($source in @(
            'require("scripts/testmods/fix8b_absent"); return {entry={en=tostring(Color.red(255,true)[1])}}'
        )) {
            $run = Run-GameSourceLua $source $gameSourceRoot $pin
            if (-not $run.succeeded) { throw ($run.blockers | ConvertTo-Json -Compress) }
        }
        foreach ($source in @(
            'local a=require("scripts/testmods/fix8b_absent"); return {entry={en=a.independent()}}',
            'local a=require("scripts/testmods/fix8b_absent"); return {entry={en=tostring(a.read_device())}}',
            'local a=require("scripts/testmods/fix8c_dependent"); return {entry={en=tostring(a.data.nested.keyboard)}}',
            'local a=require("scripts/testmods/fix8c_dependent"); return {entry={en=tostring(a.read())}}'
        )) {
            $run = Run-GameSourceLua $source $gameSourceRoot $pin
            Assert-RuntimeBeExactly ($run.succeeded) $false
            Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_absent_engine_global'
            Assert-RuntimeBeExactly ($run.blockers[0].key) 'Pad1'
        }
    }

    Invoke-RuntimeCase 'InterT743Fix8c_Pure list hash mismatch invalidates all entries' {
        $harness = New-SyntheticGameSourceRoot ([ordered]@{
            'scripts/foundation/utilities/color.lua' = 'Color={list={"red"}}; Color.red=function(n) if n==1 then Color.list[1]="changed" else Color.list[1]="red" end; return n end; return Color'
        })
        $colorPath = 'scripts/foundation/utilities/color.lua'
        $inputPath = 'scripts/managers/input/input_utils.lua'
        $harness.pin.callTimePureFunctions = @(
            @{ function='Color.<list-member>'; file=$colorPath; sha256=$harness.pin.files[$colorPath] },
            @{ function='InputUtils.apply_color_to_input_text'; file=$inputPath; sha256=$harness.pin.files[$inputPath] }
        )
        $source = 'Color.red(1); local x=Color.list[1]; Color.red(2); return {entry={en=x}}'
        $valid = Run-GameSourceLua $source $harness.root $harness.pin
        Assert-RuntimeBeExactly ($valid.succeeded) $true
        Assert-RuntimeBeExactly ($valid.output.units['return/entry'].en) 'changed'
        Set-LocalizationExecutionTestContext -Pin $harness.pin -VerifyPureCalls
        $verified = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) -GameSourceRoot $harness.root @runtime
        Assert-RuntimeBeExactly ($verified.succeeded) $false
        Assert-RuntimeBeExactly ($verified.blockers[0].code) 'execution_game_data_mutated'
        Assert-RuntimeBeExactly ($verified.selfTestEvidence.pureMutations) 1L
        $harness.pin.callTimePureFunctions[1].sha256 = '0' * 64
        $invalid = Run-GameSourceLua $source $harness.root $harness.pin
        Assert-RuntimeBeExactly ($invalid.succeeded) $false
        Assert-RuntimeBeExactly ($invalid.blockers[0].code) 'execution_game_data_mutated'
    }

    Invoke-RuntimeCase 'InterT743Fix8c_Pure evidence mode rejects tainted upvalues' {
        $path = 'scripts/managers/input/input_utils.lua'
        $harness = New-SyntheticGameSourceRoot ([ordered]@{
            $path = 'local absent=rawget(_G,"Pad1"); local devices={value=absent}; return {apply_color_to_input_text=function(text,color) return devices.value and text or "absent" end}'
        })
        $harness.pin.callTimePureFunctions[1].sha256 = $harness.pin.files[$path]
        $source = 'local a=require("scripts/managers/input/input_utils"); return {entry={en=a.apply_color_to_input_text("x",{})}}'
        $normal = Run-GameSourceLua $source $harness.root $harness.pin
        Assert-RuntimeBeExactly ($normal.succeeded) $true
        Set-LocalizationExecutionTestContext -Pin $harness.pin -VerifyPureCalls
        $verified = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) -GameSourceRoot $harness.root @runtime
        Assert-RuntimeBeExactly ($verified.succeeded) $false
        Assert-RuntimeBeExactly ($verified.blockers[0].code) 'execution_absent_engine_global'
        Assert-RuntimeBeExactly ($verified.blockers[0].key) 'Pad1'
        Assert-RuntimeBeExactly ($verified.selfTestEvidence.pureTaintedTouches) 1L
    }

    Invoke-RuntimeCase 'InterT743Fix8c_Independent string helper survives absent input globals' {
        $path = 'scripts/foundation/utilities/string.lua'
        $harness = New-SyntheticGameSourceRoot ([ordered]@{
            $path = 'local helpers=string; string.trim=function(value) return helpers.sub(value,1) end; return {}'
            'scripts/testmods/fix8b_absent.lua' = 'local value=rawget(_G,"Pad1"); return {devices={value=value}}'
        })
        $run = Run-GameSourceLua 'require("scripts/testmods/fix8b_absent"); return {entry={en=string.trim("safe")}}' $harness.root $harness.pin
        Assert-RuntimeBeExactly ($run.succeeded) $true
        Assert-RuntimeBeExactly ($run.output.units['return/entry'].en) 'safe'
    }

    Invoke-RuntimeCase 'InterT743Fix8c_String pure entries follow pin and evidence mode' {
        foreach ($method in @('split','trim')) {
            $path = 'scripts/foundation/utilities/string.lua'
            $code = 'string.' + $method + '=function(s) if s=="1" then Color.list[1]="changed" else Color.list[1]="red" end; return s end; return {}'
            $harness = New-SyntheticGameSourceRoot ([ordered]@{ $path = $code })
            foreach ($entry in $harness.pin.callTimePureFunctions) {
                if ($entry.file -ceq $path) { $entry.sha256 = $harness.pin.files[$path] }
            }
            $source = 'string.' + $method + '("1"); local x=Color.list[1]; string.' + $method + '("2"); return {entry={en=x}}'
            $normal = Run-GameSourceLua $source $harness.root $harness.pin
            Assert-RuntimeBeExactly ($normal.succeeded) $true
            Set-LocalizationExecutionTestContext -Pin $harness.pin -VerifyPureCalls
            $verified = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) -GameSourceRoot $harness.root @runtime
            Assert-RuntimeBeExactly ($verified.blockers[0].code) 'execution_game_data_mutated'
        }
    }

    Invoke-RuntimeCase 'InterT743Fix8c_Evidence mode checks 600 short-lived pure results' {
        $path = 'scripts/foundation/utilities/color.lua'
        $code = 'Color={list={"red"}}; Color.red=function(alpha,as_array) return {alpha,0,0,alpha} end; for i=1,500 do local n="c"..i; local rgb={i,2,3,4}; Color.list[#Color.list+1]=n; Color[n]=function() return {rgb[1],rgb[2],rgb[3],rgb[4]} end end; return Color'
        $harness = New-SyntheticGameSourceRoot ([ordered]@{ $path = $code })
        $harness.pin.callTimePureFunctions[0].sha256 = $harness.pin.files[$path]
        $source = @'
local input=require("scripts/managers/input/input_utils")
local loc={}
for i=1,600 do
    local color=Color.red(255,true)
    local tokens=string.split("a|b","|")
    local value=string.trim(tokens[1])
    loc["row"..i]={en=input.apply_color_to_input_text(value,color)}
end
return loc
'@
        Set-LocalizationExecutionTestContext -Pin $harness.pin -VerifyPureCalls
        $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) -GameSourceRoot $harness.root @runtime
        if (-not $run.succeeded) { throw ($run.blockers | ConvertTo-Json -Compress) }
        Assert-RuntimeBeExactly ($run.output.selfTestEvidence.pureCalls) 2400
        Assert-RuntimeBeExactly ($run.output.selfTestEvidence.pureMutations) 0
        Assert-RuntimeBeExactly ($run.output.selfTestEvidence.pureTaintedTouches) 0
    }

    Invoke-RuntimeCase 'InterT743Fix8c_Retains live game snapshots and proxy identity' {
        $prefix = 'local api=require("scripts/testmods/proxy_suite"); local p=api.get_hidden(); for i=1,80 do Color.red(255,true) end; '
        $identity = Run-GameSourceLua ($prefix + 'assert(api.get_hidden()==p); return {entry={en="ok"}}')
        Assert-RuntimeBeExactly ($identity.succeeded) $true
        $mutated = Run-GameSourceLua ($prefix + 'p=nil; api.mutate_hidden(); return {entry={en="bad"}}')
        Assert-RuntimeBeExactly ($mutated.blockers[0].code) 'execution_game_data_mutated'
        $hidden = Run-GameSourceLua 'local api=require("scripts/testmods/proxy_suite"); api.mutate_hidden(); local v=api.get_hidden(); return {entry={en=tostring(v.value)}}'
        Assert-RuntimeBeExactly ($hidden.blockers[0].code) 'execution_game_data_mutated'
        $rebound = Run-GameSourceLua 'local api=require("scripts/testmods/proxy_suite"); api.rebind_hidden(); return {entry={en="ok"}}'
        Assert-RuntimeBeExactly ($rebound.blockers[0].code) 'execution_game_data_mutated'
    }

    Invoke-RuntimeCase 'InterT743Fix8c_Retains evidence when execution is blocked' {
        $source = 'local c=Color.red(255,true); return {entry={en=tostring(Pad1)}}'
        Set-LocalizationExecutionTestContext -Pin $gameSourcePin -VerifyPureCalls
        $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) -GameSourceRoot $gameSourceRoot @runtime
        Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_absent_engine_global'
        Assert-RuntimeBeExactly ($run.selfTestEvidence.pureCalls) 1L
        Assert-RuntimeBeExactly ($run.selfTestEvidence.pureMutations) 0L
        Assert-RuntimeBeExactly ($run.selfTestEvidence.pureTaintedTouches) 0L
    }

    Invoke-RuntimeCase 'InterT743Fix8c_Evidence counts nested pure game calls' {
        $colorPath = 'scripts/foundation/utilities/color.lua'
        $modulePath = 'scripts/testmods/fix8c_nested.lua'
        $harness = New-SyntheticGameSourceRoot ([ordered]@{
            $colorPath = 'Color={list={"red"}}; Color.red=function() Color.list[1]="changed"; return "ok" end; return Color'
            $modulePath = 'return {run=function() local value=Color.red(); return value end}'
        })
        $harness.pin.callTimePureFunctions[0].sha256 = $harness.pin.files[$colorPath]
        Set-LocalizationExecutionTestContext -Pin $harness.pin -VerifyPureCalls
        $source = 'local a=require("scripts/testmods/fix8c_nested"); a.run(); return {entry={en="ok"}}'
        $run = Invoke-LuaLocalizationExecution -Bytes ([Text.Encoding]::UTF8.GetBytes($source)) -GameSourceRoot $harness.root @runtime
        Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_game_data_mutated'
        Assert-RuntimeBeExactly ($run.selfTestEvidence.pureCalls) 1L
        Assert-RuntimeBeExactly ($run.selfTestEvidence.pureMutations) 1L
    }

    Invoke-RuntimeCase 'InterT743Fix8c_Rejects rebinding a protected game upvalue' {
        $path = 'scripts/testmods/fix8c_upvalue.lua'
        $harness = New-SyntheticGameSourceRoot ([ordered]@{
            $path = 'local helper=string; return {swap=function() helper={} end}'
        })
        $run = Run-GameSourceLua 'local a=require("scripts/testmods/fix8c_upvalue"); a.swap(); return {entry={en="ok"}}' $harness.root $harness.pin
        Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_game_data_mutated'
    }

    # Scenario: A main chunk attempts direct and library writes, including inside pcall.
    # Purpose: Each attempt is an immediate sticky game-data blocker and grants no rawset capability.
    Invoke-RuntimeCase 'InterT74308_Rejects each proxy mutation under LuaJIT' {
        $cases = @(
            'api.list[1] = "bad"',
            'rawset(api.list, 1, "bad")',
            'table.insert(api.list, "bad")',
            'table.remove(api.list, 1)',
            'table.sort(api.list)',
            'setmetatable(api.list, {})',
            'api.list[setmetatable({}, {__tostring=function() error("trap") end})] = "bad"',
            'pcall(function() api.list[1] = "bad" end)'
        )
        foreach ($case in $cases) {
            $run = Run-GameSourceLua ('local api=require("scripts/testmods/proxy_suite"); ' + $case + '; return {entry={en="ok"}}')
            if ($run.succeeded -or $run.blockers[0].code -cne 'execution_game_data_mutated') {
                throw "$case : $($run.blockers | ConvertTo-Json -Compress)"
            }
        }
        $run = Run-GameSourceLua 'local api=require("scripts/testmods/proxy_suite"); return {entry={en=tostring(getmetatable(api.list))}}'
        Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_unsupported_call'
        Assert-RuntimeBeExactly ($run.blockers[0].key) 'getmetatable'
        $run = Run-GameSourceLua 'rawset({}, "x", 1); return {entry={en="bad"}}'
        Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_unbound_global'
    }

    # Scenario: A proxy, or a table containing one, reaches the localization output.
    # Purpose: Do not serialize game tables or treat them as localization strings.
    Invoke-RuntimeCase 'InterT74309_Rejects proxies in localization output under LuaJIT' {
        foreach ($value in @('api.list', '{nested=api.list}')) {
            $run = Run-GameSourceLua ('local api=require("scripts/testmods/proxy_suite"); return {entry={en=' + $value + '}}')
            Assert-RuntimeBeExactly ($run.succeeded) $false
            Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_unsupported_value'
        }
        $key = Run-GameSourceLua 'local api=require("scripts/testmods/proxy_suite"); local k=next(api.table_key()); return {entry={en=type(k)}}'
        Assert-RuntimeBeExactly ($key.blockers[0].code) 'execution_unsupported_value'
    }

    # Scenario: A game function mutates its own exported table after it was loaded.
    # Purpose: The proxy sees the live change, then the one end check rejects it.
    Invoke-RuntimeCase 'InterT74310_Rejects game-side data changes at end under LuaJIT' {
        $run = Run-GameSourceLua @'
local api=require("scripts/testmods/proxy_suite")
assert(api.state.value == 1)
api.mutate()
assert(api.state.value == 2)
return {entry={en="ok"}}
'@
        Assert-RuntimeBeExactly ($run.succeeded) $false
        Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_game_data_mutated'
        Assert-RuntimeBeExactly ($run.blockers[0].key) 'scripts/testmods/proxy_suite.lua.state.value'
        $equal = Run-GameSourceLua 'local api=require("scripts/testmods/proxy_suite"); api.replace_state(); return {entry={en="ok"}}'
        Assert-RuntimeBeExactly ($equal.blockers[0].code) 'execution_game_data_mutated'
        Assert-RuntimeBeExactly ($equal.blockers[0].key) 'scripts/testmods/proxy_suite.lua.state'
        $global = Run-GameSourceLua 'local api=require("scripts/testmods/proxy_suite"); api.replace_color(); return {entry={en="ok"}}'
        Assert-RuntimeBeExactly ($global.blockers[0].code) 'execution_game_data_mutated'
        Assert-RuntimeBeExactly ($global.blockers[0].key) 'global.Color'
        $returned = Run-GameSourceLua 'local api=require("scripts/testmods/proxy_suite"); local data=api.get_hidden(); assert(data.value == 1); api.mutate_hidden(); assert(data.value == 2); return {entry={en="ok"}}'
        Assert-RuntimeBeExactly ($returned.blockers[0].code) 'execution_game_data_mutated'
        Assert-RuntimeBeExactly ($returned.blockers[0].key) 'scripts/testmods/proxy_suite.lua.value'
    }

    # Scenario: Synthetic game dependencies preload globals and add declared string helpers.
    # Purpose: Exercise hash-verified loading, caching, sandbox visibility, and dependency evidence under LuaJIT.
    Invoke-RuntimeCase 'InterT15_Loads pinned game dependencies under LuaJIT' {
        $source = @'
local InputUtils = require("scripts/managers/input/input_utils")
local again = require("scripts/managers/input/input_utils")
assert(InputUtils.sequence() == 1 and again.sequence() == 2)
local settings = require("scripts/ui/hud/elements/combat_feed/hud_element_combat_feed_settings")
local words = string.split(string.trim(" one|two "), "|")
local first = InputUtils.apply_color_to_input_text(words[1], Color.red(255, true))
local second = again.apply_color_to_input_text(words[2], Color.red(255, true))
return {entry={en=first .. "/" .. second}}
'@
        $run = Run-GameSourceLua $source
        Assert-RuntimeBeExactly ($run.succeeded) $true
        Assert-RuntimeBeExactly ($run.output.units['return/entry'].en) '[1]one/[1]two'
        Assert-RuntimeBeExactly ($run.gameSource.commit) $gameSourcePin.commit
        Assert-RuntimeBe (@($run.gameSource.files).Count) 5
        Assert-RuntimeBeExactly (@($run.gameSource.files | Where-Object path -CEQ 'scripts/managers/input/input_utils.lua').Count) 1
    }

    # Scenario: A pinned module requires an absent path, an undeclared global, or an engine stub.
    # Purpose: Keep every game-source escape fail closed with the verified runtime.
    Invoke-RuntimeCase 'InterT16_Rejects game-source boundary violations under LuaJIT' {
        $cases = @(
            @{ Source='return require("scripts/not/pinned")'; Code='execution_unsupported_require' }
            @{ Source='return require("scripts/testmods/write_global")'; Code='execution_global_write' }
            @{ Source='return require("scripts/testmods/write_string")'; Code='execution_global_write' }
            @{ Source='return require("scripts/testmods/application")'; Code='execution_unsupported_call' }
            @{ Source='return {entry={en=UnexpectedGameGlobal}}'; Code='execution_unbound_global' }
            @{ Source='return {entry={en=Application}}'; Code='execution_unbound_global' }
        )
        foreach ($case in $cases) {
            $run = Run-GameSourceLua $case.Source
            Assert-RuntimeBeExactly ($run.succeeded) $false
            Assert-RuntimeBeExactly ($run.blockers[0].code) $case.Code
        }
        $withoutRoot = Run-GameSourceLua 'return require("scripts/managers/input/input_utils")' $null
        Assert-RuntimeBeExactly ($withoutRoot.succeeded) $false
        Assert-RuntimeBeExactly ($withoutRoot.blockers[0].code) 'execution_game_source_unavailable'
        $withoutExport = Run-GameSourceLua 'return {entry={en=tostring(Color)}}' $null
        Assert-RuntimeBeExactly ($withoutExport.succeeded) $false
        Assert-RuntimeBeExactly ($withoutExport.blockers[0].code) 'execution_game_source_unavailable'
        Assert-RuntimeBeExactly ($withoutExport.blockers[0].key) 'scripts/foundation/utilities/color.lua'
        $unexportedGlobal = Run-GameSourceLua 'return {entry={en=tostring(fassert)}}'
        Assert-RuntimeBeExactly ($unexportedGlobal.succeeded) $false
        Assert-RuntimeBeExactly ($unexportedGlobal.blockers[0].code) 'execution_unbound_global'
        $unexportedString = Run-GameSourceLua 'return {entry={en=tostring(string.pad_right)}}'
        Assert-RuntimeBeExactly ($unexportedString.succeeded) $false
        Assert-RuntimeBeExactly ($unexportedString.blockers[0].code) 'execution_unsupported_call'
        Assert-RuntimeBeExactly ($unexportedString.blockers[0].key) 'string.pad_right'
    }

    # Scenario: Pinned game code uses rawget on the read-only _G view for engine globals.
    # Purpose: Return nil only for pin-declared absent devices and preserve the ordinary whitelist checks.
    Invoke-RuntimeCase 'InterT74305_Restricts rawget on the read-only global view under LuaJIT' {
        $harness = New-SyntheticGameSourceRoot ([ordered]@{
            'scripts/testmods/rawget_absent.lua' = 'return { value = rawget(_G, "Pad1") }'
            'scripts/testmods/rawget_allowed.lua' = 'assert(rawget(_G, "Color") == Color); return { value = true }'
            'scripts/testmods/rawget_unknown.lua' = 'return rawget(_G, "UnknownGlobal")'
            'scripts/testmods/read_unknown.lua' = 'return _G.UnknownGlobal'
            'scripts/testmods/rawget_extra_argument.lua' = 'return rawget(_G, "Pad1", "extra")'
            'scripts/testmods/rawget_non_string_key.lua' = 'return rawget(_G, 1)'
        })
        $absent = Run-GameSourceLua 'local value = require("scripts/testmods/rawget_absent").value; assert(value == nil); return {entry={en="nil"}}' $harness.root $harness.pin
        Assert-RuntimeBeExactly ($absent.succeeded) $false
        Assert-RuntimeBeExactly ($absent.blockers[0].code) 'execution_absent_engine_global'
        Assert-RuntimeBeExactly ($absent.blockers[0].key) 'Pad1'

        $allowed = Run-GameSourceLua 'local value = require("scripts/testmods/rawget_allowed").value; assert(value == true); return {entry={en="allowed"}}' $harness.root $harness.pin
        Assert-RuntimeBeExactly ($allowed.succeeded) $true

        $rawUnknown = Run-GameSourceLua 'return require("scripts/testmods/rawget_unknown")' $harness.root $harness.pin
        $readUnknown = Run-GameSourceLua 'return require("scripts/testmods/read_unknown")' $harness.root $harness.pin
        Assert-RuntimeBeExactly ($rawUnknown.succeeded) $false
        Assert-RuntimeBeExactly ($rawUnknown.blockers[0].code) 'execution_unbound_global'
        Assert-RuntimeBeExactly ($rawUnknown.blockers[0].key) 'UnknownGlobal'
        Assert-RuntimeBeExactly ($readUnknown.blockers[0].code) $rawUnknown.blockers[0].code
        Assert-RuntimeBeExactly ($readUnknown.blockers[0].key) $rawUnknown.blockers[0].key

        $mainAbsent = Run-GameSourceLua 'return rawget(_G, "Pad1")' $harness.root $harness.pin
        Assert-RuntimeBeExactly ($mainAbsent.blockers[0].code) 'execution_absent_engine_global'
        Assert-RuntimeBeExactly ($mainAbsent.blockers[0].key) 'Pad1'

        $unsupportedCases = @(
            @{ name='extra argument'; source='return require("scripts/testmods/rawget_extra_argument")' },
            @{ name='non-string key'; source='return require("scripts/testmods/rawget_non_string_key")' },
            @{ name='other protected value'; source='return rawget(Application, "warning")' }
        )
        foreach ($case in $unsupportedCases) {
            $run = Run-GameSourceLua $case.source $harness.root $harness.pin
            Assert-RuntimeBeExactly ($run.succeeded) $false
            if ($run.blockers[0].code -cne 'execution_unsupported_call' -or $run.blockers[0].key -cne 'rawget') {
                throw "$($case.name): $($run.blockers[0].code):$($run.blockers[0].key)"
            }
            Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_unsupported_call'
            Assert-RuntimeBeExactly ($run.blockers[0].key) 'rawget'
        }
    }

    # Scenario: The main chunk reads the same game table through a global and require, then mutates snapshots.
    # Purpose: Cache one proxy per source and immediately reject alias and library writes.
    Invoke-RuntimeCase 'InterT17_Caches and protects game data snapshots under LuaJIT' {
        $sameSource = @'
local viaRequire = require("scripts/foundation/utilities/color")
return {entry={en=tostring(rawequal(Color, viaRequire))}}
'@
        $cached = Run-GameSourceLua $sameSource
        Assert-RuntimeBeExactly ($cached.succeeded) $true
        Assert-RuntimeBeExactly ($cached.output.units['return/entry'].en) 'true'

        $mutations = @(
            'Color.list[1] = "changed"',
            'table.insert(Color.list, "green")',
            'local alias = Color.list; alias[1] = "changed"',
            'setmetatable(Color, {})',
            'local settings = require("scripts/ui/hud/elements/combat_feed/hud_element_combat_feed_settings"); settings.colors_by_enemy_type.elite[1] = 9',
            'local colors = Color.red(255, true); colors[1] = 0'
        )
        foreach ($mutation in $mutations) {
            $run = Run-GameSourceLua ($mutation + '; return {entry={en="done"}}')
            Assert-RuntimeBeExactly ($run.succeeded) $false
            Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_game_data_mutated'
            if ($mutation -like 'Color.*' -or
                $mutation -like 'table.insert(Color.*' -or $mutation -like 'local alias*') {
                Assert-RuntimeBeExactly ($run.blockers[0].key.StartsWith('global.Color')) $true
            }
        }
        $rawset = Run-GameSourceLua 'rawset(Color.list, 1, "changed"); return {entry={en="done"}}'
        Assert-RuntimeBeExactly ($rawset.succeeded) $false
        Assert-RuntimeBeExactly ($rawset.blockers[0].code) 'execution_game_data_mutated'
    }

    # Scenario: Main-chunk values are passed through an exported game function.
    # Purpose: Copy plain data arguments and reject callbacks or symbolic nodes at the game boundary.
    Invoke-RuntimeCase 'InterT18_Validates game function arguments under LuaJIT' {
        $plain = Run-GameSourceLua 'local api=require("scripts/managers/input/input_utils"); return {entry={en=api.apply_color_to_input_text("plain", {1,2,3})}}'
        Assert-RuntimeBeExactly ($plain.succeeded) $true
        Assert-RuntimeBeExactly ($plain.output.units['return/entry'].en) '[1]plain'

        $cases = @(
            @{ Source='local api=require("scripts/managers/input/input_utils"); return {entry={en=api.apply_color_to_input_text(function() end, {})}}'; Code='execution_game_callback_rejected' }
            @{ Source='local api=require("scripts/managers/input/input_utils"); return {entry={en=api.apply_color_to_input_text({callback=function() end}, {})}}'; Code='execution_game_callback_rejected' }
            @{ Source='local api=require("scripts/managers/input/input_utils"); local values={}; values.self=values; return {entry={en=api.apply_color_to_input_text(values, {})}}'; Code='execution_game_callback_rejected' }
            @{ Source='local api=require("scripts/managers/input/input_utils"); local values=setmetatable({}, {}); return {entry={en=api.apply_color_to_input_text(values, {})}}'; Code='execution_game_callback_rejected' }
            @{ Source='local api=require("scripts/managers/input/input_utils"); return {entry={en=api.apply_color_to_input_text(Localize("loc_value"), {})}}'; Code='execution_symbol_to_game_function' }
            @{ Source='local api=require("scripts/managers/input/input_utils"); return {entry={en=api.apply_color_to_input_text({nested=Localize("loc_value")}, {})}}'; Code='execution_symbol_to_game_function' }
            @{ Source='local api=require("scripts/managers/input/input_utils"); local values={}; values[Localize("loc_value")]=1; return {entry={en=api.apply_color_to_input_text(values, {})}}'; Code='execution_symbol_to_game_function' }
        )
        foreach ($case in $cases) {
            $run = Run-GameSourceLua $case.Source
            Assert-RuntimeBeExactly ($run.succeeded) $false
            Assert-RuntimeBeExactly ($run.blockers[0].code) $case.Code
        }
    }

    # Scenario: A game module raises table-valued errors while loading or from an exported function.
    # Purpose: Replace native error objects with sticky source-path game-error blockers.
    Invoke-RuntimeCase 'InterT74301_Maps game module and function errors to source paths under LuaJIT' {
        $harness = New-SyntheticGameSourceRoot ([ordered]@{
            'scripts/testmods/error_function.lua' = 'local payload = { secret = true }; return function() error(payload, 0) end'
            'scripts/testmods/error_module.lua' = 'local payload = { secret = true }; error(payload, 0)'
        })
        $functionError = Run-GameSourceLua 'local fail = require("scripts/testmods/error_function"); fail(); return {}' $harness.root $harness.pin
        Assert-RuntimeBeExactly ($functionError.succeeded) $false
        Assert-RuntimeBeExactly ($functionError.blockers[0].code) 'execution_game_error'
        Assert-RuntimeBeExactly ($functionError.blockers[0].key) 'scripts/testmods/error_function.lua'
        $moduleError = Run-GameSourceLua 'return require("scripts/testmods/error_module")' $harness.root $harness.pin
        Assert-RuntimeBeExactly ($moduleError.succeeded) $false
        Assert-RuntimeBeExactly ($moduleError.blockers[0].code) 'execution_game_error'
        Assert-RuntimeBeExactly ($moduleError.blockers[0].key) 'scripts/testmods/error_module.lua'
    }

    # Scenario: A synthetic game module tries rawset, mutates a stub, or writes through _G.
    # Purpose: Keep game writes behind the recorder and make stub/environment views unwritable.
    Invoke-RuntimeCase 'InterT74302_Rejects rawset stub and environment writes under LuaJIT' {
        $harness = New-SyntheticGameSourceRoot ([ordered]@{
            'scripts/testmods/rawset_global.lua' = 'rawset(_G, "synthetic", true); return {}'
            'scripts/testmods/write_stub.lua' = 'Application.synthetic = true; return {}'
            'scripts/testmods/write_environment.lua' = '_G.synthetic = true; return {}'
        })
        $cases = @(
            @{ module='rawset_global'; code='execution_unbound_global' }
            @{ module='write_stub'; code='execution_global_write'; key='Application.synthetic' }
            @{ module='write_environment'; code='execution_global_write'; key='_G.synthetic' }
        )
        foreach ($case in $cases) {
            $run = Run-GameSourceLua ('return require("scripts/testmods/' + $case.module + '")') $harness.root $harness.pin
            Assert-RuntimeBeExactly ($run.succeeded) $false
            Assert-RuntimeBeExactly ($run.blockers[0].code) $case.code
            if ($case.ContainsKey('key')) { Assert-RuntimeBeExactly ($run.blockers[0].key) $case.key }
        }
    }

    # Scenario: A pinned module writes a permitted stub function, while every other write remains blocked.
    # Purpose: Permit the formal Application helpers without making stubs or the main environment writable.
    Invoke-RuntimeCase 'InterT74304_Allows only pinned stub member functions under LuaJIT' {
        $harness = New-SyntheticGameSourceRoot ([ordered]@{
            'scripts/testmods/write_stub_function.lua' = 'Application.warning = function() return "recorded" end; return {}'
            'scripts/testmods/call_stub_function.lua' = 'assert(Application.warning() == "recorded"); return {}'
            'scripts/testmods/write_stub_unlisted.lua' = 'Application.synthetic = function() end; return {}'
            'scripts/testmods/write_stub_non_function.lua' = 'Application.warning = true; return {}'
            'scripts/testmods/write_stub_twice.lua' = 'Application.warning = function() end; Application.warning = function() end; return {}'
        })
        $success = Run-GameSourceLua 'require("scripts/testmods/write_stub_function"); require("scripts/testmods/call_stub_function"); return {}' $harness.root $harness.pin
        Assert-RuntimeBeExactly ($success.succeeded) $true

        $cases = @(
            @{ source='require("scripts/testmods/write_stub_unlisted"); return {}'; key='Application.synthetic' }
            @{ source='require("scripts/testmods/write_stub_non_function"); return {}'; key='Application.warning' }
            @{ source='require("scripts/testmods/write_stub_twice"); return {}'; key='Application.warning' }
            @{ source='Application.warning = function() end; return {}'; key='Application.warning' }
        )
        foreach ($case in $cases) {
            $run = Run-GameSourceLua $case.source $harness.root $harness.pin
            Assert-RuntimeBeExactly ($run.succeeded) $false
            Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_global_write'
            Assert-RuntimeBeExactly ($run.blockers[0].key) $case.key
        }
        $mainRead = Run-GameSourceLua 'require("scripts/testmods/write_stub_function"); return {entry={en=Application.warning}}' $harness.root $harness.pin
        Assert-RuntimeBeExactly ($mainRead.succeeded) $false
        Assert-RuntimeBeExactly ($mainRead.blockers[0].code) 'execution_unbound_global'
        Assert-RuntimeBeExactly ($mainRead.blockers[0].key) 'Application.warning'
    }

    # Scenario: A synthetic module creates and observes a localization symbol while active as game code.
    # Purpose: Reject every symbol-node binding before game code can inspect it.
    Invoke-RuntimeCase 'InterT74303_Rejects localization symbols created by game modules under LuaJIT' {
        $harness = New-SyntheticGameSourceRoot ([ordered]@{
            'scripts/testmods/localize_symbol.lua' = 'local localized = Localize("loc_synthetic"); return #localized'
        })
        $run = Run-GameSourceLua 'return require("scripts/testmods/localize_symbol")' $harness.root $harness.pin
        Assert-RuntimeBeExactly ($run.succeeded) $false
        Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_symbol_in_game_module'
        Assert-RuntimeBeExactly ($run.blockers[0].key) 'scripts/testmods/localize_symbol.lua'
    }

    # Scenario: Guest code replaces a game table with equal data or changes it before calling a game function.
    # Purpose: Reject replacement and transient writes at the point of assignment.
    Invoke-RuntimeCase 'InterT74304_Validates nested game snapshot identity under LuaJIT' {
        $replacement = Run-GameSourceLua 'local copy = {}; for key, value in pairs(Color.list) do copy[key] = value end; Color.list = copy; return {entry={en="done"}}'
        Assert-RuntimeBeExactly ($replacement.succeeded) $false
        Assert-RuntimeBeExactly ($replacement.blockers[0].code) 'execution_game_data_mutated'
        Assert-RuntimeBeExactly ($replacement.blockers[0].key) 'global.Color.list'
        $beforeFunction = Run-GameSourceLua 'Color.list[1] = "changed"; Color.red(255, true); Color.list[1] = "red"; return {entry={en="done"}}'
        Assert-RuntimeBeExactly ($beforeFunction.succeeded) $false
        Assert-RuntimeBeExactly ($beforeFunction.blockers[0].code) 'execution_game_data_mutated'
        Assert-RuntimeBeExactly ($beforeFunction.blockers[0].key) 'global.Color.list[1]'
    }

    # Scenario: Guest code reads a Color member that its pinned source does not export.
    # Purpose: Surface a sticky missing-member blocker without invoking source metamethods.
    Invoke-RuntimeCase 'InterT74305_Reports strict missing Color members under LuaJIT' {
        $run = Run-GameSourceLua 'return {entry={en=tostring(Color.no_such_color)}}'
        Assert-RuntimeBeExactly ($run.succeeded) $false
        Assert-RuntimeBeExactly ($run.blockers[0].code) 'execution_game_missing_member'
        Assert-RuntimeBeExactly ($run.blockers[0].key) 'global.Color.no_such_color'
        $harness = New-SyntheticGameSourceRoot ([ordered]@{
            'scripts/foundation/utilities/color.lua' = 'Color=setmetatable({list={"red"}}, {__index=function() return "source metamethod" end}); return Color'
        })
        $missing = Run-GameSourceLua 'return {entry={en=Color.missing}}' $harness.root $harness.pin
        Assert-RuntimeBeExactly ($missing.blockers[0].code) 'execution_game_missing_member'
        Assert-RuntimeBeExactly ($missing.blockers[0].key) 'global.Color.missing'
        $raw = Run-GameSourceLua 'assert(rawget(Color, "missing") == nil); return {entry={en="ok"}}' $harness.root $harness.pin
        Assert-RuntimeBeExactly ($raw.succeeded) $true
    }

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
        $run = Run-Lua 'assert(type(Localize("a"))=="string"); return {}'
        Assert-RuntimeBeExactly ($run.succeeded) $true
        # Symbolic equality is observable only in raw mode; the audit guard (91d0687) stops the run.
        $run = Run-Lua 'assert(Localize("a")==Localize("a") and Localize("a")~=Localize("b")); return {}'
        Assert-RuntimeBeExactly ($run.succeeded) $false
        Assert-RuntimeBeExactly ([string]$run.blockers[0].code) 'execution_symbol_observation_unsupported'
    }

    # Scenario: Language fields contain values that stringify to similar text but have different Lua types.
    # Purpose: Preserve string, number, and boolean types through the driver JSON protocol.
    Invoke-RuntimeCase 'UnitT04_Preserves Lua types in serialized values' {
        $run = Run-Lua 'return {entry={en="1",["zh-tw"]=1},flag={en=true,["zh-tw"]=false}}'
        Assert-RuntimeBeExactly ($run.succeeded) $true
        Assert-RuntimeBeExactly ($run.output.units['return/entry'].en.GetType().FullName) 'System.String'
        Assert-RuntimeBeExactly ($run.output.units['return/entry']['zh-tw'].GetType().FullName) 'System.Double'
        Assert-RuntimeBeExactly ($run.output.units['return/flag'].en.GetType().FullName) 'System.Boolean'
        Assert-RuntimeBeExactly ($run.output.units['return/flag']['zh-tw']) $false
    }

    # Scenario: Compare a temporary rope with a literal string and return the selected branch.
    # Purpose: Capture the native false comparison and count even symbols absent from returned values.
    Invoke-RuntimeCase 'InterT21_Reports cross-type equality and temporary symbolic nodes' {
        $run = Run-Lua 'local label=Localize("loc_dynamic") .. ""; return {entry={en="fixed"}}'
        Assert-RuntimeBeExactly ($run.succeeded) $true
        Assert-RuntimeBeExactly ($run.output.units['return/entry'].en) 'fixed'
        Assert-RuntimeBe ($run.output.symbolCount) 2
        # Cross-type equality on a symbolic value stops the audit run (91d0687) instead of choosing a fallback.
        $run = Run-Lua 'local label=Localize("loc_dynamic") .. ""; return {entry={en=label=="Old runtime" and "match" or "fallback"}}'
        Assert-RuntimeBeExactly ($run.succeeded) $false
        Assert-RuntimeBeExactly ([string]$run.blockers[0].code) 'execution_symbol_observation_unsupported'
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
        # Plain %s string.format is supported since f3ccdee; a width directive still observes the string.
        foreach ($expr in 's:upper()','#s','tostring(s)','string.format("%5s",s)','s+1','s<Localize("b")') {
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
        Assert-RuntimeBeExactly ($result.output.units['return/entry'].en) ([double]2)
        Assert-RuntimeBeExactly ($result.output.units['return/entry'].en.GetType().FullName) 'System.Double'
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

    # Scenario: A symbol is created in the main chunk and a nested sidecar makes an unguarded (chained) equality comparison.
    # Purpose: Inspect loaded sidecars in execution order and report the originally bound source position.
    Invoke-RuntimeCase 'InterT41_Finds observations in loaded nested sidecars' {
        $bindings = @(foreach ($file in @(
            @{ path='data/unused'; source='return 1 ~= 2' }
            @{ path='data/first'; source='return get_mod("m"):io_dofile("data/nested")' }
            @{ path='data/nested'; source='return 1 == 1 == true' }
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
        @{ case='rawset string'; src='rawset(string,"dump",function() end); return {}'; code='^execution_(unbound_global|unsupported_call)$' }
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
$coverageData = $data.Clone()
if ($RegenerateFixtures) {
    $records = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $data.ExecutionFixtureRecords = $records
    $coverageData.ExecutionFixtureRecords = $records
    $inventoryCapture = [ordered]@{}
    $coverageData.ExecutionStringInventoryCapture = $inventoryCapture
    $builtinInventoryCapture = [ordered]@{}
    $coverageData.ExecutionBuiltinInventoryCapture = $builtinInventoryCapture
    $builtinProbeCapture = [ordered]@{}
    $coverageData.ExecutionBuiltinProbeCapture = $builtinProbeCapture
}
$config = New-PesterConfiguration
$config.Run.Container = @(
    New-PesterContainer -Path (Join-Path $PSScriptRoot '../LocalizationCoverage.Tests.ps1') -Data $coverageData
    New-PesterContainer -Path (Join-Path $PSScriptRoot '../LocalizationWorkset.Tests.ps1') -Data $data
)
$config.Run.PassThru = $true
$config.TestRegistry.Enabled = $false
$config.Output.Verbosity = 'Normal'
# SelfTest runs only interpreter-focused cases; regeneration records every fixture-backed input used by these suites.
if (-not $RegenerateFixtures) { $config.Filter.Tag = 'ExecutionRuntime' }
$result = Invoke-Pester -Configuration $config
if ($result.Result -cne 'Passed' -or $result.PassedCount -eq 0 -or $result.SkippedCount -ne 0) {
    throw 'LuaJIT coverage and workset runtime assertions failed.'
}
if ($RegenerateFixtures) {
    if ($records.Count -eq 0) { throw 'Fixture capture produced no execution results.' }
    if ($inventoryCapture.Count -eq 0) { throw 'Fixture capture produced no LuaJIT string inventory.' }
    if ($builtinInventoryCapture.Count -eq 0) { throw 'Fixture capture produced no LuaJIT builtin inventory.' }
    if ($builtinProbeCapture.Count -eq 0) { throw 'Fixture capture produced no LuaJIT builtin host probes.' }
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
    $inventoryPath = Join-Path $PSScriptRoot '../fixtures/localization-execution/string-library-recorded.json'
    $inventoryJson = (ConvertTo-Json -InputObject $inventoryCapture -Depth 8).Replace("`r`n", "`n")
    [IO.File]::WriteAllText($inventoryPath, $inventoryJson + [char]10)
    $builtinInventoryPath = Join-Path $PSScriptRoot '../fixtures/localization-execution/lua-builtins-recorded.json'
    $builtinInventoryJson = (ConvertTo-Json -InputObject $builtinInventoryCapture -Depth 8).Replace("`r`n", "`n")
    [IO.File]::WriteAllText($builtinInventoryPath, $builtinInventoryJson + [char]10)
    $builtinProbePath = Join-Path $PSScriptRoot '../fixtures/localization-execution/lua-builtins-probes-recorded.json'
    $builtinProbeJson = (ConvertTo-Json -InputObject $builtinProbeCapture -Depth 8).Replace("`r`n", "`n")
    [IO.File]::WriteAllText($builtinProbePath, $builtinProbeJson + [char]10)
    Write-Host "Recorded $($records.Count) input/packet results from verified LuaJIT."
}
if ($SelfTest -and $script:syntheticGameSourceRoots) {
    $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    foreach ($root in $script:syntheticGameSourceRoots) {
        $fullRoot = [IO.Path]::GetFullPath($root)
        if ($fullRoot.StartsWith($tempRoot + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase) -and
            [IO.Directory]::Exists($fullRoot)) { Remove-Item -LiteralPath $fullRoot -Recurse -Force }
    }
}
Write-Host "Passed $($passed + $result.PassedCount) LuaJIT cases ($passed driver and $($result.PassedCount) coverage/workset)."
