# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0

function Get-LocalizationStringInventory {
    param([Parameter(Mandatory)][string] $LuaJitPath)

    $hash = (Get-FileHash -LiteralPath $LuaJitPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $enumerator = Join-Path $PSScriptRoot 'runtime/LocalizationStringInventory.LuaJIT.lua'
    $lines = @(& $LuaJitPath $enumerator 2>&1)
    if ($LASTEXITCODE -ne 0) { throw "String inventory enumeration failed: $($lines -join ' ')" }
    $entries = @(foreach ($line in $lines) {
        $parts = ([string]$line).Split("`t")
        if ($parts.Count -ne 2 -or -not $parts[0] -or -not $parts[1]) {
            throw "Invalid string inventory row: $line"
        }
        [ordered]@{ name = $parts[0]; identityGroup = @($parts[1].Split(',')) }
    })
    [ordered]@{ luaJitSha256 = $hash; functions = $entries }
}
