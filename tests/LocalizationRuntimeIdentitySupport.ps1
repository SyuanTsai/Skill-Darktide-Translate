# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0

# The LuaJIT pin is a source-build contract (version and commit) without a
# portable binary hash, so recorded inventories name the binary they came
# from. A live run accepts only a binary named by a verified managed-install
# receipt for the pinned version and source commit.
function Assert-LocalizationRuntimeSha256 {
    param(
        [AllowNull()][AllowEmptyString()][string] $Sha256,
        [hashtable] $Runtime
    )
    if ($Sha256 -cnotmatch '\A[0-9a-f]{64}\z') { throw "LuaJIT SHA-256 '$Sha256' is not canonical lowercase hex." }
    if ($null -eq $Runtime) { return }
    $receiptPath = [string]$Runtime.LuaJitReceiptPath
    if ([string]::IsNullOrWhiteSpace($receiptPath)) { throw 'A live LuaJIT inventory requires a managed-install receipt.' }
    $scanner = Get-Module LuaLocalizationScanner | Select-Object -First 1
    if ($null -eq $scanner) {
        $scanner = Import-Module (Join-Path $PSScriptRoot '../skills/auto-update-darktide-mod/scripts/LuaLocalizationScanner.psm1') -PassThru
    }
    $check = & $scanner {
        param($Path, $Receipt)
        Test-LuaJitTool -LuaJitPath $Path -LuaJitReceiptPath $Receipt
    } ([string]$Runtime.LuaJitPath) $receiptPath
    if ($check.status -cne 'pass') { throw "LuaJIT runtime is not receipt-verified: $($check.id) $($check.actual)" }
    $receipt = [IO.File]::ReadAllText($receiptPath) | ConvertFrom-Json -AsHashtable
    if ([string]$receipt.luajit.sha256 -cne $Sha256) {
        throw "Observed LuaJIT SHA-256 $Sha256 differs from the verified receipt."
    }
}

# Replay has no binary to verify, so every fixture written by one regeneration
# must name the same receipt-verified binary hash.
function Get-LocalizationRecordedRuntimeFixtureNames {
    @(
        'string-library-inventory.json'
        'string-library-recorded.json'
        'lua-builtins-inventory.json'
        'lua-builtins-recorded.json'
        'lua-builtins-probes-recorded.json'
    )
}

function Assert-LocalizationRecordedRuntimeIdentity {
    param([Parameter(Mandatory)][string] $FixtureRoot)
    $reference = $null
    foreach ($name in Get-LocalizationRecordedRuntimeFixtureNames) {
        $path = Join-Path $FixtureRoot $name
        $sha256 = [string]([IO.File]::ReadAllText($path) | ConvertFrom-Json -AsHashtable).luaJitSha256
        Assert-LocalizationRuntimeSha256 $sha256
        if ($null -eq $reference) { $reference = @{ name = $name; sha256 = $sha256 } }
        elseif ($sha256 -cne $reference.sha256) {
            throw "Fixture $name records LuaJIT SHA-256 $sha256, but $($reference.name) records $($reference.sha256)."
        }
    }
}

# The reviewed inventories are hand-maintained metadata; regeneration rewrites
# only their runtime hash so the five recorded fixtures keep naming one binary.
function Get-LocalizationReviewedRuntimeInventoryNames {
    @(
        'string-library-inventory.json'
        'lua-builtins-inventory.json'
    )
}

function Set-LocalizationInventoryRuntimeSha256 {
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][string] $Sha256
    )
    Assert-LocalizationRuntimeSha256 $Sha256
    $text = [IO.File]::ReadAllText($Path)
    $pattern = '(?m)^(  "luaJitSha256": ")([0-9a-f]{64})(",?)\r?$'
    $found = [regex]::Matches($text, $pattern)
    if ($found.Count -ne 1) { throw "Inventory $Path must contain exactly one top-level luaJitSha256 line; found $($found.Count)." }
    $before = $text | ConvertFrom-Json -AsHashtable
    if ([string]$before.luaJitSha256 -cne $found[0].Groups[2].Value) { throw "Inventory $Path luaJitSha256 line is not the top-level field." }
    $updated = $text.Substring(0, $found[0].Groups[2].Index) + $Sha256 + $text.Substring($found[0].Groups[2].Index + 64)
    $after = $updated | ConvertFrom-Json -AsHashtable
    if ([string]$after.luaJitSha256 -cne $Sha256) { throw "Inventory $Path did not take the new luaJitSha256." }
    $before.Remove('luaJitSha256'); $after.Remove('luaJitSha256')
    if (($before | ConvertTo-Json -Depth 20 -Compress) -cne ($after | ConvertTo-Json -Depth 20 -Compress)) {
        throw "Inventory $Path metadata changed while updating luaJitSha256."
    }
    [IO.File]::WriteAllText($Path, $updated, [Text.UTF8Encoding]::new($false))
}

function Update-LocalizationReviewedRuntimeInventories {
    param(
        [Parameter(Mandatory)][string] $FixtureRoot,
        [Parameter(Mandatory)][string] $Sha256
    )
    foreach ($name in Get-LocalizationReviewedRuntimeInventoryNames) {
        Set-LocalizationInventoryRuntimeSha256 -Path (Join-Path $FixtureRoot $name) -Sha256 $Sha256
    }
    Assert-LocalizationRecordedRuntimeIdentity -FixtureRoot $FixtureRoot
}
