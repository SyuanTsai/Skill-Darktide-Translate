# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'LuaLocalizationScanner.psm1') -Scope Local
Import-Module (Join-Path $PSScriptRoot 'LocalizationWorksetContract.psm1') -Scope Local

function Get-ExecutionHash([byte[]] $Bytes) {
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
}

function Invoke-ExecutionProcess($Executable, $Driver, [byte[]] $Packet) {
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $Executable
    $start.WorkingDirectory = [IO.Path]::GetDirectoryName($Executable)
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.ArgumentList.Add('-E')
    $start.ArgumentList.Add($Driver)
    $process = [Diagnostics.Process]::Start($start)
    try {
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $stderr = $process.StandardError.BaseStream.CopyToAsync([IO.Stream]::Null)
        $stream = $process.StandardOutput.BaseStream
        $buffer = [byte[]]::new(4MB + 1)
        $read = $stream.ReadAsync($buffer, 0, $buffer.Length)
        $write = $process.StandardInput.BaseStream.WriteAsync($Packet, 0, $Packet.Length)
        if (-not $write.Wait(20000)) { throw 'execution_budget_exceeded' }
        $process.StandardInput.Close()
        $count = 0
        while ($true) {
            if (-not $read.Wait([Math]::Max(1, 20000 - [int]$clock.ElapsedMilliseconds))) { throw 'execution_budget_exceeded' }
            if ($read.Result -eq 0) { break }
            $count += $read.Result
            if ($count -ge $buffer.Length -or $clock.ElapsedMilliseconds -ge 20000) { throw 'execution_budget_exceeded' }
            $read = $stream.ReadAsync($buffer, $count, $buffer.Length - $count)
        }
        if (-not $process.WaitForExit([Math]::Max(1, 20000 - [int]$clock.ElapsedMilliseconds))) { throw 'execution_budget_exceeded' }
        $json = [Text.UTF8Encoding]::new($false, $true).GetString($buffer, 0, $count)
        if ($process.ExitCode -ne 0) {
            if ($process.ExitCode -eq 2) {
                $failure = ConvertFrom-Json -AsHashtable -InputObject $json
                throw ($failure.code + ':' + $failure.key)
            }
            throw 'execution_unavailable'
        }
        # JsonDocument preserves date-shaped Lua strings and case-distinct keys
        # on every supported PowerShell version.
        $document = [Text.Json.JsonDocument]::Parse($json)
        try {
            $output = [ordered]@{}
            foreach ($section in @('units','globalStrings')) {
                $entries = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
                foreach ($entry in $document.RootElement.GetProperty($section).EnumerateObject()) {
                    $languages = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
                    foreach ($language in $entry.Value.EnumerateObject()) {
                        $value = $language.Value
                        if ($value.ValueKind -eq 'Object') {
                            # Preserve the driver's canonical tree verbatim across receipt JSON round trips.
                            $languages.Add($language.Name, [ordered]@{ '$sym' = $value.GetProperty('$sym').GetRawText() })
                        } else { $languages.Add($language.Name, $value.GetString()) }
                    }
                    $entries.Add($entry.Name, $languages)
                }
                $output[$section] = $entries
            }
            $output.calls = @($document.RootElement.GetProperty('calls').EnumerateArray() | ForEach-Object { $_.GetString() })
            $output.symbolCount = $document.RootElement.GetProperty('symbolCount').GetInt32()
            $output.loadedSideloads = @($document.RootElement.GetProperty('loadedSideloads').EnumerateArray() | ForEach-Object { $_.GetString() })
            [ordered]@{ data = $output; sha256 = Get-ExecutionHash ([Text.Encoding]::UTF8.GetBytes($json)) }
        } finally { $document.Dispose() }
    } finally {
        try { if (-not $process.HasExited) { $process.Kill($true) } } finally { $process.Dispose() }
    }
}

