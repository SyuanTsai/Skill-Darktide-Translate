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
