# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $OldPath,
    [Parameter(Mandatory)][string] $MergedPath,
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
    @'
local function load_main(path)
    local env = {pairs=pairs, type=type, tostring=tostring, string=string}
    local chunk = assert(loadfile(path))
    setfenv(chunk, env) -- no io, require, dofile, Mods or extra language files
    return chunk()
end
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
'@ | Set-Content -LiteralPath $harness -Encoding utf8
    & $LuaJit $harness $OldPath $MergedPath
    if ($LASTEXITCODE -ne 0) { throw "LuaJIT survival check failed (exit $LASTEXITCODE)." }
}
finally { Remove-Item -LiteralPath $harness -Force -ErrorAction SilentlyContinue }
