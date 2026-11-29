# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
[CmdletBinding()]
param(
    [string] $OldPath,
    [string] $MergedPath,
    [string] $ExpectedLua,
    [string] $LuaJitPath,
    [switch] $SelfTest
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$scripts = Join-Path $PSScriptRoot '../../skills/auto-update-darktide-mod/scripts'
Import-Module (Join-Path $scripts 'LuaLocalizationScanner.psm1') -Force
$module = Get-Module LuaLocalizationScanner
$check = & $module { param($path) Test-LuaJitTool -LuaJitPath $path } $LuaJitPath
if ($check.status -cne 'pass') { throw "$($check.id): $($check.actual) $($check.remediation)" }
if ($SelfTest) {
    $scripts = Join-Path $PSScriptRoot '../../skills/auto-update-darktide-mod/scripts'
    Import-Module (Join-Path $scripts 'LuaLocalizationScanner.psm1') -Force
    Import-Module (Join-Path $scripts 'LocalizationCoverage.psm1') -Force
    $module = Get-Module LuaLocalizationScanner
    $previousInit = $env:LUA_INIT
    $root = Join-Path ([IO.Path]::GetTempPath()) ('syp700-runtime-' + [guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $root
    $count = 0
    try {
        $env:LUA_INIT = 'error("LUA_INIT must not execute during compilation")'
        foreach ($lua in @('error("source must never execute")', 'while true do end', 'os.execute("source must never execute")')) {
            $status = & $module { param($b, $path) Invoke-LuaSyntaxCompiler $b -LuaJitPath $path } ([Text.Encoding]::UTF8.GetBytes($lua)) $LuaJitPath
            if ($status -cne 'valid') { throw "Compile-only driver rejected valid inert source: $status" }
            $count++
        }
        $invalid = @(
            'return {, k={en="K",["zh-tw"]="TW"}}'
            'return {k={en="K",["zh-tw"]="TW"},,}'
            'return {k={en="K",["zh-tw"]="TW",,}}'
            'return {end=1,k={en="K",["zh-tw"]="TW"}}'
            'local true=1; return {k={en="K",["zh-tw"]="TW"}}'
            'return {k={en=f("K",),["zh-tw"]="TW"}}'
            'return {k={en=f("K";"x"),["zh-tw"]="TW"}}'
        )
        $base = 'return {k={en="K",["zh-tw"]="TW"}}'
        foreach ($tail in @('--[[ unfinished','--[==[ unfinished ]=]','[[ unfinished','[==[ unfinished ]]',
            '"unfinished', "'unfinished", '"unfinished\', "`"bad`nline`"", '"\q"', '"\256"', '"\x0G"',
            '"\u{110000}"', '"\u{D800}"', '"\u{FFFFFFFF}"', '[==broken', '1e+', "-- line`r`n--[[ unfinished", "-- line`r--[[ unfinished")) {
            $invalid += $base + ' ' + $tail
        }
        foreach ($lua in $invalid) {
            $doc = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($lua)) -SourceId runtime -SyntaxCompilerForTest $null -LuaJitPath $LuaJitPath
            $proof = Get-LocalizationSourceCoverage $doc
            if ($proof.keyPathsProven -or 'syntax_invalid' -cnotin $proof.blockedReasons) { throw "Invalid Lua obtained coverage: $lua" }
            $count++
        }
        foreach ($name in @('get_mod', 'Localize')) {
            foreach ($prefix in @("local $name=false;", "local unused,$name=nil,false;", "local function f($name) return $name end;",
                "for $name=1,2 do end;", "for unused,$name in pairs({}) do end;")) {
                $lua = $prefix + 'local mod=get_mod("Example");' + $base
                $bytes = [Text.Encoding]::UTF8.GetBytes($lua)
                $status = & $module { param($b, $path) Invoke-LuaSyntaxCompiler $b -LuaJitPath $path } $bytes $LuaJitPath
                if ($status -cne 'valid') { throw "Shadowing fixture must compile: $lua" }
                $proof = Get-LocalizationSourceCoverage (Get-LuaLocalizationDocument -Bytes $bytes -SourceId runtime -SyntaxCompilerForTest $null -LuaJitPath $LuaJitPath)
                if ($proof.keyPathsProven -or "document_prerequisite_shadowed: $name" -cnotin $proof.blockedReasons) { throw "Shadowed prerequisite obtained coverage: $lua" }
                $count++
            }
        }
        $env:LUA_INIT = $null # Runtime harness intentionally executes only trusted fixtures below.
        $valid = @(
            @{ Lua='return {a=1,k={en="K",["zh-tw"]="TW",},}'; Expected=$null }
            @{ Lua='local mod=get_mod("Example"); local Localize=Localize; return {k={en=Localize("loc_x"),["zh-tw"]="TW"}}'; Expected='{k={en="localized:loc_x",["zh-tw"]="TW"}}' }
            @{ Lua='local Localize=Localize; return {keep={en="A".."B",["zh-tw"]="TW"},loc={en=Localize("loc_x")},fmt={en=string.format("%s!","X"),["zh-tw"]=helper("TW")}}'; Expected='{keep={en="AB",["zh-tw"]="TW"},loc={en="localized:loc_x"},fmt={en="X!",["zh-tw"]="TW"}}' }
            @{ Lua='local output={}; local prefixes={"fire","blight"}; for _,prefix in ipairs(prefixes) do output[prefix.."_red"]={en="Red",["zh-tw"]="TW"} end; return output'; Expected='{fire_red={en="Red",["zh-tw"]="TW"},blight_red={en="Red",["zh-tw"]="TW"}}' }
            @{ Lua='local value="TW"; return {keep={en=f(),["zh-tw"]=helper(value)}}'; Expected='{keep={en="fixture",["zh-tw"]="TW"}}' }
        )
        foreach ($key in @(('"zh-\z' + " `t`r`n" + [char]11 + [char]12 + 'tw"'), '"zh-tw"', "[==[`r`nzh-tw]==]", "[==[`n`rzh-tw]==]", ('"zh-\z' + "`rtw`""))) {
            $valid += @{ Lua='return {k={en="K",[ ' + $key + ' ]=[==[TW]==]}} --[==[ note ]] ]=] ]==]'; Expected='{k={en="K",["zh-tw"]="TW"}}' }
        }
        foreach ($case in $valid) {
            $proof = Get-LocalizationSourceCoverage (Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($case.Lua)) -SourceId runtime -SyntaxCompilerForTest $null -LuaJitPath $LuaJitPath)
            if (-not $proof.keyPathsProven) { throw "Valid source blocked: $($proof.blockedReasons -join ';')" }
            if ($case.Expected) {
                $source = Join-Path $root 'valid.lua'
                [IO.File]::WriteAllText($source, $case.Lua)
                & $PSCommandPath -MergedPath $source -ExpectedLua $case.Expected -LuaJitPath $LuaJitPath
            }
            $count++
        }
        # Check the NBSP key with the real VM; it is valid Lua but not zh-tw.
        $nbsp = 'return {k={en="K",["zh-\z' + [char]0xA0 + 'tw"]="TW"}}'
        $source = Join-Path $root 'nbsp.lua'
        [IO.File]::WriteAllText($source, $nbsp)
        & $PSCommandPath -MergedPath $source -ExpectedLua '{k={en="K"}}' -LuaJitPath $LuaJitPath
        $count++

        # Retain the seven-OLD/eight-output runtime acceptance with real production
        # New/Apply/Receipt calls. Only this fresh fixture repository is committed.
        . (Join-Path $PSScriptRoot '../TestSupport.ps1')
        $repo = Join-Path $root 'repository'
        $mod = Join-Path $repo 'mods/Example'
        $run = Join-Path $repo 'runs/review'
        $stage = Join-Path $run 'staging/localization-workset-input/Example'
        $null = New-Item -ItemType Directory -Path $mod, $stage, (Join-Path $run 'review-artifacts') -Force
        $fixtures = Join-Path $PSScriptRoot '../fixtures/localization-coverage'
        $oldPath = Join-Path $fixtures 'LoadoutMonitor.old.lua'
        Copy-Item $oldPath (Join-Path $mod 'Example_localization.lua')
        Copy-Item (Join-Path $fixtures 'LoadoutMonitor.new.lua') (Join-Path $stage 'Example_localization.lua')
        & git -C $repo init --quiet
        & git -C $repo config user.name 'Runtime Fixture'
        & git -C $repo config user.email 'runtime@example.invalid'
        & git -C $repo config core.autocrlf false
        Add-TestTranslationRules $repo
        & git -C $repo add -- mods
        & git -C $repo commit --quiet -m fixture
        if ($LASTEXITCODE) { throw 'Cannot initialize runtime fixture.' }
        $f = @{
            RepositoryRoot=$repo; BaseOid=(& git -C $repo rev-parse HEAD).Trim()
            ModRelativePath='mods/Example'; StagingModPath=$stage; SourceId='runtime'
            OutputPath=(Join-Path $run 'review-artifacts/localization-workset.json')
        }
        $created = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -SyntaxCompilerForTest $null -LuaJitPath $LuaJitPath -PassThru
        if ($created.status -cne 'ready') { throw "Real compiler blocked supported fixture: $($created.reason)" }
        $w = Get-Content $f.OutputPath -Raw | ConvertFrom-Json -AsHashtable
        foreach ($u in $w.units | Where-Object action -CEQ 'AI_REQUIRED') {
            $u.reviewStatus = 'approved'
            $u.suggestedZhTwExpression = '"新選項"'
        }
        $w | ConvertTo-Json -Depth 40 | Set-Content $f.OutputPath -Encoding utf8
        $path = Join-Path $stage 'Example_localization.lua'
        $raw = Join-Path $root 'raw-new.lua'
        Copy-Item $path $raw
        $null = & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -SyntaxCompilerForTest $null -LuaJitPath $LuaJitPath -PassThru
        $retry = & (Join-Path $scripts 'Apply-LocalizationWorkset.ps1') -WorksetPath $f.OutputPath -SyntaxCompilerForTest $null -LuaJitPath $LuaJitPath -PassThru
        if (-not $retry.idempotent) { throw 'Real compiler retry was not idempotent.' }
        $null = & (Join-Path $scripts 'New-LocalizationWorkset.ps1') @f -SyntaxCompilerForTest $null -LuaJitPath $LuaJitPath -PassThru
        $receipt = & (Join-Path $scripts 'Test-LocalizationWorksetReceipt.ps1') -WorksetPath $f.OutputPath -NewPath $raw -MergedPath $path `
            -RepositoryRoot $repo -ExpectedBaseOid $f.BaseOid -ExpectedModRelativePath 'mods/Example' -SyntaxCompilerForTest $null -LuaJitPath $LuaJitPath -PassThru
        if ($receipt.result -cne 'passed') { throw 'Real compiler receipt failed.' }
        & $PSCommandPath -OldPath $oldPath -MergedPath $path -LuaJitPath $LuaJitPath
        $expected = '{title={en="Loadout Monitor",["zh-tw"]="配裝監控"},def_executioner={en="ES",["zh-tw"]="處"},highlight_shout={en="VoC",["zh-tw"]="吼"},new_option={en="New option",["zh-tw"]="新選項"}'
        foreach ($i in 1..4) { $expected += ',player_Feats_order_' + $i + '={en="Slot: ' + $i + '",["zh-tw"]="欄位：' + $i + '"}' }
        $expected += '}'
        & $PSCommandPath -MergedPath $path -ExpectedLua $expected -LuaJitPath $LuaJitPath
        $count++
        "passed LuaJIT standalone syntax/binding/runtime cases: $count"
    }
    finally {
        $env:LUA_INIT = $previousInit
        # root is a fresh, harness-owned directory; never remove caller paths.
        Remove-Item -LiteralPath $root -Recurse -Force
    }
    return
}
if (-not $MergedPath) { throw 'MergedPath or SelfTest is required.' }

$harness = Join-Path ([IO.Path]::GetTempPath()) ('syp700-' + [guid]::NewGuid().ToString('N') + '.lua')
try {
    $program = @'
local function load_main(path)
    local env = {pairs=pairs, ipairs=ipairs, type=type, tostring=tostring, string=string,
        Localize=function(key) return "localized:"..key end,
        get_mod=function() return {} end, helper=function(value) return value end,
        f=function() return "fixture" end, cf=function(value) return value end}
    local chunk = assert(loadfile(path))
    setfenv(chunk, env) -- no io, require, dofile, Mods or extra language files
    return chunk()
end
'@
    if ($ExpectedLua) {
        $program += "`nlocal expected = " + $ExpectedLua + "`n" + @'
local actual = load_main(arg[2])
local count = 0
for key, languages in pairs(expected) do
    assert(type(actual[key]) == "table", "missing key: "..key)
    for _, locale in ipairs({"en", "zh-tw"}) do
        assert(actual[key][locale] == languages[locale], "wrong value: "..key.."/"..locale)
        assert(languages[locale] == nil or type(actual[key][locale]) == "string", "non-string: "..key)
    end
    count = count + 1
end
for key in pairs(actual) do assert(expected[key], "unexpected key: "..key) end
print("verified exact runtime inventory: "..count.." keys")
'@
    }
    else {
        if (-not $OldPath) { throw 'OldPath or ExpectedLua is required.' }
        $program += "`n" + @'
local old, actual = load_main(arg[1]), load_main(arg[2])
local count = 0
for key, languages in pairs(old) do
    if languages["zh-tw"] then
        assert(actual[key] and actual[key]["zh-tw"] == languages["zh-tw"], "OLD zh-tw missing: "..key)
        count = count + 1
    end
end
assert(count == 7, "unexpected OLD inventory")
for i=1,4 do assert(actual["player_Feats_order_"..i]["zh-tw"] == "欄位："..i) end
print("verified "..count.." OLD zh-tw keys")
'@
    }
    $program | Set-Content -LiteralPath $harness -Encoding utf8
    & $LuaJitPath $harness $(if ($OldPath) { $OldPath } else { '-' }) $MergedPath
    if ($LASTEXITCODE -ne 0) { throw "LuaJIT survival check failed (exit $LASTEXITCODE)." }
}
finally { Remove-Item -LiteralPath $harness -Force -ErrorAction SilentlyContinue }