function Invoke-LuaLocalizationExecution {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][byte[]] $Bytes, [object[]] $Sideloads = @(),
        [string] $LuaJitPath, [string] $LuaJitReceiptPath, [scriptblock] $ExecutionEngineForTest)
    # Only an in-process test caller can supply the engine. Workset data never binds this parameter.
    $integrity = if ($null -eq $ExecutionEngineForTest) {
        Get-LuaJitInstallIntegrity $LuaJitPath $LuaJitReceiptPath
    } else {
        @{ reason = $null; executable = $null; evidence = [ordered]@{ luajitIntegrity = 'test fixture' } }
    }
    $driver = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../assets/localization-exec-driver.lua'))
    $result = [ordered]@{ succeeded = $false; blockers = @(); outputSha256 = $null; output = $null; symbolObservation = $null
        driverSha256 = (Get-FileHash -LiteralPath $driver -Algorithm SHA256).Hash.ToLowerInvariant()
        luajitIntegrity = $integrity.evidence }
    $callingTestEngine = $false
    try {
        if ($null -eq $ExecutionEngineForTest -and ($integrity.reason -or -not $integrity.executable)) { throw 'execution_unavailable' }
        $utf8 = [Text.UTF8Encoding]::new($false, $true)
        $sources = [Collections.Generic.Dictionary[string,byte[]]]::new([StringComparer]::Ordinal)
        $sources.Add('', $Bytes)
        $total = $Bytes.LongLength
        foreach ($file in $Sideloads) {
            if ($file.path -cnotmatch '\A(?!/)(?!.*(?:^|/)\.{1,2}(?:/|$))[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*\z' -or
                $file.bytes -isnot [byte[]] -or $sources.ContainsKey($file.path) -or
                -not [string]::Equals((Get-ExecutionHash $file.bytes), $file.sha256)) { throw 'execution_invalid_binding' }
            $sources.Add($file.path, $file.bytes)
            $total += $file.bytes.LongLength
        }
        if ($total -gt 4MB) { throw 'execution_budget_exceeded' }
        if ($Bytes.Length -and $Bytes[0] -eq 27) { throw 'execution_bytecode' }
        $main = $utf8.GetString($Bytes)
        if ($main.StartsWith([char]0xfeff)) { $main = $main.Substring(1) }
        $selfMod = Get-LuaExecutionSelfModIdentity $main
        if ($null -eq $selfMod) { $selfMod = '-' }
        $packets = @{}
        foreach ($mode in @('raw','audit')) {
            $packet = [Text.StringBuilder]::new()
            [void]$packet.Append($mode).Append([char]10)
            [void]$packet.Append($selfMod).Append([char]10)
            foreach ($pair in $sources.GetEnumerator()) {
                if ($pair.Key) { [void]$packet.Append([Convert]::ToHexString($utf8.GetBytes($pair.Key))).Append([char]10) }
                $data = $pair.Value
                if ($data.Length -and $data[0] -eq 27) { throw 'execution_bytecode' }
                $source = $utf8.GetString($data)
                if ($source.StartsWith([char]0xfeff)) { $source = $source.Substring(1) }
                $source = ConvertTo-LuaExecutionLengthSource $source
                if ($mode -ceq 'audit') { $source = ConvertTo-LuaExecutionAuditSource $source }
                $data = $utf8.GetBytes($source)
                [void]$packet.Append([Convert]::ToHexString($data)).Append([char]10)
            }
            $packets[$mode] = [Text.Encoding]::ASCII.GetBytes($packet.ToString())
        }
        $inputSha = if ($null -ne $ExecutionEngineForTest) { Get-ExecutionHash $Bytes }
        $first = $null
        foreach ($mode in @('raw','raw','audit')) {
            if ($null -eq $ExecutionEngineForTest) {
                $run = Invoke-ExecutionProcess $integrity.executable $driver $packets[$mode]
            } else {
                $callingTestEngine = $true
                $run = & $ExecutionEngineForTest $driver $inputSha $packets[$mode] ${function:Invoke-ExecutionProcess}
                $callingTestEngine = $false
                if ($run['failure']) { throw $run.failure }
            }
            if ($null -eq $first) { $first = $run }
            elseif ($first.sha256 -cne $run.sha256) { throw 'execution_nondeterministic' }
        }
        if ($first.data.symbolCount -gt 0) {
            # Use the original bytes and the driver's load order, including nested side loads.
            foreach ($path in (@('') + $first.data.loadedSideloads)) {
                $source = $utf8.GetString($sources[$path])
                if ($source.StartsWith([char]0xfeff)) { $source = $source.Substring(1) }
                $token = Find-LuaSymbolObservationToken $source
                if ($null -ne $token) {
                    $location = if ($path) { $path } else { 'main' }
                    $result.symbolObservation = "$($token.text) at $location character $($token.start)"
                    break
                }
            }
        }
        $result.output = $first.data
        $result.outputSha256 = $first.sha256
        $result.succeeded = $true
    } catch {
        if ($callingTestEngine) { throw }
        $reason = $_.Exception.Message
        if ($reason -cnotmatch '^execution_[a-z_]+(:|$)') { $reason = 'execution_unsupported_value' }
        $result.blockers = @(ConvertTo-LocalizationBlockers -Scope document -Reason $reason)
    }
    $result
}
Export-ModuleMember -Function Invoke-LuaLocalizationExecution
