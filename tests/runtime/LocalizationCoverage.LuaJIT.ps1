# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
[CmdletBinding()]
param(
    [string] $OldPath,
    [Parameter(Mandatory)][string] $MergedPath,
    [string] $ExpectedLua,
    [string] $LuaJit = $env:SYP700_LUAJIT
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $LuaJit) {
    $command = Get-Command luajit -CommandType Application -ErrorAction SilentlyContinue
    if ($command) { $LuaJit = $command.Source }
}
if (-not $LuaJit -or -not (Test-Path -LiteralPath $LuaJit -PathType Leaf)) {
    throw 'LuaJIT required: set SYP700_LUAJIT to an executable or provide luajit on PATH.'
}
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
    & $LuaJit $harness $(if ($OldPath) { $OldPath } else { '-' }) $MergedPath
    if ($LASTEXITCODE -ne 0) { throw "LuaJIT survival check failed (exit $LASTEXITCODE)." }
}
finally { Remove-Item -LiteralPath $harness -Force -ErrorAction SilentlyContinue }
