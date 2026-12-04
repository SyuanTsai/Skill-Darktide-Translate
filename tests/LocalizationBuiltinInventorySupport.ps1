# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0

function Get-LocalizationBuiltinInventory {
    param([Parameter(Mandatory)][string] $LuaJitPath)
    $hash = (Get-FileHash -LiteralPath $LuaJitPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $enumerator = Join-Path $PSScriptRoot 'runtime/LocalizationBuiltinInventory.LuaJIT.lua'
    $lines = @(& $LuaJitPath -E $enumerator 2>&1)
    if ($LASTEXITCODE -ne 0) { throw "Builtin inventory enumeration failed: $($lines -join ' ')" }
    $entries = @(foreach ($line in $lines) {
        $parts = ([string]$line).Split("`t")
        if ($parts.Count -ne 4 -or -not $parts[0] -or -not $parts[1] -or -not $parts[2] -or $parts[3] -cnotmatch '^-?\d+$') {
            throw "Invalid builtin inventory row: $line"
        }
        [ordered]@{ name=$parts[0]; library=$parts[1]; source=$parts[2]; lineDefined=[int]$parts[3] }
    })
    [ordered]@{ luaJitSha256=$hash; functions=$entries }
}

function Get-LocalizationBuiltinHostProbes {
    param([Parameter(Mandatory)][string] $LuaJitPath)
    $driver = Join-Path $PSScriptRoot '../skills/auto-update-darktide-mod/assets/localization-exec-driver.lua'
    $results = @(foreach ($file in @('LocalizationChunkOwner.LuaJIT.lua', 'LocalizationTaintIdentity.LuaJIT.lua', 'LocalizationMainFrameIdentity.LuaJIT.lua')) {
        $probe = Join-Path $PSScriptRoot "runtime/$file"
        $output = @(& $LuaJitPath -E $probe $driver 2>&1)
        if ($LASTEXITCODE -ne 0) { throw "Builtin host probe $file failed: $($output -join ' ')" }
        [ordered]@{ name=$file; sha256=(Get-FileHash -LiteralPath $probe -Algorithm SHA256).Hash.ToLowerInvariant(); output=($output -join "`n") }
    })
    [ordered]@{
        luaJitSha256=(Get-FileHash -LiteralPath $LuaJitPath -Algorithm SHA256).Hash.ToLowerInvariant()
        driverSha256=(Get-FileHash -LiteralPath $driver -Algorithm SHA256).Hash.ToLowerInvariant()
        results=$results
    }
}
