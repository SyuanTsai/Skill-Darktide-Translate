# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
param([string] $DmfRoot)
# Entry: tests/Invoke-DmfReservedNames.ps1 -DmfRoot <Mods checkout>/Warhammer 40,000 DARKTIDE/mods/dmf.
# Not *.Tests.ps1: the pinned DMF sources live in the Mods repository, not in this one.
BeforeAll {
    if (-not $DmfRoot -or -not (Test-Path -LiteralPath $DmfRoot -PathType Container)) { throw 'DmfReservedNames needs -DmfRoot; no skip.' }
    $assets = Join-Path $PSScriptRoot '../skills/auto-update-darktide-mod/assets'
    $pin = Get-Content -LiteralPath (Join-Path $assets 'dmf-source-pin.json') -Raw | ConvertFrom-Json -AsHashtable
    $driverText = [IO.File]::ReadAllText((Join-Path $assets 'localization-exec-driver.lua'))
    function Get-NormalizedSha256([string] $Path) {
        $bytes = [IO.File]::ReadAllBytes($Path)
        $text = [Text.Encoding]::UTF8.GetString($bytes).Replace("`r`n", "`n")
        [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($text))).ToLowerInvariant()
    }
    # Every way the pinned DMF sources attach a member to the DMFMod class. Any other
    # DMFMod reference must be one of the known non-attaching shapes, or the test fails.
    function Get-DmfModClassMembers([string] $Text) {
        $names = [Collections.Generic.SortedSet[string]]::new([StringComparer]::Ordinal)
        foreach ($m in [regex]::Matches($Text, '\bfunction\s+DMFMod\s*[.:]\s*([A-Za-z_]\w*)')) { $null = $names.Add($m.Groups[1].Value) }
        foreach ($m in [regex]::Matches($Text, '\bDMFMod\s*\.\s*([A-Za-z_]\w*)\s*=(?!=)')) { $null = $names.Add($m.Groups[1].Value) }
        # Full-line comments (section banners, LuaLS ---@class / ---@type annotations) attach nothing.
        $rest = [regex]::Replace($Text, '(?m)^[ \t]*--(?!\[=*\[).*$', '')
        $rest = [regex]::Replace($rest, '\bfunction\s+DMFMod\s*[.:]\s*[A-Za-z_]\w*', '')
        $rest = [regex]::Replace($rest, '\bDMFMod\s*\.\s*[A-Za-z_]\w*\s*=(?!=)', '')
        # Member reads (including method calls such as DMFMod:new) attach nothing.
        $rest = [regex]::Replace($rest, '\bDMFMod\s*[.:]\s*[A-Za-z_]\w*', '')
        $rest = $rest.Replace('DMFMod = class("DMFMod")', '')
        if ([regex]::IsMatch($rest, '\bDMFMod\b')) { throw 'Unrecognized DMFMod reference: ' + [regex]::Match($rest, '.{0,40}\bDMFMod\b.{0,40}').Value }
        @($names)
    }
    function Get-DriverReservedNames {
        $m = [regex]::Match($driverText, '(?s)for _, reserved in ipairs\(\{(.*?)\}\) do dmfReservedModNames')
        if (-not $m.Success) { throw 'dmfReservedModNames list not found in the driver.' }
        $set = [Collections.Generic.SortedSet[string]]::new([StringComparer]::Ordinal)
        foreach ($s in [regex]::Matches($m.Groups[1].Value, '"([^"]*)"')) { if (-not $set.Add($s.Groups[1].Value)) { throw "Duplicate $($s.Groups[1].Value)" } }
        @($set)
    }
}

Describe 'DMF reserved MOD names' -Tag 'DmfPin' {
    # Scenario: Given the DMF checkout, When every pinned file is hashed, Then the file set and hashes equal the pin exactly.
    # Purpose: the reserved-name list is only valid for the pinned DMF sources.
    It 'UnitT7441_DMF checkout matches the pin' {
        $actual = @(Get-ChildItem -LiteralPath $DmfRoot -Recurse -File -Filter '*.lua' | ForEach-Object {
            [IO.Path]::GetRelativePath($DmfRoot, $_.FullName).Replace('\', '/') } | Sort-Object -CaseSensitive)
        ($actual -join "`n") | Should -BeExactly ((@($pin.files.Keys) | Sort-Object -CaseSensitive) -join "`n")
        foreach ($path in $actual) { Get-NormalizedSha256 (Join-Path $DmfRoot $path) | Should -BeExactly $pin.files[$path] -Because $path }
    }

    # Scenario: Given the pinned DMF sources, When DMFMod members are extracted mechanically, Then the driver list equals them plus the documented extras.
    # Purpose: a DMFMod name missing from the driver list would read as nil instead of failing closed.
    It 'UnitT7442_driver reserved names equal the extracted DMFMod members' {
        $extracted = [Collections.Generic.SortedSet[string]]::new([StringComparer]::Ordinal)
        foreach ($path in $pin.files.Keys) {
            foreach ($name in (Get-DmfModClassMembers ([IO.File]::ReadAllText((Join-Path $DmfRoot $path))))) {
                if (-not $name.StartsWith('_')) { $null = $extracted.Add($name) }
            }
        }
        # class() members (game scripts/foundation/utilities/class.lua) and the DMF-only instance member.
        foreach ($extra in @('new', 'delete', 'super', 'set_internal_data')) { $null = $extracted.Add($extra) }
        (@(Get-DriverReservedNames) -join ',') | Should -BeExactly (@($extracted) -join ',')
    }

    # Scenario: Given source shapes, When the extractor runs, Then each attaching shape is found and unknown references fail.
    # Purpose: the extractor itself must not silently miss a member.
    It 'UnitT7443_extractor shapes <Name>' -ForEach @(
        @{Name='method'; Text='function DMFMod:alpha(x) end'; Expected='alpha'}
        @{Name='dot function'; Text='function DMFMod.beta(x) end'; Expected='beta'}
        @{Name='assignment'; Text='DMFMod.gamma = function() end'; Expected='gamma'}
        @{Name='alias'; Text='DMFMod.dump_to_file = f' + "`n" + 'DMFMod.dtf = DMFMod.dump_to_file'; Expected='dtf,dump_to_file'}
        @{Name='comparison is a read'; Text='if DMFMod.x == 1 then end'; Expected=''}
        @{Name='bracket write'; Text='DMFMod["delta"] = 1'; Expected='throw'}
        @{Name='rawset'; Text='rawset(DMFMod, "eps", 1)'; Expected='throw'}
        @{Name='local alias'; Text='local M = DMFMod'; Expected='throw'}
        @{Name='annotation only'; Text='---@type DMFMod'; Expected=''}
        @{Name='banner comment'; Text='-- ##### DMFMod #####'; Expected=''}
        @{Name='code after comment marker stays'; Text='x = 1 -- DMFMod'; Expected='throw'}
    ) {
        if ($Expected -ceq 'throw') { { Get-DmfModClassMembers $Text } | Should -Throw 'Unrecognized DMFMod reference*' }
        else { (@(Get-DmfModClassMembers $Text) -join ',') | Should -BeExactly $Expected }
    }
}
