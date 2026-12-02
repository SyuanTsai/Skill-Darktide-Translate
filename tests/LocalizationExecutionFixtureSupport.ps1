# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0

function New-LocalizationExecutionFixtureEngine {
    param(
        [Parameter(Mandatory)][string] $FixtureDirectory,
        [hashtable] $Runtime,
        [Collections.IDictionary] $Records
    )
    $fixturePath = Join-Path $FixtureDirectory 'driver-results.json'
    $regenerate = 'Run tests/runtime/LuaLocalizationExecution.LuaJIT.ps1 -RegenerateFixtures with verified LuaJIT.'
    if ($null -eq $Records) {
        if (-not (Test-Path -LiteralPath $fixturePath -PathType Leaf)) {
            throw "Missing execution fixture. $regenerate"
        }
        $fixture = Get-Content -LiteralPath $fixturePath -Raw | ConvertFrom-Json -AsHashtable -DateKind String
        if ($fixture.schemaVersion -ne 1) { throw "Unsupported execution fixture version. $regenerate" }
    }
    {
        param([string] $Driver, [string] $InputSha256, [byte[]] $Packet, [scriptblock] $RunProcess)
        $driverSha = (Get-FileHash -LiteralPath $Driver -Algorithm SHA256).Hash.ToLowerInvariant()
        $packetSha = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Packet)).ToLowerInvariant()
        $key = "$InputSha256/$packetSha"
        if ($null -eq $Records) {
            if ($fixture.driverSha256 -cne $driverSha) { throw "Execution fixture driver SHA-256 changed. $regenerate" }
            if (-not $fixture.results.ContainsKey($key)) {
                throw "Execution fixture input or packet SHA-256 changed ($key). $regenerate"
            }
            return $fixture.results[$key]
        }

        try { $result = & $RunProcess $Runtime.LuaJitPath $Driver $Packet }
        catch {
            if ($_.Exception.Message -cnotmatch '^execution_[a-z_]+:') { throw }
            $result = [ordered]@{ failure = $_.Exception.Message }
        }
        if ($Records.Contains($key) -and
            ($Records[$key] | ConvertTo-Json -Depth 40 -Compress) -cne ($result | ConvertTo-Json -Depth 40 -Compress)) {
            throw "LuaJIT returned inconsistent results for fixture input $key."
        }
        $Records[$key] = $result
        $result
    }.GetNewClosure()
}
