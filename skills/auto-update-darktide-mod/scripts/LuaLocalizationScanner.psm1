# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:luaScannerHeartbeatAction = $null
$script:luaScannerHeartbeatProgress = 0
$script:luaTokenAnalysisCache = [System.Runtime.CompilerServices.ConditionalWeakTable[object,object]]::new()
Import-Module (Join-Path $PSScriptRoot 'PathSafety.psm1') -Scope Local -ErrorAction Stop

function Get-LuaJitPin {
    $path = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../assets/luajit-pin.json'))
    if (Test-PortableReparseItem -Path $path -Label 'LuaJIT pin') { throw 'Unsafe LuaJIT pin path.' }
    $pin = [Text.Encoding]::UTF8.GetString((Read-LuaScannerFileBytes -Path $path)) | ConvertFrom-Json
    if ($pin.schemaVersion -ne 1 -or $pin.luajit.commit -cnotmatch '^[0-9a-f]{40}$' -or
        $pin.luajit.expectedVersion -cnotmatch '^LuaJIT 2\.1\.[0-9]+$' -or $null -ne $pin.luajit.expectedSha256) {
        throw 'Invalid LuaJIT pin; expected the MOD #439 source-build contract without a portable binary hash.'
    }
    $pin.luajit
}

function Get-LuaJitRemediation {
    $pin = Get-LuaJitPin
    "Requires $($pin.expectedVersion), commit $($pin.commit). Cloud: the MOD #439 workflow builds this commit and passes resolve_luajit() as -LuaJitPath. Local manual installation: in the MOD #439 checkout, install Git and Visual Studio C++ Build Tools, run pwsh -NoProfile -File scripts/test_env/Install-LuaJIT.ps1, then pass the installed executable as -LuaJitPath. See references/localization-coverage.md."
}

function Get-LuaJitVersion {
    param([string] $LuaJitPath, [int] $TimeoutMilliseconds = 5000)
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $LuaJitPath
    $start.WorkingDirectory = [IO.Path]::GetDirectoryName($LuaJitPath)
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.ArgumentList.Add('-E')
    $start.ArgumentList.Add('-v')
    $process = [Diagnostics.Process]::new()
    try {
        $process.StartInfo = $start
        [void]$process.Start()
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($TimeoutMilliseconds)) { throw 'LuaJIT version probe timed out.' }
        if ($process.ExitCode -ne 0) { throw 'LuaJIT version probe failed.' }
        ($stdout.GetAwaiter().GetResult() + $stderr.GetAwaiter().GetResult()).Trim()
    }
    finally {
        try { if (-not $process.HasExited) { $process.Kill($true) } } catch { }
        $process.Dispose()
    }
}

function Test-LuaJitVersionToken {
    param([string] $Version, [string] $Expected)
    -not [string]::IsNullOrEmpty($Version) -and $Version.StartsWith($Expected, [StringComparison]::Ordinal) -and
        ($Version.Length -eq $Expected.Length -or [char]::IsWhiteSpace($Version[$Expected.Length]))
}

function Assert-UniqueReceiptJsonMembers {
    param([Text.Json.JsonElement] $Element)
    if ($Element.ValueKind -eq [Text.Json.JsonValueKind]::Object) {
        $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($property in $Element.EnumerateObject()) {
            if (-not $names.Add($property.Name)) { throw 'Install receipt contains a duplicate JSON member.' }
            Assert-UniqueReceiptJsonMembers $property.Value
        }
    }
    elseif ($Element.ValueKind -eq [Text.Json.JsonValueKind]::Array) {
        foreach ($item in $Element.EnumerateArray()) { Assert-UniqueReceiptJsonMembers $item }
    }
}

function Get-ReceiptString {
    param([Text.Json.JsonElement] $Object, [string] $Name)
    $value = [Text.Json.JsonElement]::new()
    if ($Object.TryGetProperty($Name, [ref]$value) -and $value.ValueKind -eq [Text.Json.JsonValueKind]::String) {
        $value.GetString()
    }
}

function Assert-LuaJitReceiptFiles {
    param([Text.Json.JsonElement] $Files, [string] $Directory, [string] $Executable, [StringComparison] $Comparison)
    if ($Files.ValueKind -ne [Text.Json.JsonValueKind]::Object) { throw 'LuaJIT receipt files must be a JSON object.' }
    $comparer = if ($Comparison -eq [StringComparison]::OrdinalIgnoreCase) { [StringComparer]::OrdinalIgnoreCase } else { [StringComparer]::Ordinal }
    $remaining = [Collections.Generic.Dictionary[string, string]]::new($comparer)
    foreach ($entry in $Files.EnumerateObject()) {
        if ($entry.Name -cmatch '[\\:\x00-\x1f]|(?:\A|/)\.{1,2}(?:/|\z)|\A/|//|/\z|\A\z' -or
            $entry.Value.ValueKind -ne [Text.Json.JsonValueKind]::String -or
            $entry.Value.GetString() -cnotmatch '\A[0-9a-f]{64}\z' -or
            -not $remaining.TryAdd($entry.Name, $entry.Value.GetString())) {
            throw 'LuaJIT receipt files contains an invalid path, hash or duplicate filesystem path.'
        }
    }

    $pending = [Collections.Generic.Stack[string]]::new()
    $pending.Push($Directory)
    while ($pending.Count -gt 0) {
        foreach ($item in Get-ChildItem -LiteralPath $pending.Pop() -Force -ErrorAction Stop) {
            if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0 -or $item.LinkType) {
                throw 'LuaJIT companion paths cannot contain reparse points or links.'
            }
            if ($item.FullName.Equals($Executable, $Comparison)) { continue }
            if ($item.PSIsContainer) { $pending.Push($item.FullName); continue }
            $relative = [IO.Path]::GetRelativePath($Directory, $item.FullName).Replace([IO.Path]::DirectorySeparatorChar, '/')
            $expectedSha = ''
            if (-not $remaining.Remove($relative, [ref]$expectedSha)) { throw "Unlisted LuaJIT companion file: $relative" }
            $actualSha = (Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash
            if (-not [string]::Equals($actualSha, $expectedSha, [StringComparison]::OrdinalIgnoreCase)) {
                throw "SHA-256 mismatch for LuaJIT companion file: $relative"
            }
        }
    }
    if ($remaining.Count -gt 0) { throw 'One or more LuaJIT companion files listed in the receipt are missing.' }
}

function Get-LuaJitInstallIntegrity {
    param([string] $LuaJitPath, [string] $LuaJitReceiptPath)
    $result = [ordered]@{
        reason = ''
        actual = ''
        executable = ''
        evidence = [ordered]@{ luajitIntegrity = 'none (no receipt supplied)'; luajitProvenance = 'NOT VERIFIED (no independent build witness)' }
    }
    if ([string]::IsNullOrEmpty($LuaJitReceiptPath)) { return $result }
    $pin = Get-LuaJitPin
    $result.evidence.luajitIntegrity = 'blocked (receipt verification failed)'
    $receipt = $null
    try {
        $result.reason = 'integrity_receipt_unreadable'
        if (-not [IO.Path]::IsPathFullyQualified($LuaJitReceiptPath)) { throw 'LuaJitReceiptPath must be an absolute file path.' }
        $receiptPath = [IO.Path]::GetFullPath($LuaJitReceiptPath)
        if ((Test-PortableReparseItem -Path $receiptPath -Label 'LuaJIT install receipt') -or
            -not (Test-Path -LiteralPath $receiptPath -PathType Leaf)) {
            throw 'LuaJIT install receipt must be an existing file without symlinks or reparse points.'
        }
        [byte[]]$receiptBytes = Read-LuaScannerFileBytes -Path $receiptPath -MaximumBytes 64KB
        $result.reason = 'integrity_receipt_invalid_json'
        $json = [Text.UTF8Encoding]::new($false, $true).GetString($receiptBytes)
        if ($json.StartsWith([char]0xfeff)) { $json = $json.Substring(1) }
        $receipt = [Text.Json.JsonDocument]::Parse($json)
        Assert-UniqueReceiptJsonMembers $receipt.RootElement
        $luaJit = [Text.Json.JsonElement]::new()
        if ($receipt.RootElement.ValueKind -ne [Text.Json.JsonValueKind]::Object -or
            -not $receipt.RootElement.TryGetProperty('luajit', [ref]$luaJit) -or
            $luaJit.ValueKind -ne [Text.Json.JsonValueKind]::Object) {
            throw 'Install receipt must be a JSON object containing a luajit object.'
        }
        $result.reason = 'integrity_receipt_commit_mismatch'
        if (-not [string]::Equals((Get-ReceiptString $luaJit 'commit'), $pin.commit, [StringComparison]::Ordinal)) {
            throw 'LuaJIT receipt commit differs from the source pin.'
        }
        $result.reason = 'integrity_receipt_version_mismatch'
        if (-not (Test-LuaJitVersionToken (Get-ReceiptString $luaJit 'version') $Pin.expectedVersion)) {
            throw 'LuaJIT receipt version differs from the pinned version token.'
        }
        $result.reason = 'integrity_receipt_executable_missing'
        if ([string]::IsNullOrWhiteSpace($LuaJitPath)) { throw 'LuaJitReceiptPath requires an explicit -LuaJitPath executable.' }
        $result.reason = 'integrity_receipt_location_mismatch'
        if (-not [IO.Path]::IsPathFullyQualified($LuaJitPath)) { throw 'LuaJitPath must be an absolute executable path.' }
        $executable = [IO.Path]::GetFullPath($LuaJitPath)
        if ($IsWindows -and $executable.StartsWith('\\?\', [StringComparison]::Ordinal)) {
            $drivePath = $executable.Substring(4)
            if ($drivePath -cnotmatch '\A[A-Za-z]:\\' -or
                -not [string]::Equals($drivePath, [IO.Path]::GetFullPath($drivePath), [StringComparison]::Ordinal)) {
                throw 'Extended LuaJIT executable paths must name a normalized drive path.'
            }
            $executable = $drivePath
        }
        if (Test-PortableReparseItem -Path $executable -Label 'LuaJIT compiler') { throw 'LuaJIT executable path contains a symlink or reparse point.' }
        if (-not (Test-Path -LiteralPath $executable -PathType Leaf)) {
            $result.reason = 'integrity_receipt_executable_missing'
            throw 'LuaJIT executable is missing.'
        }
        $directory = Join-Path ([IO.Path]::GetDirectoryName($receiptPath)) "luajit/$($Pin.commit)"
        $name = if ($IsWindows) { 'luajit.exe' } else { 'luajit' }
        $comparison = Get-PortablePathComparison -Paths @($executable)
        if (-not $executable.Equals((Join-Path $directory $name), $comparison)) {
            throw 'LuaJIT executable is outside the pinned install location beside the receipt.'
        }
        $result.reason = 'integrity_receipt_sha256_mismatch'
        $sha = Get-ReceiptString $luaJit 'sha256'
        if ($sha -cnotmatch '\A[0-9a-f]{64}\z') { throw 'LuaJIT receipt SHA-256 must be 64 lowercase hexadecimal digits.' }
        $actualSha = (Get-FileHash -LiteralPath $executable -Algorithm SHA256).Hash
        if (-not [string]::Equals($actualSha, $sha, [StringComparison]::OrdinalIgnoreCase)) {
            throw 'LuaJIT executable SHA-256 differs from its install receipt.'
        }
        $files = [Text.Json.JsonElement]::new()
        $companions = 'unchecked (receipt has no files table)'
        if ($luaJit.TryGetProperty('files', [ref]$files)) {
            $result.reason = 'integrity_receipt_files_mismatch'
            Assert-LuaJitReceiptFiles $files $directory $executable $comparison
            $companions = 'verified (receipt files match install directory)'
        }
        $result.reason = ''
        $result.executable = $executable
        $result.evidence.luajitIntegrity = 'verified (receipt sha256 matches executable)'
        $result.evidence.luajitReceiptSha256Prefix = $sha.Substring(0, 12)
        $result.evidence.luajitCompanions = $companions
        $result.evidence.luajitIntegrityScope = 'Checks for replacement or damage after install. The receipt carries no MOD #439 build provenance.'
    }
    catch {
        $result.actual = $_.Exception.Message
    }
    finally { if ($null -ne $receipt) { $receipt.Dispose() } }
    $result
}

function Test-LuaJitTool {
    param([string] $LuaJitPath, [int] $TimeoutMilliseconds = 5000, [string] $LuaJitReceiptPath)
    $pin = Get-LuaJitPin
    $integrity = Get-LuaJitInstallIntegrity -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
    $reason = 'syntax_unverified_luajit_unavailable'
    $actual = 'No explicit -LuaJitPath executable.'
    $executable = ''
    if ($integrity.reason) {
        $reason = $integrity.reason
        $actual = $integrity.actual
    }
    elseif (-not [string]::IsNullOrWhiteSpace($LuaJitPath)) {
        try {
            # A bare command name is never resolved through PATH.
            if (-not [IO.Path]::IsPathFullyQualified($LuaJitPath)) { throw 'LuaJitPath must be an absolute executable path.' }
            $probePath = if ($LuaJitReceiptPath) { $integrity.executable } else { $LuaJitPath }
            if (Test-PortableReparseItem -Path $probePath -Label 'LuaJIT compiler') {
                $reason = 'syntax_unverified_luajit_unsafe_path'
                $actual = 'Executable path contains a symlink or reparse point.'
            }
            elseif (Test-Path -LiteralPath $probePath -PathType Leaf) {
                $reason = 'syntax_unverified_compiler_failed'
                $executable = [IO.Path]::GetFullPath($probePath)
                $actual = Get-LuaJitVersion -LuaJitPath $probePath -TimeoutMilliseconds $TimeoutMilliseconds
                if (Test-LuaJitVersionToken $actual $pin.expectedVersion) { $reason = '' }
                else { $reason = 'syntax_unverified_luajit_version_mismatch' }
            }
        }
        catch { $actual = $_.Exception.Message }
    }
    # Match the standard test-environment check shape; keep the named scanner reason in id.
    $result = [ordered]@{
        id = if ($reason) { $reason } else { 'luajit' }
        status = if ($reason) { 'blocked' } else { 'pass' }
        expected = "$($pin.expectedVersion); commit $($pin.commit)"
        actual = $actual
        remediation = if ($reason) { Get-LuaJitRemediation } else { '' }
        executablePath = $executable
    }
    foreach ($field in $integrity.evidence.Keys) { $result[$field] = $integrity.evidence[$field] }
    [pscustomobject]$result
}

function Invoke-LuaSyntaxCompiler {
    param([byte[]] $Bytes, [ValidateRange(1, 60000)][int] $TimeoutMilliseconds = 5000, [string] $LuaJitPath, [string] $LuaJitReceiptPath)
    # Only the fixed driver runs. Source travels as bytes on stdin and load's
    # text-only mode compiles it without ever invoking the returned function.
    $process = $null
    try {
        $check = Test-LuaJitTool -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath -TimeoutMilliseconds $TimeoutMilliseconds
        if (-not [string]::Equals($check.status, 'pass')) {
            Write-Warning "$($check.id): $($check.actual) $($check.remediation)"
            return $check.id
        }
        $executable = $check.executablePath
        $start = [Diagnostics.ProcessStartInfo]::new()
        $start.FileName = $executable
        $start.WorkingDirectory = [IO.Path]::GetDirectoryName($executable)
        $start.UseShellExecute = $false
        $start.CreateNoWindow = $true
        $start.RedirectStandardInput = $true
        $start.RedirectStandardOutput = $true
        $start.RedirectStandardError = $true
        $start.ArgumentList.Add('-E') # Ignore LUA_INIT and Lua module path environment settings.
        $start.ArgumentList.Add('-e')
        $start.ArgumentList.Add('local f = load(io.read("*a"), "@localization", "t"); if not f then os.exit(2) end')
        $process = [Diagnostics.Process]::new()
        $process.StartInfo = $start
        $clock = [Diagnostics.Stopwatch]::StartNew()
        if (-not $process.Start()) { return 'syntax_unverified_luajit_unavailable' }
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        $write = $process.StandardInput.BaseStream.WriteAsync($Bytes, 0, $Bytes.Length)
        if (-not $write.Wait([Math]::Max(1, $TimeoutMilliseconds - [int]$clock.ElapsedMilliseconds))) {
            return 'syntax_unverified_timeout'
        }
        $process.StandardInput.Close()
        if (-not $process.WaitForExit([Math]::Max(1, $TimeoutMilliseconds - [int]$clock.ElapsedMilliseconds))) {
            return 'syntax_unverified_timeout'
        }
        if ($process.ExitCode -eq 2) { return 'syntax_invalid' }
        if ($process.ExitCode -ne 0) { return 'syntax_unverified_compiler_failed' }
        return 'valid'
    }
    catch { return 'syntax_unverified_compiler_failed' }
    finally {
        if ($null -ne $process) {
            try { if (-not $process.HasExited) { $process.Kill($true) } } catch { }
            $process.Dispose()
        }
    }
}

function Get-LuaSyntaxStatus {
    param([byte[]] $Bytes, [scriptblock] $SyntaxCompilerForTest, [string] $LuaJitPath, [string] $LuaJitReceiptPath)
    # This injection is an explicit in-process test API, never serialized or
    # recovered from worksets, receipts, source text or environment variables.
    try {
        if ($null -ne $SyntaxCompilerForTest -and $LuaJitReceiptPath) {
            $integrity = Get-LuaJitInstallIntegrity -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
            if ($integrity.reason) { return $integrity.reason }
        }
        $status = if ($null -ne $SyntaxCompilerForTest) { & $SyntaxCompilerForTest $Bytes }
            else { Invoke-LuaSyntaxCompiler $Bytes -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath }
        if ($status -is [string] -and @('valid', 'syntax_invalid', 'syntax_unverified_luajit_unavailable',
            'syntax_unverified_luajit_version_mismatch', 'syntax_unverified_luajit_unsafe_path', 'syntax_unverified_timeout', 'syntax_unverified_compiler_failed',
            'integrity_receipt_unreadable', 'integrity_receipt_invalid_json', 'integrity_receipt_commit_mismatch', 'integrity_receipt_version_mismatch',
            'integrity_receipt_executable_missing', 'integrity_receipt_location_mismatch', 'integrity_receipt_sha256_mismatch',
            'integrity_receipt_files_mismatch').Contains($status)) { return $status }
    } catch { }
    'syntax_unverified_compiler_failed'
}

function Get-LuaJitScanIntegrityReason {
    param([Collections.IDictionary[]] $Documents)
    foreach ($document in $Documents) {
        foreach ($reason in @($document['documentBlockedReasons']) + @($document['blockedReason'])) {
            if ($reason -and $reason.StartsWith('integrity_receipt_', [StringComparison]::Ordinal)) { return $reason }
        }
    }
}

function Assert-LuaJitIntegrity {
    param([string] $Reason, [string] $Detail)
    if ($Reason) {
        $message = "Localization source coverage BLOCKED: $Reason"
        if ($Detail) { $message += ". $Detail" }
        $failure = [InvalidOperationException]::new($message)
        $failure.Data['luajitIntegrityReason'] = $Reason
        throw $failure
    }
}

function Assert-LuaJitScanIntegrity {
    param([Collections.IDictionary] $Document)
    Assert-LuaJitIntegrity (Get-LuaJitScanIntegrityReason $Document)
}

function Invoke-LuaScannerHeartbeat {
    if ($script:luaScannerHeartbeatAction) { $null = & $script:luaScannerHeartbeatAction }
}

function Invoke-LuaScannerProgressHeartbeat {
    $script:luaScannerHeartbeatProgress++
    if (($script:luaScannerHeartbeatProgress -band 0x3FFF) -eq 0) { Invoke-LuaScannerHeartbeat }
}

function Find-LuaDelimiterIndex {
    param(
        [Parameter(Mandatory)][string] $Text,
        [Parameter(Mandatory)][string] $Delimiter,
        [Parameter(Mandatory)][int] $StartIndex
    )
    if ($Delimiter.Length -eq 0) { throw 'Lua delimiter must not be empty.' }
    $cursor = $StartIndex
    while ($cursor -le ($Text.Length - $Delimiter.Length)) {
        $count = [Math]::Min((1MB + $Delimiter.Length - 1), $Text.Length - $cursor)
        $found = $Text.IndexOf($Delimiter, $cursor, $count, [StringComparison]::Ordinal)
        if ($found -ge 0) { return $found }
        $cursor += 1MB
        Invoke-LuaScannerHeartbeat
    }
    -1
}

function Read-LuaScannerFileBytes {
    param([Parameter(Mandatory)][string] $Path, [long] $MaximumBytes = [long]::MaxValue)
    $source = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    $memory = [IO.MemoryStream]::new()
    try {
        $buffer = [byte[]]::new([int][Math]::Min([long]1MB, $MaximumBytes))
        while ($true) {
            $remaining = $MaximumBytes - $memory.Length
            # Read at most one byte beyond the limit so a full receipt can still reach EOF.
            $requested = [int][Math]::Min([long]($buffer.Length - 1), $remaining) + 1
            $readCount = $source.Read($buffer, 0, $requested)
            if ($readCount -eq 0) { break }
            if ($readCount -gt $remaining) { throw "LuaJIT install receipt exceeds $MaximumBytes bytes." }
            $memory.Write($buffer, 0, $readCount)
            Invoke-LuaScannerHeartbeat
        }
        $memory.ToArray()
    }
    finally { $memory.Dispose(); $source.Dispose() }
}

function Get-LuaScannerSha256 {
    param([Parameter(Mandatory)][byte[]] $Bytes)
    $hasher = [Security.Cryptography.IncrementalHash]::CreateHash([Security.Cryptography.HashAlgorithmName]::SHA256)
    try {
        for ($offset = 0; $offset -lt $Bytes.Length; $offset += 1MB) {
            $count = [Math]::Min(1MB, $Bytes.Length - $offset)
            $hasher.AppendData($Bytes, $offset, $count)
            Invoke-LuaScannerHeartbeat
        }
        [Convert]::ToHexString($hasher.GetHashAndReset()).ToLowerInvariant()
    }
    finally { $hasher.Dispose() }
}

function Add-LuaToken {
    param(
        [Collections.Generic.List[object]] $Tokens,
        [string] $Type,
        [string] $Text,
        [int] $Start
    )
    $Tokens.Add([pscustomobject]@{ type = $Type; text = $Text; start = $Start; length = $Text.Length })
}

function Test-LuaWhitespace {
    param([char] $Character)
    # LuaJIT's character table is ASCII, independent of .NET/Unicode categories.
    $Character -eq ' ' -or ([int]$Character -ge 9 -and [int]$Character -le 13)
}

function Get-LuaTokens {
    param([Parameter(Mandatory)][AllowEmptyString()][string] $Text)
    $tokens = [Collections.Generic.List[object]]::new()
    $longCommentPattern = [regex]::new('\G--\[(=*)\[')
    $longStringPattern = [regex]::new('\G\[(=*)\[')
    $hexNumberPattern = [regex]::new('\G0_*[xX]')
    $index = 0
    while ($index -lt $Text.Length) {
        Invoke-LuaScannerProgressHeartbeat
        $character = $Text[$index]
        if (Test-LuaWhitespace $character) { $index++; continue }

        if ($character -eq '-' -and ($index + 1) -lt $Text.Length -and $Text[$index + 1] -eq '-') {
            $longComment = $longCommentPattern.Match($Text, $index)
            if ($longComment.Success) {
                $closing = ']' + $longComment.Groups[1].Value + ']'
                $closingIndex = Find-LuaDelimiterIndex -Text $Text -Delimiter $closing -StartIndex ($index + $longComment.Length)
                if ($closingIndex -lt 0) { throw "lexical_error_unterminated_long_comment at character $index." }
                $index = $closingIndex + $closing.Length
            }
            else {
                while ($index -lt $Text.Length -and $Text[$index] -notin @([char]10, [char]13)) {
                    Invoke-LuaScannerProgressHeartbeat
                    $index++
                }
            }
            continue
        }

        if ($character -in @('"', "'")) {
            $start = $index
            $quote = $character
            $index++
            $closed = $false
            while ($index -lt $Text.Length) {
                Invoke-LuaScannerProgressHeartbeat
                if ($Text[$index] -eq '\') {
                    $index++
                    if ($index -ge $Text.Length) { break }
                    $escaped = $Text[$index]
                    $index++
                    if ($escaped -ceq 'z') {
                        while ($index -lt $Text.Length -and (Test-LuaWhitespace $Text[$index])) {
                            Invoke-LuaScannerProgressHeartbeat
                            $index++
                        }
                    }
                    elseif ($escaped -in @([char]10, [char]13) -and $index -lt $Text.Length -and
                        $Text[$index] -in @([char]10, [char]13) -and $Text[$index] -ne $escaped) { $index++ }
                    continue
                }
                if ($Text[$index] -in @([char]10, [char]13)) {
                    throw "lexical_error_unterminated_quoted_string at character $start (unescaped newline)."
                }
                if ($Text[$index] -eq $quote) {
                    $index++
                    $closed = $true
                    break
                }
                $index++
            }
            if (-not $closed) { throw "lexical_error_unterminated_quoted_string at character $start." }
            $literal = $Text.Substring($start, $index - $start)
            # Validate escapes in every literal, including otherwise ignored fields.
            # Plain strings were fully checked above; avoid decoding large values twice.
            if ($literal.Contains('\')) { $null = ConvertFrom-LuaKeyString -Literal $literal }
            Add-LuaToken -Tokens $tokens -Type 'string' -Text $literal -Start $start
            continue
        }

        if ($character -eq '[') {
            $longString = $longStringPattern.Match($Text, $index)
            if ($longString.Success) {
                $start = $index
                $closing = ']' + $longString.Groups[1].Value + ']'
                $closingIndex = Find-LuaDelimiterIndex -Text $Text -Delimiter $closing -StartIndex ($index + $longString.Length)
                if ($closingIndex -lt 0) { throw "lexical_error_unterminated_long_string at character $start." }
                $index = $closingIndex + $closing.Length
                Add-LuaToken -Tokens $tokens -Type 'string' -Text $Text.Substring($start, $index - $start) -Start $start
                continue
            }
            if (($index + 1) -lt $Text.Length -and $Text[$index + 1] -ceq '=') {
                throw "lexical_error_invalid_long_delimiter at character $index."
            }
        }

        if ($character -cmatch '[A-Za-z_\u0080-\uffff]') {
            $start = $index
            $index++
            while ($index -lt $Text.Length -and $Text[$index] -cmatch '[A-Za-z0-9_\u0080-\uffff]') {
                Invoke-LuaScannerProgressHeartbeat
                $index++
            }
            Add-LuaToken -Tokens $tokens -Type 'identifier' -Text $Text.Substring($start, $index - $start) -Start $start
            continue
        }

        if ($character -cmatch '[0-9]' -or ($character -ceq '.' -and ($index + 1) -lt $Text.Length -and $Text[$index + 1] -cmatch '[0-9]')) {
            $start = $index
            $exponent = if ($hexNumberPattern.Match($Text, $start).Success) { 'p' } else { 'e' }
            $previous = $character
            while ($index -lt $Text.Length -and ($Text[$index] -cmatch '[A-Za-z0-9._\u0080-\uffff]' -or
                ($Text[$index] -in @('+', '-') -and [string]::Equals([string]$previous, $exponent, [StringComparison]::OrdinalIgnoreCase)))) {
                Invoke-LuaScannerProgressHeartbeat
                if ($Text[$index] -cne '_') { $previous = $Text[$index] }
                $index++
            }
            $numeral = $Text.Substring($start, $index - $start)
            $digits = $numeral.Replace('_', '')
            if ($digits -cnotmatch '\A(?:(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?|0[xX](?:[0-9a-fA-F]+(?:\.[0-9a-fA-F]*)?|\.[0-9a-fA-F]+)(?:[pP][+-]?[0-9]+)?)\z') {
                throw "lexical_error_invalid_or_unsupported_number at character $start."
            }
            Add-LuaToken -Tokens $tokens -Type 'number' -Text $numeral -Start $start
            continue
        }

        $operatorLength = 1
        foreach ($candidateLength in @(3, 2)) {
            if (($index + $candidateLength) -le $Text.Length -and @('...', '..', '==', '~=', '<=', '>=', '//', '<<', '>>', '::').Contains($Text.Substring($index, $candidateLength))) {
                $operatorLength = $candidateLength
                break
            }
        }
        Add-LuaToken -Tokens $tokens -Type 'symbol' -Text $Text.Substring($index, $operatorLength) -Start $index
        $index += $operatorLength
    }
    @($tokens)
}

function Get-IoDofileLoaderCallCount {
    param([object[]] $Tokens)
    $count = 0
    for ($index = 0; $index -le ($Tokens.Count - 4); $index++) {
        Invoke-LuaScannerProgressHeartbeat
        if ($Tokens[$index].type -ceq 'identifier' -and [string]::Equals($Tokens[$index].text, 'mod') -and
            [string]::Equals($Tokens[$index + 1].text, ':') -and
            $Tokens[$index + 2].type -ceq 'identifier' -and [string]::Equals($Tokens[$index + 2].text, 'io_dofile') -and
            [string]::Equals($Tokens[$index + 3].text, '(')) {
            $count++
        }
    }
    $count
}

function Test-IoDofileOnlyLoaderTokens {
    param([object[]] $Tokens)
    if ($Tokens.Count -eq 0) { return $false }
    $index = 0
    $localName = $null
    if ($Tokens.Count -ge 5 -and
        $Tokens[0].type -ceq 'identifier' -and [string]::Equals($Tokens[0].text, 'local') -and
        $Tokens[1].type -ceq 'identifier' -and [string]::Equals($Tokens[2].text, '=') -and
        [string]::Equals($Tokens[3].text, '{') -and [string]::Equals($Tokens[4].text, '}')) {
        $localName = [string]$Tokens[1].text
        $index = 5
        if ($index -lt $Tokens.Count -and [string]::Equals($Tokens[$index].text, ';')) { $index++ }
    }

    $callCount = 0
    while (($index + 5) -lt $Tokens.Count -and
        $Tokens[$index].type -ceq 'identifier' -and [string]::Equals($Tokens[$index].text, 'mod') -and
        [string]::Equals($Tokens[$index + 1].text, ':') -and
        $Tokens[$index + 2].type -ceq 'identifier' -and [string]::Equals($Tokens[$index + 2].text, 'io_dofile') -and
        [string]::Equals($Tokens[$index + 3].text, '(') -and
        $Tokens[$index + 4].type -ceq 'string' -and
        [string]::Equals($Tokens[$index + 5].text, ')')) {
        Invoke-LuaScannerProgressHeartbeat
        $callCount++
        $index += 6
        if ($index -lt $Tokens.Count -and [string]::Equals($Tokens[$index].text, ';')) { $index++ }
    }
    if ($callCount -eq 0) { return $false }

    if ($null -ne $localName) {
        if (($index + 1) -ge $Tokens.Count -or
            $Tokens[$index].type -cne 'identifier' -or -not [string]::Equals($Tokens[$index].text, 'return') -or
            $Tokens[$index + 1].type -cne 'identifier' -or -not [string]::Equals($Tokens[$index + 1].text, $localName)) {
            return $false
        }
        $index += 2
        if ($index -lt $Tokens.Count -and [string]::Equals($Tokens[$index].text, ';')) { $index++ }
    }
    $index -eq $Tokens.Count
}

function ConvertFrom-LuaKeyString {
    param([string] $Literal, [switch] $RequireUtf8, [switch] $AsByteIdentity)
    if ($Literal.StartsWith('[', [StringComparison]::Ordinal)) {
        $longString = [regex]::Match($Literal, '^\[(=*)\[(.*)\]\1\]$', [Text.RegularExpressions.RegexOptions]::Singleline)
        if (-not $longString.Success) { throw 'Lua long-string key literal is malformed.' }
        $content = $longString.Groups[2].Value
        if ($content.StartsWith(([string][char]13 + [string][char]10), [StringComparison]::Ordinal) -or
            $content.StartsWith(([string][char]10 + [string][char]13), [StringComparison]::Ordinal)) { $content = $content.Substring(2) }
        elseif ($content.StartsWith([string][char]10, [StringComparison]::Ordinal) -or $content.StartsWith([string][char]13, [StringComparison]::Ordinal)) { $content = $content.Substring(1) }
        $content = $content -replace '\r\n|\n\r|\r|\n', [string][char]10
        if ($AsByteIdentity) { return [Convert]::ToHexString([Text.Encoding]::UTF8.GetBytes($content)) }
        return $content
    }
    $content = $Literal.Substring(1, $Literal.Length - 2)
    $encoding = [Text.UTF8Encoding]::new($false, $true)
    $bytes = [Collections.Generic.List[byte]]::new()
    for ($index = 0; $index -lt $content.Length; $index++) {
        Invoke-LuaScannerProgressHeartbeat
        if ($content[$index] -ne '\') {
            $characterLength = if ([char]::IsHighSurrogate($content[$index]) -and ($index + 1) -lt $content.Length -and
                [char]::IsLowSurrogate($content[$index + 1])) { 2 } else { 1 }
            $bytes.AddRange($encoding.GetBytes($content.Substring($index, $characterLength)))
            $index += $characterLength - 1
            continue
        }
        if (($index + 1) -ge $content.Length) { throw 'lexical_error_invalid_escape: Lua key string ends with an incomplete escape.' }
        $index++
        $escaped = $content[$index]
        if ($escaped -cmatch '[0-9]') {
            $digitStart = $index
            $digitEnd = $index
            while (($digitEnd + 1) -lt $content.Length -and ($digitEnd - $digitStart) -lt 2 -and $content[$digitEnd + 1] -cmatch '[0-9]') { $digitEnd++ }
            $value = [int]$content.Substring($digitStart, $digitEnd - $digitStart + 1)
            if ($value -gt 255) { throw 'lexical_error_invalid_escape: Lua decimal key escape exceeds one byte.' }
            $bytes.Add([byte]$value)
            $index = $digitEnd
            continue
        }
        switch -CaseSensitive -Regex ($escaped) {
            '\Aa\z' { $bytes.Add(7) }
            '\Ab\z' { $bytes.Add(8) }
            '\Af\z' { $bytes.Add(12) }
            '\An\z' { $bytes.Add(10) }
            '\Ar\z' { $bytes.Add(13) }
            '\At\z' { $bytes.Add(9) }
            '\Av\z' { $bytes.Add(11) }
            '\A\\\z' { $bytes.Add(92) }
            '\A"\z' { $bytes.Add(34) }
            "\A'\z" { $bytes.Add(39) }
            '\A\n\z' {
                if (($index + 1) -lt $content.Length -and $content[$index + 1] -eq [string][char]13) { $index++ }
                $bytes.Add(10)
            }
            '\A\r\z' {
                if (($index + 1) -lt $content.Length -and $content[$index + 1] -eq [string][char]10) { $index++ }
                $bytes.Add(10)
            }
            '\Az\z' {
                while (($index + 1) -lt $content.Length -and (Test-LuaWhitespace $content[$index + 1])) {
                    $index++
                    Invoke-LuaScannerProgressHeartbeat
                }
            }
            '\Ax\z' {
                if (($index + 2) -ge $content.Length -or $content.Substring($index + 1, 2) -notmatch '^[0-9A-Fa-f]{2}$') {
                    throw 'lexical_error_invalid_escape: Lua hexadecimal key escape must contain exactly two digits.'
                }
                $bytes.Add([Convert]::ToByte($content.Substring($index + 1, 2), 16))
                $index += 2
            }
            '\Au\z' {
                if (($index + 2) -ge $content.Length -or $content[$index + 1] -cne '{') {
                    throw 'lexical_error_invalid_escape: Lua Unicode key escape is malformed.'
                }
                $unicodeStart = $index + 2
                $unicodeEnd = $unicodeStart
                while ($unicodeEnd -lt $content.Length -and $content[$unicodeEnd] -match '[0-9A-Fa-f]') {
                    Invoke-LuaScannerProgressHeartbeat
                    $unicodeEnd++
                }
                if ($unicodeEnd -eq $unicodeStart -or $unicodeEnd -ge $content.Length -or $content[$unicodeEnd] -cne '}') {
                    throw 'lexical_error_invalid_escape: Lua Unicode key escape is malformed.'
                }
                try { $codePoint = [Convert]::ToUInt32($content.Substring($unicodeStart, $unicodeEnd - $unicodeStart), 16) }
                catch { throw 'lexical_error_invalid_escape: Lua Unicode key escape is outside the valid scalar range.' }
                if ($codePoint -gt 0x10FFFF -or ($codePoint -ge 0xD800 -and $codePoint -le 0xDFFF)) {
                    throw 'lexical_error_invalid_escape: Lua Unicode key escape is outside the valid scalar range.'
                }
                $bytes.AddRange($encoding.GetBytes([char]::ConvertFromUtf32($codePoint)))
                $index = $unicodeEnd
            }
            default { throw "lexical_error_invalid_escape: Unsupported Lua key string escape: \$escaped" }
        }
    }
    if ($AsByteIdentity) { return [Convert]::ToHexString($bytes.ToArray()) }
    try { $encoding.GetString($bytes.ToArray()) }
    catch {
        if ($RequireUtf8) { throw 'Reviewed terminology requires a Lua literal that decodes as UTF-8.' }
        '@bytes:' + [Convert]::ToHexString($bytes.ToArray()).ToLowerInvariant()
    }
}

function Get-CanonicalTokenText {
    param([object[]] $Tokens, [int] $StartIndex, [int] $EndIndex, [switch] $IncludeTokenBoundaries)
    if ($EndIndex -lt $StartIndex) { return '' }
    $builder = [Text.StringBuilder]::new()
    for ($index = $StartIndex; $index -le $EndIndex; $index++) {
        $token = [string]$Tokens[$index].text
        if ($IncludeTokenBoundaries) { $null = $builder.Append($token.Length).Append(':') }
        $null = $builder.Append($token)
        Invoke-LuaScannerProgressHeartbeat
    }
    $builder.ToString()
}

function Get-CanonicalLuaPreludeText {
    param([object[]] $Tokens, [int] $End, $Layout)
    $builder = [Text.StringBuilder]::new()
    for ($index = 0; $index -le $End; $index++) {
        Invoke-LuaScannerProgressHeartbeat
        $token = $Tokens[$index]
        if ($token.text -ceq ';' -and $Layout.depths.ContainsKey($index) -and $Layout.depths[$index] -eq 0 -and
            ($index + 1) -lt $Tokens.Count -and $Tokens[$index + 1].type -ceq 'identifier' -and
            $Tokens[$index + 1].text -cnotin @('and', 'or')) {
            # The next token starts a statement. Preserve table separators and
            # semicolons that could disambiguate a parenthesized call.
            continue
        }
        if ($token.type -ceq 'string') {
            $literal = [string]$token.text
            $value = if ($literal[0] -ne '[' -and -not $literal.Contains('\')) {
                [Convert]::ToHexString([Text.Encoding]::UTF8.GetBytes($literal.Substring(1, $literal.Length - 2)))
            }
            else { ConvertFrom-LuaKeyString $literal -AsByteIdentity }
            $null = $builder.Append('s').Append($value.Length).Append(':').Append($value)
        }
        else {
            $null = $builder.Append('t').Append($token.text.Length).Append(':').Append($token.text)
        }
    }
    $builder.ToString()
}

function Get-MatchingTokenIndex {
    param([object[]] $Tokens, [int] $StartIndex, [string] $Open, [string] $Close, [switch] $AllowUnmatched)
    $depth = 0
    for ($index = $StartIndex; $index -lt $Tokens.Count; $index++) {
        Invoke-LuaScannerProgressHeartbeat
        if ([string]::Equals($Tokens[$index].text, $Open)) { $depth++ }
        elseif ([string]::Equals($Tokens[$index].text, $Close)) {
            $depth--
            if ($depth -eq 0) { return $index }
        }
    }
    if ($AllowUnmatched) { return -1 }
    throw "Unmatched Lua token $Open at token index $StartIndex."
}

function Get-LuaKey {
    param([object[]] $Tokens, [int] $StartIndex, [int] $EndIndex)
    if ($StartIndex -eq $EndIndex -and $Tokens[$StartIndex].type -eq 'identifier') {
        return [string]$Tokens[$StartIndex].text
    }
    if ([string]::Equals($Tokens[$StartIndex].text, '[') -and [string]::Equals($Tokens[$EndIndex].text, ']')) {
        if (($EndIndex - $StartIndex) -eq 2 -and $Tokens[$StartIndex + 1].type -eq 'string') {
            return ConvertFrom-LuaKeyString -Literal ([string]$Tokens[$StartIndex + 1].text)
        }
        return '[' + (Get-CanonicalTokenText -Tokens $Tokens -StartIndex ($StartIndex + 1) -EndIndex ($EndIndex - 1)) + ']'
    }
    $null
}

function Get-LuaUtf8ByteCount {
    param([string] $Text, [int] $StartIndex, [int] $CharacterCount)
    if ($StartIndex -lt 0 -or $CharacterCount -lt 0 -or ($StartIndex + $CharacterCount) -gt $Text.Length) {
        throw 'Lua UTF-8 byte-count range escapes the source text.'
    }
    $encoding = [Text.UTF8Encoding]::new($false, $true)
    $total = [int64]0
    $offset = $StartIndex
    $remaining = $CharacterCount
    while ($remaining -gt 0) {
        $count = [Math]::Min(1MB, $remaining)
        if ($count -lt $remaining -and [char]::IsHighSurrogate($Text[$offset + $count - 1]) -and
            [char]::IsLowSurrogate($Text[$offset + $count])) {
            $count--
        }
        $total += $encoding.GetByteCount($Text, $offset, $count)
        $offset += $count
        $remaining -= $count
        Invoke-LuaScannerHeartbeat
    }
    $total
}

function ConvertTo-Utf8ByteOffset {
    param([string] $Text, [int] $CharacterIndex, [int] $BomLength)
    $BomLength + (Get-LuaUtf8ByteCount -Text $Text -StartIndex 0 -CharacterCount $CharacterIndex)
}

function Get-LuaTokenAnalysisCache {
    param([object[]] $Tokens)
    $entry = $null
    if (-not $script:luaTokenAnalysisCache.TryGetValue($Tokens, [ref]$entry)) {
        $entry = @{ identifiers = [Collections.Generic.Dictionary[string,bool]]::new([StringComparer]::Ordinal); bindingsComputed = $false; bindings = @() }
        $script:luaTokenAnalysisCache.Add($Tokens, $entry)
    }
    return $entry
}

function Test-LuaIdentifierIsOnlyCalled {
    param([object[]] $Tokens, [string] $Name)
    $cache = Get-LuaTokenAnalysisCache -Tokens $Tokens
    if (-not $cache.identifiers.ContainsKey($Name)) {
        $cache.identifiers[$Name] = Test-LuaIdentifierIsOnlyCalledUncached -Tokens $Tokens -Name $Name
    }
    return $cache.identifiers[$Name]
}

function Test-LuaIdentifierIsOnlyCalledUncached {
    param([object[]] $Tokens, [string] $Name)
    $seen = $false
    for ($index = 0; $index -lt $Tokens.Count; $index++) {
        Invoke-LuaScannerProgressHeartbeat
        if ($Tokens[$index].type -cne 'identifier' -or -not [string]::Equals($Tokens[$index].text, $Name)) { continue }
        $previous = if ($index -gt 0) { [string]$Tokens[$index - 1].text } else { $null }
        $next = if (($index + 1) -lt $Tokens.Count) { [string]$Tokens[$index + 1].text } else { $null }
        if (-not $seen -and [string]::Equals($previous, 'local') -and [string]::Equals($next, '=') -and
            ($index + 2) -lt $Tokens.Count -and $Tokens[$index + 2].type -ceq 'identifier' -and
            [string]::Equals($Tokens[$index + 2].text, $Name)) {
            # A call, member, or operator following the RHS would change the alias value.
            if (($index + 3) -lt $Tokens.Count) {
                $afterAlias = $Tokens[$index + 3]
                if (-not [string]::Equals($afterAlias.text, ';') -and
                    ($afterAlias.type -cne 'identifier' -or @('and', 'or').Contains($afterAlias.text))) {
                    return $false
                }
            }
            $seen = $true
            $index += 2
            continue
        }
        if (-not [string]::Equals($next, '(') -or @('function', '.', ':').Contains($previous)) { return $false }
        $seen = $true
    }
    $true
}

function Test-DirectLocalizeCallRange {
    param([object[]] $Tokens, [int] $StartIndex, [int] $EndIndex)
    if (($EndIndex - $StartIndex) -lt 2 -or
        $Tokens[$StartIndex].type -cne 'identifier' -or -not [string]::Equals($Tokens[$StartIndex].text, 'Localize') -or
        -not [string]::Equals($Tokens[$StartIndex + 1].text, '(') -or -not [string]::Equals($Tokens[$EndIndex].text, ')')) {
        return $false
    }
    (Get-MatchingTokenIndex -Tokens $Tokens -StartIndex ($StartIndex + 1) -Open '(' -Close ')') -eq $EndIndex
}

function Test-DirectLocalizeCall {
    param([object[]] $Tokens, [int] $StartIndex, [int] $EndIndex)
    if (-not (Test-LuaIdentifierIsOnlyCalled -Tokens $Tokens -Name 'Localize')) { return $false }
    Test-DirectLocalizeCallRange -Tokens $Tokens -StartIndex $StartIndex -EndIndex $EndIndex
}

function Test-LuaTextUtilsLocalizeToUpperCallRange {
    param([object[]] $Tokens, [int] $StartIndex, [int] $EndIndex, [string] $Name)
    if ($StartIndex -lt 0 -or $EndIndex -ge $Tokens.Count -or ($EndIndex - $StartIndex) -ne 5 -or
        $Tokens[$StartIndex].type -cne 'identifier' -or -not [string]::Equals($Tokens[$StartIndex].text, $Name, [StringComparison]::Ordinal) -or
        -not [string]::Equals($Tokens[$StartIndex + 1].text, '.') -or
        $Tokens[$StartIndex + 2].type -cne 'identifier' -or -not [string]::Equals($Tokens[$StartIndex + 2].text, 'localize_to_upper', [StringComparison]::Ordinal) -or
        -not [string]::Equals($Tokens[$StartIndex + 3].text, '(') -or $Tokens[$StartIndex + 4].type -cne 'string' -or
        -not [string]::Equals($Tokens[$EndIndex].text, ')') -or
        ($StartIndex -gt 0 -and [string]::Equals($Tokens[$StartIndex - 1].text, 'function'))) {
        return $false
    }
    (Get-MatchingTokenIndex -Tokens $Tokens -StartIndex ($StartIndex + 3) -Open '(' -Close ')') -eq $EndIndex
}

function Test-LuaTextUtilsRequireBinding {
    param([object[]] $Tokens, [int] $NameIndex, $Layout)
    if ($NameIndex -lt 1 -or ($NameIndex + 5) -ge $Tokens.Count -or
        -not $Layout.depths.ContainsKey($NameIndex - 1) -or $Layout.depths[$NameIndex - 1] -ne 0 -or
        -not [string]::Equals($Tokens[$NameIndex - 1].text, 'local') -or
        -not [string]::Equals($Tokens[$NameIndex + 1].text, '=') -or
        $Tokens[$NameIndex + 2].type -cne 'identifier' -or -not [string]::Equals($Tokens[$NameIndex + 2].text, 'require') -or
        -not [string]::Equals($Tokens[$NameIndex + 3].text, '(') -or $Tokens[$NameIndex + 4].type -cne 'string') {
        return $false
    }
    if (-not [string]::Equals($Tokens[$NameIndex + 5].text, ')') -or
        (Get-MatchingTokenIndex -Tokens $Tokens -StartIndex ($NameIndex + 3) -Open '(' -Close ')') -ne ($NameIndex + 5)) {
        return $false
    }
    if (($NameIndex + 6) -lt $Tokens.Count) {
        $next = $Tokens[$NameIndex + 6]
        $statementKeywords = @('local', 'return', 'function', 'if', 'for', 'while', 'do', 'repeat', 'goto', 'break')
        if ($next.text -cne ';' -and
            -not ($next.type -ceq 'identifier' -and $next.text -cnotin @('and', 'or', 'not', 'end', 'else', 'elseif', 'then', 'until', 'in', 'true', 'false', 'nil')) -and
            $next.text -cnotin $statementKeywords) { return $false }
    }
    try { [string]::Equals((ConvertFrom-LuaKeyString -Literal ([string]$Tokens[$NameIndex + 4].text)), 'scripts/utilities/ui/text', [StringComparison]::Ordinal) }
    catch { $false }
}

function Get-LuaVerifiedTextUtilsBindings {
    param([object[]] $Tokens)
    $cache = Get-LuaTokenAnalysisCache -Tokens $Tokens
    if (-not $cache.bindingsComputed) {
        $cache.bindings = @(Get-LuaVerifiedTextUtilsBindingsUncached -Tokens $Tokens)
        $cache.bindingsComputed = $true
    }
    return $cache.bindings
}

function Get-LuaVerifiedTextUtilsBindingsUncached {
    param([object[]] $Tokens)
    $environmentEscapeIdentifiers = @('package', '_G', '_ENV', 'setfenv', 'getfenv', 'debug', 'rawset', 'loadstring', 'load', 'dofile', 'module', 'loadfile')
    for ($index = 0; $index -lt $Tokens.Count; $index++) {
        if ($Tokens[$index].type -cne 'identifier' -or
            $environmentEscapeIdentifiers -cnotcontains [string]$Tokens[$index].text) { continue }
        if ($index -gt 0 -and [string]::Equals($Tokens[$index - 1].text, '.')) { continue }
        return @()
    }
    for ($index = 0; $index -lt $Tokens.Count; $index++) {
        if ($Tokens[$index].type -cne 'identifier' -or
            -not [string]::Equals($Tokens[$index].text, 'require', [StringComparison]::Ordinal)) { continue }
        if (($index + 3) -ge $Tokens.Count -or
            -not [string]::Equals($Tokens[$index + 1].text, '(') -or
            $Tokens[$index + 2].type -cne 'string' -or
            -not [string]::Equals($Tokens[$index + 3].text, ')') -or
            (Get-MatchingTokenIndex -Tokens $Tokens -StartIndex ($index + 1) -Open '(' -Close ')') -ne ($index + 3)) {
            return @()
        }
    }
    $pathCount = 0
    foreach ($token in $Tokens) {
        if ($token.type -cne 'string') { continue }
        try {
            if ([string]::Equals((ConvertFrom-LuaKeyString -Literal ([string]$token.text)), 'scripts/utilities/ui/text', [StringComparison]::Ordinal)) { $pathCount++ }
        } catch { continue }
        if ($pathCount -gt 1) { return @() }
    }
    if ($pathCount -ne 1) { return @() }
    if (-not (Test-LuaIdentifierIsOnlyCalled -Tokens $Tokens -Name 'require')) { return @() }
    $layout = Get-LuaStatementLayout -Tokens $Tokens
    $bindings = [Collections.Generic.List[string]]::new()
    for ($index = 1; $index -lt ($Tokens.Count - 5); $index++) {
        Invoke-LuaScannerProgressHeartbeat
        if ($Tokens[$index].type -cne 'identifier' -or
            -not (Test-LuaTextUtilsRequireBinding -Tokens $Tokens -NameIndex $index -Layout $layout)) { continue }
        $name = [string]$Tokens[$index].text
        $valid = $true
        for ($useIndex = 0; $useIndex -lt $Tokens.Count; $useIndex++) {
            if ($Tokens[$useIndex].type -cne 'identifier' -or
                -not [string]::Equals($Tokens[$useIndex].text, $name, [StringComparison]::Ordinal)) { continue }
            if ($useIndex -eq $index) { continue }
            if ($useIndex -lt $index) {
                $valid = $false
                break
            }
            if ($useIndex -gt 0 -and [string]::Equals($Tokens[$useIndex - 1].text, '.')) { continue }
            if (-not (Test-LuaTextUtilsLocalizeToUpperCallRange -Tokens $Tokens -StartIndex $useIndex -EndIndex ($useIndex + 5) -Name $name)) {
                $valid = $false
                break
            }
        }
        if ($valid -and -not $bindings.Contains($name)) { $bindings.Add($name) }
    }
    $bindings.ToArray()
}

function Test-NeutralLuaStringLiteral {
    param([object[]] $Tokens, [int] $StartIndex, [int] $EndIndex)
    if ($StartIndex -ne $EndIndex -or $Tokens[$StartIndex].type -cne 'string') { return $false }
    try { $content = ConvertFrom-LuaKeyString -Literal ([string]$Tokens[$StartIndex].text) }
    catch { return $false }
    [regex]::Replace($content, $script:luaFormatSpecifier, '') -notmatch '[\p{L}\p{N}]'
}

function Test-LuaLocaleKeyLiteral {
    param([string] $Literal)
    try { $key = ConvertFrom-LuaKeyString -Literal $Literal }
    catch { return $false }
    [bool]($key -cmatch '\Aloc_[A-Za-z0-9_]+\z')
}

function Get-FullyLocaleResolvedExpressionPart {
    param([object[]] $Tokens, [int] $StartIndex, [int] $EndIndex, [int] $Depth, [string[]] $TextUtilsBindings)
    if ($StartIndex -gt $EndIndex -or $Depth -gt 256) {
        return [pscustomobject]@{ valid = $false; hasLocalize = $false }
    }

    while ($StartIndex -lt $EndIndex -and [string]::Equals($Tokens[$StartIndex].text, '(')) {
        $matchingIndex = Get-MatchingTokenIndex -Tokens $Tokens -StartIndex $StartIndex -Open '(' -Close ')' -AllowUnmatched
        if ($matchingIndex -ne $EndIndex) { break }
        $StartIndex++
        $EndIndex--
    }

    if (($EndIndex - $StartIndex) -eq 3 -and $Tokens[$StartIndex + 2].type -ceq 'string' -and
        (Test-DirectLocalizeCallRange -Tokens $Tokens -StartIndex $StartIndex -EndIndex $EndIndex)) {
        if (Test-LuaLocaleKeyLiteral -Literal ([string]$Tokens[$StartIndex + 2].text)) {
            return [pscustomobject]@{ valid = $true; hasLocalize = $true }
        }
        return [pscustomobject]@{ valid = $false; hasLocalize = $false }
    }
    if (($EndIndex - $StartIndex) -eq 5 -and $TextUtilsBindings.Count -gt 0) {
        foreach ($name in $TextUtilsBindings) {
            if (Test-LuaTextUtilsLocalizeToUpperCallRange -Tokens $Tokens -StartIndex $StartIndex -EndIndex $EndIndex -Name $name) {
                if (Test-LuaLocaleKeyLiteral -Literal ([string]$Tokens[$StartIndex + 4].text)) {
                    return [pscustomobject]@{ valid = $true; hasLocalize = $true }
                }
                return [pscustomobject]@{ valid = $false; hasLocalize = $false }
            }
        }
    }
    if (Test-NeutralLuaStringLiteral -Tokens $Tokens -StartIndex $StartIndex -EndIndex $EndIndex) {
        return [pscustomobject]@{ valid = $true; hasLocalize = $false }
    }

    $segments = [Collections.Generic.List[object]]::new()
    $segmentStart = $StartIndex
    $parenthesisDepth = 0
    $bracketDepth = 0
    $braceDepth = 0
    for ($index = $StartIndex; $index -le $EndIndex; $index++) {
        Invoke-LuaScannerProgressHeartbeat
        $token = [string]$Tokens[$index].text
        switch -CaseSensitive -Regex ($token) {
            '\A\(\z' { $parenthesisDepth++ }
            '\A\)\z' { $parenthesisDepth-- }
            '\A\[\z' { $bracketDepth++ }
            '\A\]\z' { $bracketDepth-- }
            '\A\{\z' { $braceDepth++ }
            '\A\}\z' { $braceDepth-- }
        }
        if ($parenthesisDepth -lt 0 -or $bracketDepth -lt 0 -or $braceDepth -lt 0) {
            return [pscustomobject]@{ valid = $false; hasLocalize = $false }
        }
        if ([string]::Equals($token, '..') -and $parenthesisDepth -eq 0 -and $bracketDepth -eq 0 -and $braceDepth -eq 0) {
            if ($index -eq $segmentStart) { return [pscustomobject]@{ valid = $false; hasLocalize = $false } }
            $segments.Add([pscustomobject]@{ start = $segmentStart; end = $index - 1 })
            $segmentStart = $index + 1
        }
    }
    if ($parenthesisDepth -ne 0 -or $bracketDepth -ne 0 -or $braceDepth -ne 0 -or
        $segments.Count -eq 0 -or $segmentStart -gt $EndIndex) {
        return [pscustomobject]@{ valid = $false; hasLocalize = $false }
    }
    $segments.Add([pscustomobject]@{ start = $segmentStart; end = $EndIndex })

    $hasLocalize = $false
    foreach ($segment in $segments) {
        $result = Get-FullyLocaleResolvedExpressionPart -Tokens $Tokens -StartIndex $segment.start -EndIndex $segment.end -Depth ($Depth + 1) -TextUtilsBindings $TextUtilsBindings
        if (-not $result.valid) { return [pscustomobject]@{ valid = $false; hasLocalize = $false } }
        $hasLocalize = $hasLocalize -or $result.hasLocalize
    }
    [pscustomobject]@{ valid = $true; hasLocalize = $hasLocalize }
}

function Test-FullyLocaleResolvedExpression {
    param([object[]] $Tokens, [int] $StartIndex, [int] $EndIndex)
    if (-not (Test-LuaIdentifierIsOnlyCalled -Tokens $Tokens -Name 'Localize')) { return $false }
    $textUtilsBindings = @(Get-LuaVerifiedTextUtilsBindings -Tokens $Tokens)
    $result = Get-FullyLocaleResolvedExpressionPart -Tokens $Tokens -StartIndex $StartIndex -EndIndex $EndIndex -Depth 0 -TextUtilsBindings $textUtilsBindings
    [bool]($result.valid -and $result.hasLocalize)
}

function Test-LuaTableFieldAssignment {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Text,
        [Parameter(Mandatory)][string] $Key,
        [scriptblock] $HeartbeatAction
    )
    if ([string]::IsNullOrWhiteSpace($Key)) { throw 'Lua table field key cannot be empty.' }
    $previousHeartbeatAction = $script:luaScannerHeartbeatAction
    $previousHeartbeatProgress = $script:luaScannerHeartbeatProgress
    $script:luaScannerHeartbeatAction = $HeartbeatAction
    $script:luaScannerHeartbeatProgress = [int64]0
    try {
        $tokens = @(Get-LuaTokens -Text $Text)
        $braceDepth = 0
        for ($index = 0; $index -lt $tokens.Count; $index++) {
            Invoke-LuaScannerProgressHeartbeat
            $token = [string]$tokens[$index].text
            if ([string]::Equals($token, '{')) { $braceDepth++; continue }
            if ([string]::Equals($token, '}')) { if ($braceDepth -gt 0) { $braceDepth-- }; continue }
            if ($braceDepth -eq 0) { continue }
            $previous = if ($index -gt 0) { [string]$tokens[$index - 1].text } else { $null }
            if (-not @('{', ',', ';').Contains($previous)) { continue }
            if ($tokens[$index].type -ceq 'identifier' -and [string]::Equals($token, $Key) -and
                ($index + 1) -lt $tokens.Count -and [string]::Equals($tokens[$index + 1].text, '=')) {
                return $true
            }
            if ([string]::Equals($token, '[') -and ($index + 3) -lt $tokens.Count -and
                $tokens[$index + 1].type -ceq 'string' -and [string]::Equals($tokens[$index + 2].text, ']') -and
                [string]::Equals($tokens[$index + 3].text, '=') -and
                [string]::Equals((ConvertFrom-LuaKeyString -Literal ([string]$tokens[$index + 1].text)), $Key)) {
                return $true
            }
        }
        $false
    }
    finally {
        $script:luaScannerHeartbeatAction = $previousHeartbeatAction
        $script:luaScannerHeartbeatProgress = $previousHeartbeatProgress
    }
}

function New-ExpressionRecord {
    param(
        [string] $Text,
        [object[]] $Tokens,
        [Collections.IDictionary] $Field,
        [int] $BomLength,
        [switch] $KnownStringLiteral,
        $GeneratedBinding
    )
    $valueStart = [int]$Tokens[$Field.valueStartIndex].start
    $lastToken = $Tokens[$Field.valueEndIndex]
    $valueEnd = [int]$lastToken.start + [int]$lastToken.length
    $fieldStart = [int]$Tokens[$Field.fieldStartIndex].start
    $fieldEnd = $valueEnd
    $separatorStart = $null
    $separatorLength = 0
    if ($null -ne $Field.separatorIndex) {
        $separatorToken = $Tokens[[int]$Field.separatorIndex]
        $separatorStart = ConvertTo-Utf8ByteOffset -Text $Text -CharacterIndex ([int]$separatorToken.start) -BomLength $BomLength
        $separatorLength = Get-LuaUtf8ByteCount -Text ([string]$separatorToken.text) -StartIndex 0 -CharacterCount ([int]$separatorToken.length)
        $fieldEnd = [int]$separatorToken.start + [int]$separatorToken.length
    }
    $record = [ordered]@{
        raw = $Text.Substring($valueStart, $valueEnd - $valueStart)
        requiresPreludeReview = -not $KnownStringLiteral -and (Test-LuaExpressionNeedsPreludeReview $Tokens $Field.valueStartIndex $Field.valueEndIndex $GeneratedBinding)
        canonical = Get-CanonicalTokenText -Tokens $Tokens -StartIndex $Field.valueStartIndex -EndIndex $Field.valueEndIndex
        isDirectLocalizeCall = -not $KnownStringLiteral -and (Test-DirectLocalizeCall -Tokens $Tokens -StartIndex $Field.valueStartIndex -EndIndex $Field.valueEndIndex)
        isFullyLocaleResolvedExpression = -not $KnownStringLiteral -and (Test-FullyLocaleResolvedExpression -Tokens $Tokens -StartIndex $Field.valueStartIndex -EndIndex $Field.valueEndIndex)
        startByte = ConvertTo-Utf8ByteOffset -Text $Text -CharacterIndex $valueStart -BomLength $BomLength
        lengthByte = Get-LuaUtf8ByteCount -Text $Text -StartIndex $valueStart -CharacterCount ($valueEnd - $valueStart)
        fieldStartByte = ConvertTo-Utf8ByteOffset -Text $Text -CharacterIndex $fieldStart -BomLength $BomLength
        fieldLengthByte = Get-LuaUtf8ByteCount -Text $Text -StartIndex $fieldStart -CharacterCount ($fieldEnd - $fieldStart)
        separatorStartByte = $separatorStart
        separatorLengthByte = $separatorLength
    }
    if (-not $KnownStringLiteral) {
        $constant = Get-LuaConstantNumericConcatenation $Tokens $Field.valueStartIndex $Field.valueEndIndex
        if ($null -ne $constant) { $record.constantValue = $constant.value }
    }
    $record
}

function Get-LuaConstantNumericConcatenation {
    param([object[]] $Tokens, [int] $Start, [int] $End)
    if ($End - $Start -lt 2) { return }
    $expectOperand = $true
    $depth = 0
    $hasNumber = $false
    $hasConcat = $false
    $value = [Text.StringBuilder]::new()
    for ($i = $Start; $i -le $End; $i++) {
        Invoke-LuaScannerProgressHeartbeat
        $token = $Tokens[$i]
        if ($expectOperand) {
            if ([string]::Equals($token.text, '(')) { $depth++; continue }
            if ($token.type -ceq 'string') {
                try { $null = $value.Append((ConvertFrom-LuaKeyString $token.text -RequireUtf8)) }
                catch { return }
            }
            elseif ($token.type -ceq 'number' -and $token.text -cmatch '\A[0-9]{1,14}\z') {
                # These unsigned decimal integers are exact doubles and fit
                # LuaJIT's 14-digit conversion without exponent notation.
                $hasNumber = $true
                $digits = $token.text.TrimStart('0')
                $null = $value.Append($(if ($digits.Length) { $digits } else { '0' }))
            }
            else { return }
            $expectOperand = $false
        }
        elseif ([string]::Equals($token.text, '..')) { $hasConcat = $true; $expectOperand = $true }
        elseif ([string]::Equals($token.text, ')') -and $depth -gt 0) { $depth-- }
        else { return }
    }
    if (-not $expectOperand -and $depth -eq 0 -and $hasNumber -and $hasConcat) {
        [pscustomobject]@{ value = $value.ToString() }
    }
}

function Test-LuaLocaleFieldKey {
    param([string] $Key)
    # A short key such as "id" may be either a locale or ordinary metadata.
    # Only explicitly recognized locale names are proven here.
    $Key -cin @('en', 'zh-cn', 'zh-tw')
}

function Get-LuaNamedConstructorFields {
    param([object[]] $Tokens, [int] $Open, [int] $Close)
    $fields = [Collections.Generic.List[object]]::new()
    $position = $Open + 1
    while ($position -lt $Close) {
        Invoke-LuaScannerProgressHeartbeat
        if ($Tokens[$position].text -cin @(',', ';')) { $position++; continue }
        $key = $null; $value = $position
        if ($Tokens[$position].type -ceq 'identifier' -and ($position + 1) -lt $Close -and $Tokens[$position + 1].text -ceq '=') {
            $key = [string]$Tokens[$position].text; $value = $position + 2
        }
        elseif ($Tokens[$position].text -ceq '[') {
            $keyEnd = Get-MatchingTokenIndex $Tokens $position '[' ']' -AllowUnmatched
            if ($keyEnd -lt 0 -or $keyEnd -ge $Close) { return }
            if (($keyEnd + 1) -lt $Close -and $Tokens[$keyEnd + 1].text -ceq '=') {
                if ($keyEnd -eq ($position + 2) -and $Tokens[$position + 1].type -ceq 'string') {
                    $key = Get-LuaKey $Tokens $position $keyEnd
                }
                $value = $keyEnd + 2
            }
        }
        if ($value -ge $Close) { return }
        $end = Get-LuaTableElementEnd $Tokens $value $Close
        if ($end -lt $value -or $end -ge $Close) { return }
        $fields.Add([pscustomobject]@{ key = $key; start = $value; end = $end })
        $position = $end + 2
    }
    ,@($fields)
}

function Test-LuaStaticStringExpression {
    param([object[]] $Tokens, [int] $Start, [int] $End, $Bindings, [switch] $AllowLocalize, [switch] $AllowLanguageLocalize)
    $references = [Collections.Generic.List[int]]::new()
    $expectOperand = $true; $depth = 0; $concat = $false; $localizeCount = 0
    for ($i = $Start; $i -le $End; $i++) {
        Invoke-LuaScannerProgressHeartbeat
        $token = $Tokens[$i]
        if ($expectOperand) {
            if ($token.text -ceq '(') { $depth++; continue }
            if ($token.type -ceq 'string') { $expectOperand = $false; continue }
            if (($AllowLocalize -or $AllowLanguageLocalize) -and $token.text -ceq 'Localize' -and ($i + 3) -le $End -and
                $Tokens[$i + 1].text -ceq '(' -and $Tokens[$i + 2].type -ceq 'string' -and $Tokens[$i + 3].text -ceq ')' -and
                (Test-LuaIdentifierIsOnlyCalled $Tokens 'Localize')) {
                $validKey = if ($AllowLanguageLocalize) { (ConvertFrom-LuaKeyString $Tokens[$i + 2].text) -cmatch '^loc_' }
                    else { Test-LuaLocaleKeyLiteral $Tokens[$i + 2].text }
                if (-not $validKey) { return }
                $localizeCount++
                if (-not $AllowLanguageLocalize -and $localizeCount -gt 1) { return }
                $i += 3; $expectOperand = $false; continue
            }
            if ($token.type -cne 'identifier' -or -not $Bindings.ContainsKey([string]$token.text)) { return }
            $binding = $Bindings[[string]$token.text]
            if ($binding.kind -ceq 'table') {
                if (($i + 2) -gt $End -or $Tokens[$i + 1].text -cne '.' -or
                    $Tokens[$i + 2].type -cne 'identifier' -or -not $binding.members.Contains([string]$Tokens[$i + 2].text)) { return }
                $references.Add($i); $i += 2
            }
            else { $references.Add($i) }
            $expectOperand = $false
        }
        elseif ($token.text -ceq '..') { $concat = $true; $expectOperand = $true }
        elseif ($token.text -ceq ')' -and $depth -gt 0) { $depth-- }
        else { return }
    }
    if ($expectOperand -or $depth -ne 0 -or (($references.Count -gt 0 -or $localizeCount -gt 0) -and -not $concat)) { return }
    [pscustomobject]@{ references = @($references); concat = $concat }
}

function Get-LuaStaticConstantBindings {
    param([object[]] $Tokens)
    $cache = Get-LuaTokenAnalysisCache $Tokens
    if ($cache.ContainsKey('staticConstants')) { return $cache.staticConstants }
    $bindings = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $occurrences = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $layout = Get-LuaStatementLayout $Tokens
    for ($i = 0; $i -lt $Tokens.Count; $i++) {
        Invoke-LuaScannerProgressHeartbeat
        if ($Tokens[$i].type -ceq 'identifier') {
            $name = [string]$Tokens[$i].text
            if (-not $occurrences.ContainsKey($name)) { $occurrences[$name] = [Collections.Generic.List[int]]::new() }
            $occurrences[$name].Add($i)
        }
        if ($Tokens[$i].text -cne 'local' -or -not $layout.depths.ContainsKey($i) -or $layout.depths[$i] -ne 0 -or
            ($i + 3) -ge $Tokens.Count -or $Tokens[$i + 1].type -cne 'identifier' -or $Tokens[$i + 2].text -cne '=') { continue }
        $name = [string]$Tokens[$i + 1].text; $value = $i + 3; $end = $value
        $members = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $kind = $null
        if ($Tokens[$value].type -ceq 'string') { $kind = 'string' }
        elseif ($Tokens[$value].text -ceq '{') {
            $end = Get-MatchingTokenIndex $Tokens $value '{' '}' -AllowUnmatched
            if ($end -lt 0) { continue }
            $kind = 'table'; $position = $value + 1
            while ($position -lt $end) {
                if (($position + 2) -ge $end -or $Tokens[$position].type -cne 'identifier' -or
                    $Tokens[$position + 1].text -cne '=' -or $Tokens[$position + 2].type -cne 'string' -or
                    -not $members.Add([string]$Tokens[$position].text)) { $kind = $null; break }
                $position += 3
                if ($position -lt $end) {
                    if ($Tokens[$position].text -cnotin @(',', ';')) { $kind = $null; break }
                    $position++
                }
            }
        }
        if ($kind -and (Test-LuaTableStatementBoundary $Tokens $end)) {
            if ($bindings.ContainsKey($name)) { $bindings.Remove($name) | Out-Null; continue }
            $bindings.Add($name, [pscustomobject]@{ kind = $kind; declaration = $i + 1; members = $members })
        }
    }
    # A use is allowed only in a complete, statically proven named field value.
    # Recompute after removing any binding, so a bad operand invalidates its peers.
    do {
        $allowed = [Collections.Generic.HashSet[int]]::new()
        for ($i = 0; $i -lt $Tokens.Count; $i++) {
            if ($Tokens[$i].text -cne '{') { continue }
            $close = Get-MatchingTokenIndex $Tokens $i '{' '}' -AllowUnmatched
            if ($close -lt 0) { continue }
            $fields = Get-LuaNamedConstructorFields $Tokens $i $close
            foreach ($field in $fields) {
                if ($null -eq $field.key) { continue }
                $allowCall = (Test-LuaLocaleFieldKey $field.key) -and $field.key -cnotin @('en', 'zh-tw')
                $languageCall = $field.key -cin @('en', 'zh-tw')
                $proof = Test-LuaStaticStringExpression $Tokens $field.start $field.end $bindings -AllowLocalize:$allowCall -AllowLanguageLocalize:$languageCall
                if ($null -ne $proof -and $proof.concat) { foreach ($reference in $proof.references) { $null = $allowed.Add($reference) } }
            }
        }
        $removed = $false
        foreach ($name in @($bindings.Keys)) {
            $declaration = $bindings[$name].declaration
            foreach ($index in $occurrences[$name]) {
                if ($index -eq $declaration) { continue }
                if ($index -lt $declaration -or -not $allowed.Contains($index)) {
                    $null = $bindings.Remove($name); $removed = $true; break
                }
            }
        }
    } while ($removed)
    $cache.staticConstants = $bindings
    return $bindings
}

function Test-LuaProvenStaticStringExpression {
    param([object[]] $Tokens, [int] $Start, [int] $End, [switch] $AllowLocalize, [switch] $AllowLanguageLocalize)
    if ($Start -eq $End -and $Tokens[$Start].type -ceq 'string') { return $true }
    $needsBindings = $false
    for ($i = $Start; $i -le $End; $i++) {
        if ($Tokens[$i].type -ceq 'identifier' -and
            -not (($AllowLocalize -or $AllowLanguageLocalize) -and $Tokens[$i].text -ceq 'Localize')) { $needsBindings = $true; break }
    }
    $bindings = if ($needsBindings) { Get-LuaStaticConstantBindings $Tokens }
        else { ,([Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)) }
    $null -ne (Test-LuaStaticStringExpression $Tokens $Start $End $bindings -AllowLocalize:$AllowLocalize -AllowLanguageLocalize:$AllowLanguageLocalize)
}

function Test-LuaFieldsNeedConstantPreludeReview {
    param([object[]] $Tokens, [object[]] $Fields)
    foreach ($field in $Fields) {
        $start = [int]$field.valueStartIndex; $end = [int]$field.valueEndIndex
        if (-not @($Tokens[$start..$end] | Where-Object { $_.text -ceq '..' }).Count -or
            -not @($Tokens[$start..$end] | Where-Object { $_.type -ceq 'identifier' -and $_.text -cne 'Localize' }).Count) { continue }
        $language = $field.key -cin @('en', 'zh-tw')
        $otherLocale = -not $language -and (Test-LuaLocaleFieldKey $field.key)
        $proof = Test-LuaStaticStringExpression $Tokens $start $end (Get-LuaStaticConstantBindings $Tokens) `
            -AllowLocalize:$otherLocale -AllowLanguageLocalize:$language
        if ($null -ne $proof -and $proof.references.Count -gt 0) { return $true }
    }
    $false
}

function Test-LuaStringFormatBinding {
    param([object[]] $Tokens)
    for ($i = 0; $i -lt ($Tokens.Count - 1); $i++) {
        Invoke-LuaScannerProgressHeartbeat
        if ($Tokens[$i].type -ceq 'identifier' -and [string]::Equals($Tokens[$i].text, 'string') -and
            (($i -gt 0 -and @('local', 'function', ',').Contains($Tokens[$i - 1].text)) -or
                [string]::Equals($Tokens[$i + 1].text, '=') -or
                (($i + 3) -lt $Tokens.Count -and [string]::Equals($Tokens[$i + 3].text, '=')))) { return $false }
    }
    $true
}

function Test-LuaLanguageExpression {
    param([object[]] $Tokens, [int] $Start, [int] $End, $GeneratedBinding, [int] $Depth = 0)
    if ($Start -gt $End -or $Depth -gt 128) { return $false }
    if ($Depth -eq 0 -and $null -ne (Get-LuaConstantNumericConcatenation $Tokens $Start $End)) { return $true }
    if ($Depth -eq 0 -and @($Tokens[$Start..$End] | Where-Object { $_.text -ceq '..' }).Count -gt 0 -and
        @($Tokens[$Start..$End] | Where-Object { $_.type -ceq 'identifier' -and $_.text -cne 'Localize' }).Count -gt 0 -and
        (Test-LuaProvenStaticStringExpression $Tokens $Start $End -AllowLanguageLocalize)) { return $true }
    $position = $Start
    while ($position -le $End) {
        $token = $Tokens[$position]
        if ($token.type -ceq 'string') { $position++ }
        elseif ([string]::Equals($token.text, '(')) {
            $close = Get-MatchingTokenIndex $Tokens $position '(' ')' -AllowUnmatched
            if ($close -lt 0 -or $close -gt $End -or -not (Test-LuaLanguageExpression $Tokens ($position + 1) ($close - 1) $GeneratedBinding ($Depth + 1))) { return $false }
            $position = $close + 1
        }
        elseif ($token.type -ceq 'identifier' -and -not @('nil', 'true', 'false', 'function').Contains($token.text)) {
            $call = $position + 1
            if ($token.text -ceq 'mod' -and ($call + 1) -le $End -and
                $Tokens[$call].text -ceq ':' -and $Tokens[$call + 1].text -ceq 'localize') {
                $call += 2
                if ($call -gt $End -or $Tokens[$call].text -cne '(') { return $false }
            }
            while (($call + 1) -le $End -and [string]::Equals($Tokens[$call].text, '.') -and $Tokens[$call + 1].type -ceq 'identifier') { $call += 2 }
            if ($call -gt $End -or -not [string]::Equals($Tokens[$call].text, '(')) { return $false }
            $close = Get-MatchingTokenIndex $Tokens $call '(' ')' -AllowUnmatched
            if ($close -lt 0 -or $close -gt $End) { return $false }
            $name = Get-CanonicalTokenText $Tokens $position ($call - 1)
            if ([string]::Equals($name, 'Localize')) {
                if (($close - $position) -ne 3 -or $Tokens[$position + 2].type -cne 'string' -or
                    (ConvertFrom-LuaKeyString $Tokens[$position + 2].text) -cnotmatch '^loc_' -or
                    -not (Test-LuaIdentifierIsOnlyCalled $Tokens 'Localize')) { return $false }
            }
            elseif ([string]::Equals($name, 'mod:localize')) {
                # This remains an opaque call; execution must bind the resulting
                # symbol before it can serve as translation evidence.
                if (($close - $call) -ne 2 -or $Tokens[$call + 1].type -cne 'string') { return $false }
            }
            elseif ([string]::Equals($name, 'tostring')) {
                if ($null -eq $GeneratedBinding -or -not [string]::Equals($GeneratedBinding.kind, 'numeric-loop') -or
                    $GeneratedBinding['tostringBindingProven'] -ne $true -or ($close - $call) -ne 2 -or
                    -not [string]::Equals($Tokens[$call + 1].text, $GeneratedBinding.parameter)) { return $false }
            }
            else {
                if ([string]::Equals($name, 'string.format') -and -not (Test-LuaStringFormatBinding $Tokens)) { return $false }
                # Opaque helper calls retain the InterT35 syntax contract only.
                # Every argument must be a scalar/reference or another supported
                # string expression; constructors, operators and closures cannot hide writes.
                $arg = $call + 1
                while ($arg -lt $close) {
                    $argEnd = Get-LuaTableElementEnd $Tokens $arg $close
                    $scalar = $arg -eq $argEnd -and ($Tokens[$arg].type -cin @('string', 'number', 'identifier')) -and
                        -not @('function', 'return', 'end').Contains($Tokens[$arg].text)
                    if (-not $scalar -and -not (Test-LuaLanguageExpression $Tokens $arg $argEnd $GeneratedBinding ($Depth + 1))) { return $false }
                    $arg = $argEnd + 2
                }
            }
            $position = $close + 1
        }
        else { return $false }
        if ($position -gt $End) { return $true }
        if (-not [string]::Equals($Tokens[$position].text, '..')) { return $false }
        $position++
    }
    $false
}

function Test-LuaExpressionNeedsPreludeReview {
    param([object[]] $Tokens, [int] $Start, [int] $End, $GeneratedBinding)
    # Literals, concatenation and unshadowed built-ins have no opaque callee.
    # Unknown identifiers (also arguments/constants) require prelude comparison.
    for ($i = $Start; $i -le $End; $i++) {
        if ($Tokens[$i].type -cne 'identifier' -or @('true', 'false', 'nil').Contains($Tokens[$i].text)) { continue }
        if ($null -ne $GeneratedBinding -and [string]::Equals($GeneratedBinding.kind, 'numeric-loop') -and
            $GeneratedBinding['tostringBindingProven'] -eq $true -and [string]::Equals($Tokens[$i].text, 'tostring') -and
            ($i + 3) -le $End -and [string]::Equals($Tokens[$i + 1].text, '(') -and
            [string]::Equals($Tokens[$i + 2].text, $GeneratedBinding.parameter) -and [string]::Equals($Tokens[$i + 3].text, ')')) { $i += 3; continue }
        if ([string]::Equals($Tokens[$i].text, 'Localize') -and (Test-LuaIdentifierIsOnlyCalled $Tokens 'Localize') -and
            ($i + 3) -le $End -and [string]::Equals($Tokens[$i + 1].text, '(') -and
            $Tokens[$i + 2].type -ceq 'string' -and [string]::Equals($Tokens[$i + 3].text, ')')) { $i += 3; continue }
        if ([string]::Equals($Tokens[$i].text, 'string') -and ($i + 3) -le $End -and
            [string]::Equals($Tokens[$i + 1].text, '.') -and [string]::Equals($Tokens[$i + 2].text, 'format') -and [string]::Equals($Tokens[$i + 3].text, '(')) {
            # Reject any local rebinding/member write anywhere in the document.
            $shadow = $false
            for ($j = 0; $j -lt ($Tokens.Count - 1); $j++) {
                if ([string]::Equals($Tokens[$j].text, 'string') -and $Tokens[$j].type -ceq 'identifier' -and
                    (($j -gt 0 -and @('local', 'function').Contains($Tokens[$j - 1].text)) -or
                        [string]::Equals($Tokens[$j + 1].text, '=') -or
                        (($j + 3) -lt $Tokens.Count -and [string]::Equals($Tokens[$j + 3].text, '=')))) { $shadow = $true }
            }
            if (-not $shadow) { $i += 2; continue }
        }
        return $true
    }
    $false
}

function Test-LuaPureCall {
    param([object[]] $Tokens, [int] $Start, [int] $Open, [int] $Close, $GeneratedBinding)
    if ($Open -eq ($Start + 1) -and ($Close - $Open) -eq 2) {
        $argument = $Tokens[$Open + 1]
        if ([string]::Equals($Tokens[$Start].text, 'Localize') -and $argument.type -ceq 'string') {
            return (ConvertFrom-LuaKeyString $argument.text) -cmatch '^loc_' -and (Test-LuaIdentifierIsOnlyCalled $Tokens 'Localize')
        }
        if ([string]::Equals($Tokens[$Start].text, 'tostring')) {
            return $null -ne $GeneratedBinding -and $GeneratedBinding.kind -ceq 'numeric-loop' -and
                $GeneratedBinding['tostringBindingProven'] -eq $true -and [string]::Equals($argument.text, $GeneratedBinding.parameter)
        }
    }
    if ($Open -ne ($Start + 3) -or -not (Test-LuaExactTokens $Tokens $Start ($Open - 1) 'string.format') -or
        ($Close - $Open) -lt 2 -or $Tokens[$Open + 1].type -cne 'string') { return $false }
    for ($i = $Open + 2; $i -lt $Close; $i += 2) {
        Invoke-LuaScannerProgressHeartbeat
        if ($i + 1 -ge $Close -or $Tokens[$i].text -cne ',') { return $false }
        $argument = $Tokens[$i + 1]
        if ($argument.type -cnotin @('string', 'number') -and $argument.text -cnotin @('true', 'false', 'nil')) { return $false }
    }
    # The document-level prerequisite proof also rejects shadowing across scopes.
    Test-LuaStringFormatBinding $Tokens
}

function Add-LuaCalls {
    param([object[]] $Tokens, [int] $Start, [int] $End, [string] $Destination,
        [Collections.Generic.SortedDictionary[int, object]] $Calls, $GeneratedBinding, [switch] $WholeExpression)
    $hasCall = $false
    $hasOpaqueCall = $false
    for ($i = $Start; $i -lt $End; $i++) {
        Invoke-LuaScannerProgressHeartbeat
        if ($Tokens[$i].type -cne 'identifier' -or ($i -gt $Start -and $Tokens[$i - 1].text -cin @('.', ':'))) { continue }
        $open = $i + 1
        while (($open + 1) -lt $End -and $Tokens[$open].text -cin @('.', ':') -and $Tokens[$open + 1].type -ceq 'identifier') { $open += 2 }
        if ($open -ge $End -or $Tokens[$open].text -cne '(') { continue }
        $close = Get-MatchingTokenIndex $Tokens $open '(' ')'
        if ($close -le $End) {
            $isOpaque = -not (Test-LuaPureCall $Tokens $i $open $close $GeneratedBinding)
            if ($WholeExpression) {
                $hasCall = $true
                $hasOpaqueCall = $hasOpaqueCall -or $isOpaque
            }
            else {
                $Calls[$i] = [ordered]@{
                    destinations = @($Destination)
                    text = Get-CanonicalTokenText $Tokens $i $close -IncludeTokenBoundaries
                    isOpaque = $isOpaque
                }
            }
        }
        # Nested calls still determine opacity and are part of the recorded text.
        $i = $open
    }
    if ($hasCall) {
        $Calls[$Start] = [ordered]@{
            destinations = @($Destination)
            text = Get-CanonicalTokenText $Tokens $Start $End -IncludeTokenBoundaries
            isOpaque = $hasOpaqueCall
        }
    }
}

function Join-LuaContainerPath {
    param([string] $ContainerPath, [string] $Key)
    if ($Key.StartsWith('[', [StringComparison]::Ordinal)) { return $ContainerPath + $Key }
    $ContainerPath + '.' + $Key
}

function Test-LuaTableFieldStart {
    param([object[]] $Tokens, [int] $Index, [int] $CloseIndex)
    if ($Tokens[$Index].type -ceq 'identifier' -and ($Index + 1) -lt $CloseIndex -and
        [string]::Equals($Tokens[$Index + 1].text, '=')) {
        return $true
    }
    if (-not [string]::Equals($Tokens[$Index].text, '[')) { return $false }
    $keyEnd = Get-MatchingTokenIndex -Tokens $Tokens -StartIndex $Index -Open '[' -Close ']'
    ($keyEnd + 1) -lt $CloseIndex -and [string]::Equals($Tokens[$keyEnd + 1].text, '=')
}

function Test-LuaLocatorAncestor {
    param([string] $Path, [string] $Locator)

    [string]::Equals($Locator, $Path) -or $Locator.StartsWith($Path + '.', [StringComparison]::Ordinal) -or
        $Locator.StartsWith($Path + '[', [StringComparison]::Ordinal)
}

function Get-LuaTableElementEnd {
    param([object[]] $Tokens, [int] $StartIndex, [int] $CloseIndex)

    for ($index = $StartIndex; $index -lt $CloseIndex; $index++) {
        Invoke-LuaScannerProgressHeartbeat
        $token = [string]$Tokens[$index].text
        if (@(',', ';').Contains($token)) { return $index - 1 }
        if (@('(', '[', '{').Contains($token)) {
            $close = switch -CaseSensitive -Regex ($token) { '\A\(\z' { ')' } '\A\[\z' { ']' } '\A\{\z' { '}' } }
            $index = Get-MatchingTokenIndex -Tokens $Tokens -StartIndex $index -Open $token -Close $close
            if ($index -ge $CloseIndex) { return $CloseIndex }
        }
    }
    $CloseIndex - 1
}

function Test-ProvenLuaSourceFieldValue {
    param(
        [object[]] $Tokens, [int] $StartIndex, [int] $EndIndex, $GeneratedBinding,
        [switch] $LanguageFieldsInventoried, [int] $Depth = 0
    )

    if ($StartIndex -gt $EndIndex -or $Depth -gt 256) { return $false }
    # Only values on named paths visited by Read-LuaTable get the new grammar.
    if ($LanguageFieldsInventoried -and $null -ne (Get-LuaConstantNumericConcatenation $Tokens $StartIndex $EndIndex)) { return $true }
    $first = $Tokens[$StartIndex]
    if ($LanguageFieldsInventoried -and $first.text -cne '{' -and @($Tokens[$StartIndex..$EndIndex] | Where-Object { $_.text -ceq '..' }).Count -gt 0 -and
        @($Tokens[$StartIndex..$EndIndex] | Where-Object { $_.type -ceq 'identifier' }).Count -gt 0 -and
        (Test-LuaProvenStaticStringExpression $Tokens $StartIndex $EndIndex)) { return $true }
    # Expression proof is narrower than lexing: require the entire expression
    # to be one supported numeral and never join across whitespace/comments.
    if ($first.type -ceq 'number' -or [string]::Equals($first.text, '.')) {
        $numeral = [Text.StringBuilder]::new()
        for ($index = $StartIndex; $index -le $EndIndex; $index++) {
            Invoke-LuaScannerProgressHeartbeat
            if ($index -gt $StartIndex -and
                $Tokens[$index].start -ne ($Tokens[$index - 1].start + $Tokens[$index - 1].length)) { return $false }
            $null = $numeral.Append($Tokens[$index].text)
        }
        return $numeral.ToString() -cmatch '\A(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?\z|\A0[xX](?:[0-9a-fA-F]+(?:\.[0-9a-fA-F]*)?|\.[0-9a-fA-F]+)(?:[pP][+-]?[0-9]+)?\z'
    }
    if ($StartIndex -eq $EndIndex) {
        return $first.type -ceq 'string' -or @('true', 'false', 'nil').Contains($first.text)
    }
    if ([string]::Equals($first.text, '{')) {
        if ((Get-MatchingTokenIndex -Tokens $Tokens -StartIndex $StartIndex -Open '{' -Close '}') -ne $EndIndex) { return $false }
        $tableFields = if ($LanguageFieldsInventoried) { Get-LuaNamedConstructorFields $Tokens $StartIndex $EndIndex } else { @() }
        $isUnit = $LanguageFieldsInventoried -and @($tableFields | Where-Object { $_.key -cin @('en', 'zh-tw') }).Count -gt 0
        $counts = [Collections.Generic.Dictionary[string,int]]::new([StringComparer]::Ordinal)
        foreach ($tableField in $tableFields) {
            if ($null -eq $tableField.key) { continue }
            if (-not $counts.ContainsKey($tableField.key)) { $counts[$tableField.key] = 0 }
            $counts[$tableField.key]++
        }
        $position = $StartIndex + 1
        $keys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        while ($position -lt $EndIndex) {
            Invoke-LuaScannerProgressHeartbeat
            $key = $null
            $named = $false
            if ([string]::Equals($Tokens[$position].text, '[')) {
                $keyEnd = Get-MatchingTokenIndex -Tokens $Tokens -StartIndex $position -Open '[' -Close ']'
                if (($keyEnd + 1) -ge $EndIndex -or -not [string]::Equals($Tokens[$keyEnd + 1].text, '=') -or
                    $keyEnd -ne ($position + 2) -or $Tokens[$position + 1].type -cne 'string') { return $false }
                $key = Get-LuaKey -Tokens $Tokens -StartIndex $position -EndIndex $keyEnd
                $named = $true
                $position = $keyEnd + 2
            }
            elseif ($Tokens[$position].type -ceq 'identifier' -and ($position + 1) -lt $EndIndex -and [string]::Equals($Tokens[$position + 1].text, '=')) {
                $key = [string]$Tokens[$position].text
                $named = $true
                $position += 2
            }
            $valueEnd = Get-LuaTableElementEnd -Tokens $Tokens -StartIndex $position -CloseIndex $EndIndex
            if ($isUnit -and $named -and $counts[$key] -gt 1 -and $Tokens[$position].text -ceq '{') { return $false }
            if ($named -and -not $keys.Add($key) -and
                -not ($isUnit -and $key -cne 'zh-tw')) { return $false }
            if ($valueEnd -lt $position -or $valueEnd -ge $EndIndex) { return $false }
            if ($isUnit -and $named -and $counts[$key] -gt 1 -and (Test-LuaLocaleFieldKey $key) -and $key -cne 'zh-tw') {
                if (-not (Test-LuaProvenStaticStringExpression $Tokens $position $valueEnd -AllowLocalize:($key -cne 'en'))) { return $false }
                $position = $valueEnd + 2; continue
            }
            if ($isUnit -and $named -and $key -cnotin @('en', 'zh-tw') -and (Test-LuaLocaleFieldKey $key) -and
                (Test-LuaProvenStaticStringExpression $Tokens $position $valueEnd -AllowLocalize)) {
                $position = $valueEnd + 2; continue
            }
            # Only named language fields already visited by Read-LuaTable use
            # the localization-expression contract. Positional values and all
            # computed keys must independently satisfy this literal grammar.
            if (-not ($LanguageFieldsInventoried -and $named -and @('en', 'zh-tw').Contains($key)) -and
                -not (Test-ProvenLuaSourceFieldValue -Tokens $Tokens -StartIndex $position -EndIndex $valueEnd -GeneratedBinding $GeneratedBinding -LanguageFieldsInventoried:($LanguageFieldsInventoried -and $named) -Depth ($Depth + 1))) { return $false }
            $position = $valueEnd + 2
        }
        return $true
    }

    # Prove the entire string concatenation grammar, including grouped operands
    # and the numeric generator's proven tostring(parameter). Other calls,
    # identifiers and operators remain source gaps.
    $expectOperand = $true
    $parenDepth = 0
    for ($index = $StartIndex; $index -le $EndIndex; $index++) {
        Invoke-LuaScannerProgressHeartbeat
        $token = $Tokens[$index]
        if ($expectOperand) {
            if ($token.type -ceq 'string') { $expectOperand = $false }
            elseif ([string]::Equals($token.text, '(')) { $parenDepth++ }
            elseif ($null -ne $GeneratedBinding -and [string]::Equals($GeneratedBinding.kind, 'numeric-loop') -and
                $GeneratedBinding['tostringBindingProven'] -eq $true -and [string]::Equals($token.text, 'tostring') -and
                ($index + 3) -le $EndIndex -and [string]::Equals($Tokens[$index + 1].text, '(') -and
                [string]::Equals($Tokens[$index + 2].text, $GeneratedBinding.parameter) -and [string]::Equals($Tokens[$index + 3].text, ')')) {
                $index += 3
                $expectOperand = $false
            }
            else { return $false }
        }
        elseif ([string]::Equals($token.text, '..')) { $expectOperand = $true }
        elseif ([string]::Equals($token.text, ')') -and $parenDepth -gt 0) { $parenDepth-- }
        else { return $false }
    }
    -not $expectOperand -and $parenDepth -eq 0
}

function Read-LuaTable {
    param(
        [string] $Text,
        [object[]] $Tokens,
        [int] $OpenIndex,
        [string] $ContainerPath,
        [AllowNull()][string] $AssignedKey,
        [string] $SourceId,
        [Collections.Generic.List[object]] $Units,
        [int] $BomLength,
        [string] $RootKey,
        [Collections.Generic.List[object]] $SourceGaps,
        [Collections.Generic.List[string]] $KeyPaths,
        [string] $ReviewedPath,
        $GeneratedBinding,
        [Collections.Generic.List[object]] $NumericConcatenations,
        [Collections.Generic.SortedDictionary[int, object]] $Calls
    )
    $closeIndex = Get-MatchingTokenIndex -Tokens $Tokens -StartIndex $OpenIndex -Open '{' -Close '}'
    $fields = [Collections.Generic.List[object]]::new()
    $staticKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $duplicateFields = [Collections.Generic.List[object]]::new()
    $tablePath = if ([string]::IsNullOrWhiteSpace($AssignedKey)) { $ContainerPath } else { Join-LuaContainerPath -ContainerPath $ContainerPath -Key $AssignedKey }
    $reviewedKeys = if ($ReviewedPath -and (Test-LuaLocatorAncestor -Path $tablePath -Locator $ReviewedPath)) {
        ,([Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal))
    }
    $position = $OpenIndex + 1
    $listIndex = 0
    while ($position -lt $closeIndex) {
        Invoke-LuaScannerProgressHeartbeat
        while ($position -lt $closeIndex -and @(',', ';').Contains($Tokens[$position].text)) {
            $position++
            Invoke-LuaScannerProgressHeartbeat
        }
        if ($position -ge $closeIndex) { break }
        $fieldStart = $position
        $keyEnd = $position
        $equalsIndex = $null
        if ([string]::Equals($Tokens[$position].text, '[')) {
            $keyEnd = Get-MatchingTokenIndex -Tokens $Tokens -StartIndex $position -Open '[' -Close ']'
            if (($keyEnd + 1) -lt $closeIndex -and [string]::Equals($Tokens[$keyEnd + 1].text, '=')) { $equalsIndex = $keyEnd + 1 }
        }
        elseif ($Tokens[$position].type -eq 'identifier' -and ($position + 1) -lt $closeIndex -and [string]::Equals($Tokens[$position + 1].text, '=')) {
            $equalsIndex = $position + 1
        }

        if ($null -eq $equalsIndex) {
            $valueEnd = Get-LuaTableElementEnd -Tokens $Tokens -StartIndex $position -CloseIndex $closeIndex
            $listIndex++
            if ($null -ne $Calls) {
                Add-LuaCalls $Tokens $position $valueEnd "$tablePath[$listIndex]" $Calls $GeneratedBinding
            }
            if ($null -ne $SourceGaps -and
                -not (Test-ProvenLuaSourceFieldValue -Tokens $Tokens -StartIndex $position -EndIndex $valueEnd -GeneratedBinding $GeneratedBinding)) {
                $SourceGaps.Add([ordered]@{
                    key = $AssignedKey; containerPath = $tablePath; reason = 'unproven_source_field'
                    keyPath = if ([string]::Equals($tablePath, '$')) { $null } else { $tablePath }
                    startByte = ConvertTo-Utf8ByteOffset $Text $Tokens[$position].start $BomLength
                })
            }
            $position = $valueEnd + 2
            continue
        }
        if ($null -ne $SourceGaps -and [string]::Equals($Tokens[$fieldStart].text, '[') -and
            ($keyEnd -ne ($fieldStart + 2) -or $Tokens[$fieldStart + 1].type -cne 'string')) {
            $SourceGaps.Add([ordered]@{
                key = $AssignedKey; containerPath = $tablePath; reason = 'unproven_computed_key'
                keyPath = if ([string]::Equals($tablePath, '$')) { $null } else { $tablePath }
                startByte = ConvertTo-Utf8ByteOffset $Text $Tokens[$fieldStart].start $BomLength
            })
        }
        if ($null -ne $reviewedKeys -and [string]::Equals($Tokens[$fieldStart].text, '[') -and
            ($keyEnd -ne ($fieldStart + 2) -or $Tokens[$fieldStart + 1].type -cnotin @('string', 'number'))) {
            throw 'Reviewed terminology locator has an ambiguous computed Lua key.'
        }
        $key = Get-LuaKey -Tokens $Tokens -StartIndex $fieldStart -EndIndex $keyEnd
        # v2 retains the existing locator format only for unambiguous segments.
        # Reject decoded punctuation used by paths and unit identity separators.
        if ($null -ne $SourceGaps -and ($key -match '[.\[\]:\x00-\x1f]' -or [string]::IsNullOrWhiteSpace($key))) {
            $SourceGaps.Add([ordered]@{
                key = $key; containerPath = $tablePath; reason = 'ambiguous_key_path'
                keyPath = Join-LuaContainerPath $tablePath $key
                startByte = ConvertTo-Utf8ByteOffset $Text $Tokens[$fieldStart].start $BomLength
            })
        }
        if ($null -ne $KeyPaths) { $KeyPaths.Add((Join-LuaContainerPath $tablePath $key)) }
        if (-not $staticKeys.Add($key)) { $duplicateFields.Add([pscustomobject]@{ key = $key; fieldStartIndex = $fieldStart }) }
        if ([string]::IsNullOrWhiteSpace($key)) { $position = [int]$equalsIndex + 1; continue }
        if ($null -ne $reviewedKeys -and
            (Test-LuaLocatorAncestor -Path (Join-LuaContainerPath -ContainerPath $tablePath -Key $key) -Locator $ReviewedPath) -and
            -not $reviewedKeys.Add($key)) {
            throw 'Reviewed terminology locator is ambiguous because a Lua key is assigned more than once.'
        }
        $valueStart = [int]$equalsIndex + 1
        if ($valueStart -ge $closeIndex) { throw "Lua field $key has no value expression." }
        $braceDepth = 0; $parenDepth = 0; $bracketDepth = 0; $blockDepth = 0
        $valueEnd = $valueStart - 1
        $separatorIndex = $null
        for ($cursor = $valueStart; $cursor -le $closeIndex; $cursor++) {
            Invoke-LuaScannerProgressHeartbeat
            $token = [string]$Tokens[$cursor].text
            if ($cursor -eq $closeIndex -and $braceDepth -eq 0 -and $parenDepth -eq 0 -and $bracketDepth -eq 0 -and $blockDepth -eq 0) { break }
            if (@(',', ';').Contains($token) -and $braceDepth -eq 0 -and $parenDepth -eq 0 -and $bracketDepth -eq 0 -and $blockDepth -eq 0) {
                $separatorIndex = $cursor
                break
            }
            if ($cursor -gt $valueStart -and $braceDepth -eq 0 -and $parenDepth -eq 0 -and
                $bracketDepth -eq 0 -and $blockDepth -eq 0 -and
                (Test-LuaTableFieldStart -Tokens $Tokens -Index $cursor -CloseIndex $closeIndex)) {
                throw "Lua table field $key is missing a separator before the next field."
            }
            switch -CaseSensitive -Regex ($token) {
                '\A\{\z' { $braceDepth++ }
                '\A\}\z' { if ($braceDepth -gt 0) { $braceDepth-- } }
                '\A\(\z' { $parenDepth++ }
                '\A\)\z' { if ($parenDepth -gt 0) { $parenDepth-- } }
                '\A\[\z' { $bracketDepth++ }
                '\A\]\z' { if ($bracketDepth -gt 0) { $bracketDepth-- } }
                '\Afunction\z' { $blockDepth++ }
                '\Aif\z' { if ($blockDepth -gt 0) { $blockDepth++ } }
                '\Ado\z' { if ($blockDepth -gt 0) { $blockDepth++ } }
                '\Arepeat\z' { if ($blockDepth -gt 0) { $blockDepth++ } }
                '\Aend\z' { if ($blockDepth -gt 0) { $blockDepth-- } }
                '\Auntil\z' { if ($blockDepth -gt 0) { $blockDepth-- } }
            }
            $valueEnd = $cursor
        }
        if ($valueEnd -lt $valueStart) { throw "Lua field $key has an empty value expression." }
        $field = [ordered]@{
            key = $key
            fieldStartIndex = $fieldStart
            valueStartIndex = $valueStart
            valueEndIndex = $valueEnd
            separatorIndex = $separatorIndex
        }
        $fields.Add($field)

        if ([string]::Equals($Tokens[$valueStart].text, '{')) {
            $childRootKey = if ($AssignedKey) { $RootKey } else { $key }
            $null = Read-LuaTable -Text $Text -Tokens $Tokens -OpenIndex $valueStart -ContainerPath $tablePath -AssignedKey $key -SourceId $SourceId -Units $Units -BomLength $BomLength -RootKey $childRootKey -SourceGaps $SourceGaps -KeyPaths $KeyPaths -ReviewedPath $ReviewedPath -GeneratedBinding $GeneratedBinding -NumericConcatenations $NumericConcatenations -Calls $Calls
        }
        elseif ($null -ne $Calls) {
            Add-LuaCalls $Tokens $valueStart $valueEnd (Join-LuaContainerPath $tablePath $key) $Calls $GeneratedBinding -WholeExpression:($key -cin @('en', 'zh-tw'))
        }
        $position = if ($null -ne $separatorIndex) { [int]$separatorIndex + 1 } else { $valueEnd + 1 }
    }

    $isLocalizationUnit = -not [string]::IsNullOrWhiteSpace($AssignedKey) -and @($fields | Where-Object { @('en', 'zh-tw').Contains($_.key) }).Count -gt 0
    $fieldCounts = [Collections.Generic.Dictionary[string,int]]::new([StringComparer]::Ordinal)
    $tableValueKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($field in $fields) {
        if (-not $fieldCounts.ContainsKey($field.key)) { $fieldCounts[$field.key] = 0 }
        $fieldCounts[$field.key]++
        if ($Tokens[$field.valueStartIndex].text -ceq '{') { $null = $tableValueKeys.Add($field.key) }
    }
    if ($null -ne $SourceGaps) {
        foreach ($duplicate in $duplicateFields) {
            if ($isLocalizationUnit -and $duplicate.key -cne 'zh-tw' -and -not $tableValueKeys.Contains($duplicate.key)) { continue }
            $SourceGaps.Add([ordered]@{
                key = $duplicate.key; containerPath = $tablePath; reason = 'duplicate_static_key'
                keyPath = Join-LuaContainerPath $tablePath $duplicate.key
                startByte = ConvertTo-Utf8ByteOffset $Text $Tokens[$duplicate.fieldStartIndex].start $BomLength
            })
        }
        if (-not $isLocalizationUnit -and $AssignedKey -and (@($fields | Where-Object { [string]::Equals($_.key, 'zh-cn') }).Count -gt 0 -or
            ($fields.Count -eq 0 -and ($OpenIndex + 1) -lt $closeIndex -and $Tokens[$OpenIndex + 1].type -ceq 'string'))) {
            $SourceGaps.Add([ordered]@{
                key = $AssignedKey; containerPath = $ContainerPath; reason = 'unmapped_language_table'
                keyPath = $tablePath
                startByte = ConvertTo-Utf8ByteOffset $Text $Tokens[$OpenIndex].start $BomLength
            })
        }
        foreach ($field in $fields) {
            # Language expressions are accounted for by the unit scanner. Other
            # children still need proof, even when this table is itself a unit.
            if ($isLocalizationUnit -and $fieldCounts[$field.key] -gt 1 -and (Test-LuaLocaleFieldKey $field.key) -and $field.key -cne 'zh-tw') {
                if (-not (Test-LuaProvenStaticStringExpression $Tokens $field.valueStartIndex $field.valueEndIndex -AllowLocalize:($field.key -cne 'en'))) {
                    $SourceGaps.Add([ordered]@{
                        key = $field.key; containerPath = $tablePath; reason = 'unproven_source_field'
                        keyPath = Join-LuaContainerPath $tablePath $field.key
                        startByte = ConvertTo-Utf8ByteOffset $Text $Tokens[$field.fieldStartIndex].start $BomLength
                    })
                }
                continue
            }
            if (@('en', 'zh-tw').Contains($field.key)) {
                if (-not (Test-LuaLanguageExpression $Tokens $field.valueStartIndex $field.valueEndIndex $GeneratedBinding)) {
                    $SourceGaps.Add([ordered]@{
                        key = $field.key; containerPath = $tablePath; reason = 'unproven_language_expression'
                        keyPath = Join-LuaContainerPath $tablePath $field.key
                        startByte = ConvertTo-Utf8ByteOffset $Text $Tokens[$field.fieldStartIndex].start $BomLength
                    })
                }
                continue
            }
            if ($isLocalizationUnit -and (Test-LuaLocaleFieldKey $field.key) -and
                (Test-LuaProvenStaticStringExpression $Tokens $field.valueStartIndex $field.valueEndIndex -AllowLocalize)) { continue }
            if ($null -ne $NumericConcatenations) {
                $constant = Get-LuaConstantNumericConcatenation $Tokens $field.valueStartIndex $field.valueEndIndex
                if ($null -ne $constant) {
                    $NumericConcatenations.Add([ordered]@{
                        key = $field.key; value = $constant.value
                        startByte = ConvertTo-Utf8ByteOffset $Text $Tokens[$field.valueStartIndex].start $BomLength
                    })
                    continue
                }
            }
            if (Test-ProvenLuaSourceFieldValue -Tokens $Tokens -StartIndex $field.valueStartIndex -EndIndex $field.valueEndIndex -GeneratedBinding $GeneratedBinding -LanguageFieldsInventoried) { continue }
            $SourceGaps.Add([ordered]@{
                key = $field.key; containerPath = $ContainerPath; reason = 'unproven_source_field'
                keyPath = Join-LuaContainerPath $tablePath $field.key
                startByte = ConvertTo-Utf8ByteOffset $Text $Tokens[$field.fieldStartIndex].start $BomLength
            })
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($AssignedKey)) {
        $sourceFields = @($fields | Where-Object { [string]::Equals($_.key, 'en') })
        $zhTwFields = @($fields | Where-Object { [string]::Equals($_.key, 'zh-tw') })
        if ($zhTwFields.Count -gt 1) {
            $Units.Add([pscustomobject]@{
                sourceId = $SourceId; containerPath = $ContainerPath; key = $AssignedKey; blockedReason = 'duplicate_language_field'
                sourceExpression = $null; zhTwExpression = $null; tableOpenByte = $null; tableCloseByte = $null; rootKey = $RootKey
            })
        }
        elseif ($sourceFields.Count -ge 1 -or $zhTwFields.Count -eq 1) {
            $closeToken = $Tokens[$closeIndex]
            if ($sourceFields.Count -gt 1) {
                $cache = Get-LuaTokenAnalysisCache $Tokens
                if (-not $cache.ContainsKey('duplicateEnglishFields')) { $cache.duplicateEnglishFields = [Collections.Generic.HashSet[int]]::new() }
                foreach ($sourceField in $sourceFields[0..($sourceFields.Count - 2)]) {
                    $index = [int]$sourceField.fieldStartIndex
                    if ($Tokens[$index].text -ceq '[') { $index++ }
                    $null = $cache.duplicateEnglishFields.Add($index)
                }
            }
            $sourceExpression = if ($sourceFields.Count -ge 1) {
                New-ExpressionRecord -Text $Text -Tokens $Tokens -Field $sourceFields[-1] -BomLength $BomLength -GeneratedBinding $GeneratedBinding
            } else { $null }
            $zhTwExpression = if ($zhTwFields.Count -eq 1) {
                New-ExpressionRecord -Text $Text -Tokens $Tokens -Field $zhTwFields[0] -BomLength $BomLength -GeneratedBinding $GeneratedBinding
            } else { $null }
            # Keep the existing prelude comparison when another field (including
            # an overwritten English value) depends on a newly proven local.
            if ($null -ne $sourceExpression -and -not $sourceExpression.requiresPreludeReview -and
                ($null -eq $zhTwExpression -or -not $zhTwExpression.requiresPreludeReview) -and
                (Test-LuaFieldsNeedConstantPreludeReview $Tokens @($fields))) {
                $sourceExpression.requiresPreludeReview = $true
            }
            $Units.Add([pscustomobject]@{
                sourceId = $SourceId
                containerPath = $ContainerPath
                key = $AssignedKey
                rootKey = $RootKey
                blockedReason = if ($sourceFields.Count -eq 0) { 'missing_en_source_expression' } else { $null }
                sourceExpression = $sourceExpression
                zhTwExpression = $zhTwExpression
                tableOpenByte = ConvertTo-Utf8ByteOffset -Text $Text -CharacterIndex ([int]$Tokens[$OpenIndex].start) -BomLength $BomLength
                tableCloseByte = ConvertTo-Utf8ByteOffset -Text $Text -CharacterIndex ([int]$closeToken.start) -BomLength $BomLength
            })
        }
    }
    $closeIndex
}

# Track statement blocks outside table constructors, indices, and argument lists.
# The supported generators each have an explicit token shape checked against these boundaries.
function Get-LuaStatementLayout {
    param([object[]] $Tokens)
    $depths = [Collections.Generic.Dictionary[int, int]]::new()
    $closes = [Collections.Generic.Dictionary[int, int]]::new()
    $blocks = [Collections.Generic.Stack[int]]::new()
    $outerReturns = [Collections.Generic.List[int]]::new()
    $functionDepth = 0
    $outerGotoOrLabel = $false
    for ($index = 0; $index -lt $Tokens.Count; $index++) {
        Invoke-LuaScannerProgressHeartbeat
        $depths[$index] = $blocks.Count
        switch -CaseSensitive -Regex ($Tokens[$index].text) {
            '\A\(\z' { $index = Get-MatchingTokenIndex $Tokens $index '(' ')' }
            '\A\[\z' { $index = Get-MatchingTokenIndex $Tokens $index '[' ']' }
            '\A\{\z' { $index = Get-MatchingTokenIndex $Tokens $index '{' '}' }
            '\Afunction\z' { $blocks.Push($index); $functionDepth++ }
            { @('if', 'do', 'repeat').Contains($_) } { $blocks.Push($index) }
            '\Areturn\z' { if ($functionDepth -eq 0) { $outerReturns.Add($index) } }
            { @('goto', '::').Contains($_) } { if ($functionDepth -eq 0) { $outerGotoOrLabel = $true } }
            { @('end', 'until').Contains($_) } {
                if ($blocks.Count -gt 0) {
                    $start = $blocks.Pop()
                    $closes[$start] = $index
                    if ([string]::Equals($Tokens[$start].text, 'function')) { $functionDepth-- }
                }
            }
        }
    }
    [pscustomobject]@{ depths = $depths; closes = $closes; outerReturns = $outerReturns; outerGotoOrLabel = $outerGotoOrLabel }
}

function Add-LuaGeneratedBlock {
    param($Context, [string] $Key, [string] $Reason, [string] $ContainerPath = '$generated', [switch] $ConditionalZhTwSidecar)
    $Context.units.Add([pscustomobject]@{
        sourceId = $Context.sourceId; containerPath = $ContainerPath; key = $Key; blockedReason = $Reason
        sourceExpression = $null; zhTwExpression = $null; tableOpenByte = $null; tableCloseByte = $null
        generated = $true; positionalLocale = $false; conditionalZhTwSidecar = [bool]$ConditionalZhTwSidecar
    })
}

function Set-LuaOverwrittenDescendants {
    param($Context, [string] $Key)
    # Keep prior identities as blocked evidence for the workset comparison.
    $descendants = $null
    if (-not $Context.descendantsByRoot.Remove($Key, [ref]$descendants)) { return }
    foreach ($unit in $descendants) {
        Invoke-LuaScannerProgressHeartbeat
        if (-not $unit.blockedReason) { $unit.blockedReason = 'generated_root_assignment_overwrites_descendant' }
    }
}

function Add-LuaGeneratedTable {
    param($Context, [int] $TableIndex, [string] $Key, $Binding)
    $templateKey = '__template__'
    $templatePath = '$.' + $templateKey
    $destination = Join-LuaContainerPath '$' $Key
    if (-not $Context.tableCache.ContainsKey($TableIndex)) {
        $tableUnits = [Collections.Generic.List[object]]::new()
        $tablePaths = [Collections.Generic.List[string]]::new()
        $tableCalls = if ($null -ne $Context.calls) { ,([Collections.Generic.SortedDictionary[int, object]]::new()) }
        $firstSourceGap = $Context.sourceGaps.Count
        $null = Read-LuaTable -Text $Context.text -Tokens $Context.tokens -OpenIndex $TableIndex -ContainerPath '$' -AssignedKey $templateKey -SourceId $Context.sourceId -Units $tableUnits -BomLength $Context.bomLength -SourceGaps $Context.sourceGaps -KeyPaths $tablePaths -GeneratedBinding $Binding -NumericConcatenations $Context.numericConcatenations -Calls $tableCalls
        for ($sourceGapIndex = $firstSourceGap; $sourceGapIndex -lt $Context.sourceGaps.Count; $sourceGapIndex++) {
            $sourceGap = $Context.sourceGaps[$sourceGapIndex]
            if ($null -ne $Binding) { $sourceGap.keyPath = $null }
            elseif ($null -ne $sourceGap.keyPath -and
                ([string]$sourceGap.keyPath).StartsWith($templatePath, [StringComparison]::Ordinal)) {
                $sourceGap.keyPath = $destination + ([string]$sourceGap.keyPath).Substring($templatePath.Length)
            }
        }
        $Context.tableCache.Add($TableIndex, $tableUnits)
        $Context.tableKeyPaths.Add($TableIndex, $tablePaths)
        $Context.tableCalls.Add($TableIndex, $tableCalls)
    }
    Set-LuaOverwrittenDescendants $Context $Key
    $descendants = [Collections.Generic.List[object]]::new()
    $Context.keyPaths.Add($destination)
    foreach ($path in $Context.tableKeyPaths[$TableIndex]) {
        $Context.keyPaths.Add($destination + $path.Substring($templatePath.Length))
    }
    if ($null -ne $Context.calls) {
        # A physical call record can be shared by multiple outputs of a proven template.
        # Preserve its source position and bind it to every projected destination.
        foreach ($entry in $Context.tableCalls[$TableIndex].GetEnumerator()) {
            if (-not $Context.calls.ContainsKey($entry.Key)) {
                $Context.calls.Add($entry.Key, [ordered]@{
                    destinations = [Collections.Generic.List[string]]::new()
                    text = $entry.Value.text
                    isOpaque = $entry.Value.isOpaque
                })
            }
            $Context.calls[$entry.Key].destinations.Add($destination + $entry.Value.destinations[0].Substring($templatePath.Length))
        }
    }
    $hasRoot = $false
    foreach ($unit in $Context.tableCache[$TableIndex]) {
        $root = [string]::Equals($unit.containerPath, '$')
        $hasRoot = $hasRoot -or $root
        $projected = [pscustomobject]@{
            sourceId = $unit.sourceId
            containerPath = if ($root) { '$' } else { $destination + $unit.containerPath.Substring($templatePath.Length) }
            key = if ($root) { $Key } else { $unit.key }
            blockedReason = $unit.blockedReason
            sourceExpression = $unit.sourceExpression
            zhTwExpression = $unit.zhTwExpression
            tableOpenByte = $unit.tableOpenByte
            tableCloseByte = $unit.tableCloseByte
            generated = $true
            generatedBinding = $Binding
        }
        $Context.units.Add($projected)
        if (-not $root) { $descendants.Add($projected) }
    }
    if ($descendants.Count) { $Context.descendantsByRoot.Add($Key, $descendants) }
    if (-not $hasRoot) { Add-LuaGeneratedBlock $Context $Key 'generated_output_language_fields_unproven' '$' }
}

function Get-LuaAccumulatorAssignment {
    param([object[]] $Tokens, [int] $Index)
    if (($Index + 3) -ge $Tokens.Count) { return }
    $keyStart = $Index + 2
    if ([string]::Equals($Tokens[$Index + 1].text, '.') -and $Tokens[$keyStart].type -ceq 'identifier') {
        $keyEnd = $keyStart
        $equalsIndex = $keyEnd + 1
    }
    elseif ([string]::Equals($Tokens[$Index + 1].text, '[')) {
        $equalsIndex = (Get-MatchingTokenIndex $Tokens ($Index + 1) '[' ']') + 1
        $keyEnd = $equalsIndex - 2
    }
    else { return }
    if (($equalsIndex + 1) -ge $Tokens.Count -or -not [string]::Equals($Tokens[$equalsIndex].text, '=')) { return }
    $valueIndex = $equalsIndex + 1
    $tableEnd = if ([string]::Equals($Tokens[$valueIndex].text, '{')) { Get-MatchingTokenIndex $Tokens $valueIndex '{' '}' } else { -1 }
    [pscustomobject]@{ keyStart = $keyStart; keyEnd = $keyEnd; valueIndex = $valueIndex; tableEnd = $tableEnd }
}

function Test-LuaTableStatementBoundary {
    param([object[]] $Tokens, [int] $End)
    if ($End -lt 0) { return $false }
    if (($End + 1) -eq $Tokens.Count) { return $true }
    $next = $Tokens[$End + 1]
    [string]::Equals($next.text, ';') -or ($next.type -ceq 'identifier' -and -not @('and', 'or').Contains($next.text))
}

function Get-LuaLiteralAccumulatorKey {
    param([object[]] $Tokens, [int] $AssignmentIndex, $Assignment)
    if ($Assignment.keyStart -ne $Assignment.keyEnd) { return }
    $key = $Tokens[$Assignment.keyStart]
    if ([string]::Equals($Tokens[$AssignmentIndex + 1].text, '.')) { return [string]$key.text }
    if ($key.type -ceq 'string') { ConvertFrom-LuaKeyString -Literal $key.text }
}

function Test-LuaUnshadowedPrimitive {
    param($Context, [string] $Name, [switch] $MemberCalls)
    $tokens = $Context.tokens
    foreach ($environment in @('_G', '_ENV', 'setfenv', 'getfenv')) {
        if ($Context.references.ContainsKey($environment)) { return $false }
    }
    foreach ($index in $Context.references[$Name]) {
        if ($index -gt 0 -and @('.', ':').Contains($tokens[$index - 1].text)) { continue }
        if ($index -gt 0 -and -not $Context.layout.depths.ContainsKey($index) -and
            @('{', ',', ';').Contains($tokens[$index - 1].text) -and [string]::Equals($tokens[$index + 1].text, '=')) { continue }
        if ($index -gt 0 -and @('local', 'function').Contains($tokens[$index - 1].text)) { return $false }
        if ($MemberCalls) {
            if (($index + 3) -ge $tokens.Count -or -not [string]::Equals($tokens[$index + 1].text, '.') -or
                $tokens[$index + 2].type -cne 'identifier' -or -not [string]::Equals($tokens[$index + 3].text, '(')) { return $false }
        }
        elseif (($index + 1) -ge $tokens.Count -or -not [string]::Equals($tokens[$index + 1].text, '(')) { return $false }
    }
    $true
}

function Get-LuaLimitedFormatOutputs {
    param($Context, [int] $AssignmentIndex, $Assignment)
    # The complete loop body must consist of this one assignment.
    $tokens = $Context.tokens
    $loop = $AssignmentIndex - 7
    $keyStart = $Assignment.keyStart
    if ($loop -lt 0 -or $Assignment.tableEnd -lt 0 -or $Context.layout.depths[$loop] -ne 0 -or
        -not [string]::Equals($tokens[$loop].text, 'for') -or $tokens[$loop + 1].type -cne 'identifier' -or
        -not [string]::Equals($tokens[$loop + 2].text, '=') -or -not [string]::Equals($tokens[$loop + 4].text, ',') -or
        -not [string]::Equals($tokens[$loop + 6].text, 'do') -or $Context.layout.closes[$loop + 6] -ne ($Assignment.tableEnd + 1) -or
        $Assignment.keyEnd -ne ($keyStart + 7)) { return }
    $variable = $tokens[$loop + 1].text
    if (-not [string]::Equals($tokens[$keyStart].text, 'string') -or -not [string]::Equals($tokens[$keyStart + 1].text, '.') -or
        -not [string]::Equals($tokens[$keyStart + 2].text, 'format') -or -not [string]::Equals($tokens[$keyStart + 3].text, '(') -or
        $tokens[$keyStart + 4].type -cne 'string' -or -not [string]::Equals($tokens[$keyStart + 5].text, ',') -or
        -not [string]::Equals($tokens[$keyStart + 6].text, $variable) -or -not [string]::Equals($tokens[$keyStart + 7].text, ')')) { return }
    if (-not (Test-LuaUnshadowedPrimitive $Context 'string' -MemberCalls)) { return }
    $usesToString = @($Context.references['tostring'] | Where-Object { $_ -ge $Assignment.valueIndex -and $_ -lt $Assignment.tableEnd }).Count -gt 0
    $tostringBindingProven = Test-LuaUnshadowedPrimitive $Context 'tostring'
    if ($usesToString -and -not $tostringBindingProven) { return }
    $first = 0; $last = 0
    if ($tokens[$loop + 3].text -cnotmatch '^[0-9]+$' -or $tokens[$loop + 5].text -cnotmatch '^[0-9]+$' -or
        -not [int]::TryParse($tokens[$loop + 3].text, [ref]$first) -or
        -not [int]::TryParse($tokens[$loop + 5].text, [ref]$last) -or
        $last -lt $first -or ($last - [long]$first) -ge 128) { return }
    $format = ConvertFrom-LuaKeyString -Literal $tokens[$keyStart + 4].text
    if ($format -cnotmatch '\A[^%]*%s[^%]*\z') { return }
    for ($value = [long]$first; $value -le $last; $value++) {
        $literal = $value.ToString([Globalization.CultureInfo]::InvariantCulture)
        [pscustomobject]@{
            key = $format.Replace('%s', $literal)
            binding = [ordered]@{
                kind = 'numeric-loop'; parameter = $variable; value = $literal; format = $format
                tostringBindingProven = $tostringBindingProven
            }
        }
    }
}

function Test-LuaExactTokens {
    param([object[]] $Tokens, [int] $Start, [int] $End, [string] $Expected)
    $pattern = @(Get-LuaTokens -Text $Expected)
    if ($End - $Start + 1 -ne $pattern.Count) { return $false }
    for ($offset = 0; $offset -lt $pattern.Count; $offset++) {
        if (-not [string]::Equals($Tokens[$Start + $offset].text, $pattern[$offset].text)) { return $false }
    }
    $true
}

function Get-LuaLiteralList {
    param([object[]] $Tokens, [int] $Open, [int] $Close)
    $fields = [Collections.Generic.List[object]]::new()
    for ($index = $Open + 1; $index -lt $Close; $index += 2) {
        if ($Tokens[$index].type -cne 'string' -or
            (($index + 1) -lt $Close -and -not @(',', ';').Contains($Tokens[$index + 1].text))) { return }
        $fields.Add([ordered]@{
            fieldStartIndex = $index; valueStartIndex = $index; valueEndIndex = $index
            separatorIndex = if (($index + 1) -lt $Close) { $index + 1 } else { $null }
        })
    }
    [pscustomobject]@{ fields = @($fields) }
}

function Get-LuaLiteralLocalTable {
    param($Context, [int] $ArgumentIndex, [Collections.Generic.HashSet[int]] $AllowedReferences)
    $tokens = $Context.tokens
    $token = $tokens[$ArgumentIndex]
    if ($token.type -cne 'identifier' -or -not $Context.references.ContainsKey($token.text)) { return }
    $references = $Context.references[$token.text]
    $declaration = -1
    foreach ($index in $references) {
        if ($AllowedReferences.Contains($index) -and $index -ne $ArgumentIndex) { continue }
        if ($index -eq $ArgumentIndex) { continue }
        # A member selector with the same spelling does not reference the local.
        if ($index -gt 0 -and @('.', ':').Contains($tokens[$index - 1].text)) { continue }
        if ($index -gt 0 -and -not $Context.layout.depths.ContainsKey($index) -and
            @('{', ',', ';').Contains($tokens[$index - 1].text) -and [string]::Equals($tokens[$index + 1].text, '=')) { continue }
        if ($index -le 0 -or $index -ge $ArgumentIndex -or $declaration -ge 0 -or
            $Context.layout.depths[$index] -ne 0 -or -not [string]::Equals($tokens[$index - 1].text, 'local') -or
            -not [string]::Equals($tokens[$index + 1].text, '=') -or -not [string]::Equals($tokens[$index + 2].text, '{')) { return }
        $declaration = $index
    }
    if ($declaration -lt 0) { return }
    $open = $declaration + 2
    $close = Get-MatchingTokenIndex $tokens $open '{' '}'
    if (Test-LuaTableStatementBoundary $tokens $close) { [pscustomobject]@{ open = $open; close = $close } }
}

function Get-LuaLiteralListInsertByte {
    param($Context, [object[]] $Fields)
    $last = $Context.tokens[$Fields[-1].valueEndIndex]
    ConvertTo-Utf8ByteOffset $Context.text ($last.start + $last.length) $Context.bomLength
}

function Add-LuaPositionalRows {
    param(
        $Context,
        [int[]] $Arguments,
        [Collections.Generic.HashSet[int]] $AllowedReferences,
        [Collections.Generic.HashSet[string]] $AmbiguousTables
    )
    $tokens = $Context.tokens
    $sourceTable = Get-LuaLiteralLocalTable $Context $Arguments[0] $AllowedReferences
    $inline = [string]::Equals($tokens[$Arguments[3]].text, '{')
    $localeOrder = if ($inline) {
        [pscustomobject]@{ open = $Arguments[3]; close = Get-MatchingTokenIndex $tokens $Arguments[3] '{' '}' }
    } else { Get-LuaLiteralLocalTable $Context $Arguments[3] $AllowedReferences }
    if ($null -eq $sourceTable -or $null -eq $localeOrder) {
        Add-LuaGeneratedBlock $Context $tokens[$Arguments[0]].text 'generated_local_table_unproven'
        return
    }
    $affixes = @(
        for ($index = 1; $index -le 2; $index++) {
            $token = $tokens[$Arguments[$index]]
            if ($token.type -ceq 'string') { ConvertFrom-LuaKeyString -Literal $token.text }
            elseif ([string]::Equals($token.text, 'nil')) { '' }
        }
    )
    if ($affixes.Count -ne 2) {
        Add-LuaGeneratedBlock $Context $tokens[$Arguments[0]].text 'generated_key_affix_not_literal'
        return
    }
    $localeFields = Get-LuaLiteralList $tokens $localeOrder.open $localeOrder.close
    $localeIndices = [Collections.Generic.Dictionary[string, int]]::new([StringComparer]::Ordinal)
    $localeReason = 'generated_locale_order_unproven'
    if ($null -ne $localeFields) {
        $localeReason = $null
        foreach ($field in $localeFields.fields) {
            $name = ConvertFrom-LuaKeyString -Literal $tokens[$field.valueStartIndex].text
            if (-not $localeIndices.TryAdd($name, $localeIndices.Count)) { $localeReason = 'duplicate_generated_locale' }
        }
        if (-not $localeIndices.ContainsKey('en') -and -not $localeReason) { $localeReason = 'missing_en_source_expression' }
    }

    if ($localeReason -and $inline) {
        Add-LuaGeneratedBlock $Context $tokens[$Arguments[0]].text $localeReason
        return
    }
    $languageCount = $localeIndices.Count
    $localeInsertByte = if (-not $localeReason -and
        -not $AmbiguousTables.Contains($tokens[$Arguments[0]].text) -and
        -not $AmbiguousTables.Contains($tokens[$Arguments[3]].text) -and
        $localeIndices['en'] -eq 0 -and $localeIndices['zh-cn'] -eq 1 -and
        ($languageCount -eq 2 -or ($languageCount -eq 3 -and $localeIndices['zh-tw'] -eq 2))) {
        Get-LuaLiteralListInsertByte $Context $localeFields.fields
    } else { $null }

    $rowIndex = $sourceTable.open + 1
    while ($rowIndex -lt $sourceTable.close) {
        Invoke-LuaScannerProgressHeartbeat
        $keyEnd = if ([string]::Equals($tokens[$rowIndex].text, '[')) { Get-MatchingTokenIndex $tokens $rowIndex '[' ']' } else { $rowIndex }
        $key = if ($keyEnd -eq $rowIndex -or ($keyEnd -eq ($rowIndex + 2) -and $tokens[$rowIndex + 1].type -ceq 'string')) {
            Get-LuaKey -Tokens $tokens -StartIndex $rowIndex -EndIndex $keyEnd
        }
        if ([string]::IsNullOrEmpty($key) -or -not [string]::Equals($tokens[$keyEnd + 1].text, '=')) {
            Add-LuaGeneratedBlock $Context $tokens[$Arguments[0]].text 'generated_input_row_key_unproven'
            return
        }
        $key = $affixes[0] + $key + $affixes[1]
        $rowOpen = $keyEnd + 2
        if (-not [string]::Equals($tokens[$rowOpen].text, '{')) {
            Add-LuaGeneratedBlock $Context $key 'generated_row_not_literal' '$'
            Add-LuaGeneratedBlock $Context $tokens[$Arguments[0]].text 'generated_input_rows_unproven'
            return
        }
        $rowClose = Get-MatchingTokenIndex $tokens $rowOpen '{' '}'
        $rowFields = Get-LuaLiteralList $tokens $rowOpen $rowClose
        $reason = if ($localeReason) { $localeReason }
            elseif ($null -eq $rowFields) { 'generated_row_not_literal' }
            elseif ($rowFields.fields.Count -ne $localeFields.fields.Count) { 'generated_locale_length_mismatch' }
            else { $null }
        $zhTwValue = $null
        if (-not $reason -and $localeIndices.ContainsKey('zh-tw')) {
            $literal = $tokens[$rowFields.fields[$localeIndices['zh-tw']].valueStartIndex].text
            try { $zhTwValue = ConvertFrom-LuaKeyString -Literal $literal -RequireUtf8 }
            catch { $reason = 'generated_positional_literal_value_unproven' }
        }
        if ($reason) { Add-LuaGeneratedBlock $Context $key $reason '$' }
        else {
            if ($inline) { $null = $Context.inlinePositionalKeys.Add($key) }
            $localeLiterals = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
            foreach ($locale in $localeIndices.GetEnumerator()) {
                $localeLiterals.Add($locale.Key, $tokens[$rowFields.fields[$locale.Value].valueStartIndex].text)
            }
            $zhCnValue = $null
            if ($localeIndices.ContainsKey('zh-cn')) {
                $literal = $tokens[$rowFields.fields[$localeIndices['zh-cn']].valueStartIndex].text
                $zhCnValue = try { ConvertFrom-LuaKeyString -Literal $literal -RequireUtf8 } catch { $null }
            }
            $Context.units.Add([pscustomobject]@{
                sourceId = $Context.sourceId; containerPath = '$'; key = $key; blockedReason = $null
                sourceExpression = New-ExpressionRecord -Text $Context.text -Tokens $tokens -Field $rowFields.fields[$localeIndices['en']] -BomLength $Context.bomLength -KnownStringLiteral
                zhTwExpression = if ($localeIndices.ContainsKey('zh-tw')) {
                    New-ExpressionRecord -Text $Context.text -Tokens $tokens -Field $rowFields.fields[$localeIndices['zh-tw']] -BomLength $Context.bomLength -KnownStringLiteral
                } else { $null }
                tableOpenByte = ConvertTo-Utf8ByteOffset $Context.text $tokens[$rowOpen].start $Context.bomLength
                tableCloseByte = ConvertTo-Utf8ByteOffset $Context.text $tokens[$rowClose].start $Context.bomLength
                generated = $true; positionalLocale = $true; positionalZhTwValue = $zhTwValue
                positionalLiterals = $localeLiterals
                positionalZhCnValue = $zhCnValue
                positionalWrite = if ($null -ne $localeInsertByte -and $null -ne $zhCnValue) {
                    [ordered]@{
                        localeInsertByte = $localeInsertByte
                        rowInsertByte = Get-LuaLiteralListInsertByte $Context $rowFields.fields
                        languageCount = $languageCount
                        zhCnValue = $zhCnValue
                    }
                } else { $null }
            })
        }
        $rowIndex = $rowClose + 1
        if ($rowIndex -lt $sourceTable.close) {
            if (-not @(',', ';').Contains($tokens[$rowIndex].text)) {
                Add-LuaGeneratedBlock $Context $tokens[$Arguments[0]].text 'generated_input_rows_unproven'
                return
            }
            $rowIndex++
        }
    }
}

function Get-LuaPositionalGeneratorCall {
    param($Context, [int] $Index, [int] $Definition)
    $tokens = $Context.tokens
    if ($Index -le $Definition -or $Context.layout.depths[$Index] -ne 0 -or
        -not [string]::Equals($tokens[$Index + 1].text, '(') -or @('.', ':', '=', 'return', ',').Contains($tokens[$Index - 1].text)) { return }
    $close = Get-MatchingTokenIndex $tokens ($Index + 1) '(' ')'
    $first = $Index + 2
    $locale = $first + 6
    if ($locale -ge $close -or -not (Test-LuaTableStatementBoundary $tokens $close)) { return }
    foreach ($comma in @(($first + 1), ($first + 3), ($first + 5))) {
        if (-not [string]::Equals($tokens[$comma].text, ',')) { return }
    }
    if ([string]::Equals($tokens[$locale].text, '{')) {
        if ((Get-MatchingTokenIndex $tokens $locale '{' '}') -ne ($close - 1)) { return }
    }
    elseif ($locale -ne ($close - 1)) { return }
    [pscustomobject]@{ indices = @($first, ($first + 2), ($first + 4), $locale) }
}

function Get-LuaPositionalGenerator {
    param($Context, [string] $Accumulator)
    $tokens = $Context.tokens
    $name = 'generate_translation'
    if (-not $Context.references.ContainsKey($name)) { return }
    $references = $Context.references[$name]
    $definitions = @($references | Where-Object {
        $_ -ge 2 -and $Context.layout.depths[$_ - 1] -eq 0 -and [string]::Equals($tokens[$_ - 2].text, 'local') -and [string]::Equals($tokens[$_ - 1].text, 'function')
    })
    if ($definitions.Count -ne 1) { return }
    $definition = $definitions[0]
    $end = $Context.layout.closes[$definition - 1]
    $body = @'
generate_translation(t,prefix,suffix,lids)
    if type(t) ~= "table" then return end
    local prefix = prefix or ""
    local suffix = suffix or ""
    local full_id = ""
    for id,text in pairs(t) do
        full_id = prefix..id..suffix
        ACCUMULATOR[full_id] = ACCUMULATOR[full_id] or {}
        if type(text) == "table" and type(lids) == "table" and #lids == #text then
            for i = 1,#lids do
                ACCUMULATOR[full_id][lids[i]] = text[i]
            end
        elseif type(text) == "string" and type(lids) == "string" then
            ACCUMULATOR[full_id][lids] = text
        end
    end
end
'@
    if (-not $end -or -not (Test-LuaExactTokens $tokens $definition $end ($body.Replace('ACCUMULATOR', $Accumulator)))) { return }
    # Calls at conditional depth are retained as unresolved evidence, but any other
    # use of the helper name can rebind or escape it and invalidates static calls.
    $calls = [Collections.Generic.Dictionary[int, object]]::new()
    $allowedReferences = [Collections.Generic.HashSet[int]]::new()
    $inputTables = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $localeTables = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $ambiguousTables = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $unresolved = [Collections.Generic.List[int]]::new()
    $reason = if (@('t', 'prefix', 'suffix', 'lids', 'full_id', 'id', 'text', 'i').Contains($Accumulator) -or
        -not (Test-LuaUnshadowedPrimitive $Context 'pairs') -or -not (Test-LuaUnshadowedPrimitive $Context 'type')) {
        'generated_helper_binding_unproven'
    } else { $null }
    foreach ($index in $references) {
        if ($index -eq $definition) { continue }
        $call = Get-LuaPositionalGeneratorCall $Context $index $definition
        if ($null -ne $call) {
            $calls.Add($index, $call.indices)
            $null = $allowedReferences.Add($call.indices[0])
            if (-not [string]::Equals($tokens[$call.indices[3]].text, '{')) {
                $null = $allowedReferences.Add($call.indices[3])
                $null = $localeTables.Add($tokens[$call.indices[3]].text)
            }
            $inputName = $tokens[$call.indices[0]].text
            if (-not $inputTables.Add($inputName)) { $null = $ambiguousTables.Add($inputName) }
        }
        else {
            $unresolved.Add($index)
            if ($index -lt $definition -or -not [string]::Equals($tokens[$index + 1].text, '(') -or
                @('local', 'function', '.', ':', '=', 'return', ',').Contains($tokens[$index - 1].text)) {
                $reason = 'generated_helper_binding_unproven'
            }
        }
    }
    $localeTables.IntersectWith($inputTables)
    $ambiguousTables.UnionWith($localeTables)
    [pscustomobject]@{
        start = $definition; end = $end; calls = $calls; allowedReferences = $allowedReferences
        unresolved = $unresolved; reason = $reason; ambiguousTables = $ambiguousTables
    }
}

function Get-LuaTemplateGenerator {
    param($Context, [string] $Name, [int] $CallIndex)
    $tokens = $Context.tokens
    $definitions = @($Context.references[$Name] | Where-Object {
        $_ -ge 2 -and $_ -lt $CallIndex -and $Context.layout.depths[$_ - 1] -eq 0 -and
        [string]::Equals($tokens[$_ - 2].text, 'local') -and [string]::Equals($tokens[$_ - 1].text, 'function')
    })
    if ($definitions.Count -ne 1) { return }
    $definition = $definitions[0]
    $end = $Context.layout.closes[$definition - 1]
    if (($definition + 5) -ge $end -or -not [string]::Equals($tokens[$definition + 1].text, '(') -or
        $tokens[$definition + 2].type -cne 'identifier' -or -not [string]::Equals($tokens[$definition + 3].text, ',') -or
        $tokens[$definition + 4].type -cne 'identifier' -or -not [string]::Equals($tokens[$definition + 5].text, ')')) { return }
    foreach ($reference in $Context.references[$Name]) {
        if ($reference -eq $definition) { continue }
        if ($reference -lt $definition -or -not [string]::Equals($tokens[$reference + 1].text, '(') -or
            @('local', 'function', '.', ':', '=', 'return', ',').Contains($tokens[$reference - 1].text)) { return }
    }
    $target = $tokens[$definition + 2].text
    $value = $tokens[$definition + 4].text
    if ([string]::Equals($target, $value)) { return }
    $position = $definition + 6
    # Spidey Sense registers a separate options entry before assigning localization tables.
    if ([string]::Equals($tokens[$position].text, 'if')) {
        $guardEnd = $Context.layout.closes[$position]
        $registration = 'if TEMPLATE ~= "melee_backstab" and TEMPLATE ~= "ranged_backstab" then table.insert(mod.typeList, {text = TEMPLATE .. "_name", value = TEMPLATE}) end'
        if (-not $guardEnd -or -not (Test-LuaUnshadowedPrimitive $Context 'table' -MemberCalls) -or
            -not (Test-LuaExactTokens $tokens $position $guardEnd ($registration.Replace('TEMPLATE', $value)))) { return }
        $position = $guardEnd + 1
    }
    $templates = [Collections.Generic.List[object]]::new()
    while ($position -lt $end) {
        Invoke-LuaScannerProgressHeartbeat
        if (-not [string]::Equals($tokens[$position].text, $target) -or -not [string]::Equals($tokens[$position + 1].text, '[')) { return }
        $assignment = Get-LuaAccumulatorAssignment $tokens $position
        if ($null -eq $assignment -or $assignment.keyEnd -ne ($assignment.keyStart + 2) -or
            $assignment.tableEnd -lt 0 -or -not [string]::Equals($tokens[$assignment.keyStart + 1].text, '..') -or
            -not (Test-LuaTableStatementBoundary $tokens $assignment.tableEnd)) { return }
        $left = $tokens[$assignment.keyStart]
        $right = $tokens[$assignment.keyEnd]
        $prefix = ''; $suffix = ''
        if ($left.type -ceq 'string' -and [string]::Equals($right.text, $value)) { $prefix = ConvertFrom-LuaKeyString -Literal $left.text }
        elseif ([string]::Equals($left.text, $value) -and $right.type -ceq 'string') { $suffix = ConvertFrom-LuaKeyString -Literal $right.text }
        else { return }
        $templates.Add([pscustomobject]@{ prefix = $prefix; suffix = $suffix; tableIndex = $assignment.valueIndex })
        $position = $assignment.tableEnd + 1
        if ([string]::Equals($tokens[$position].text, ';')) { $position++ }
    }
    if ($templates.Count -gt 0) { [pscustomobject]@{ templates = @($templates); parameter = $value; targetParameter = $target; start = $definition - 2; end = $end } }
}

function Test-LuaReferenceIsField {
    param($Context, [int] $Index)
    if ($Index -eq 0) { return $false }
    $tokens = $Context.tokens
    if (@('.', ':').Contains($tokens[$Index - 1].text)) { return $true }
    if (($Index + 1) -ge $tokens.Count -or -not @('{', ',', ';').Contains($tokens[$Index - 1].text) -or
        -not [string]::Equals($tokens[$Index + 1].text, '=')) { return $false }
    # Absence from statement layout also means an argument list or IIFE. Prove
    # the immediate lexical parent is a constructor, not a function/block body.
    $parents = [Collections.Generic.Stack[string]]::new()
    for ($cursor = 0; $cursor -lt $Index; $cursor++) {
        if ($tokens[$cursor].type -ceq 'string') { continue }
        switch ($tokens[$cursor].text) {
            { @('{', '(', '[', 'function', 'if', 'do', 'repeat').Contains($_) } { $parents.Push($_) }
            { @('}', ')', ']', 'end', 'until').Contains($_) } { if ($parents.Count) { $null = $parents.Pop() } }
        }
    }
    $parents.Count -gt 0 -and [string]::Equals($parents.Peek(), '{')
}

function Add-LuaAccumulatorRootTable {
    param($Context, [int] $Open)
    $firstUnit = $Context.units.Count
    $null = Read-LuaTable -Text $Context.text -Tokens $Context.tokens -OpenIndex $Open -ContainerPath '$' -AssignedKey $null `
        -SourceId $Context.sourceId -Units $Context.units -BomLength $Context.bomLength -SourceGaps $Context.sourceGaps -KeyPaths $Context.keyPaths -ReviewedPath $Context.reviewedPath -NumericConcatenations $Context.numericConcatenations -Calls $Context.calls
    for ($index = $firstUnit; $index -lt $Context.units.Count; $index++) {
        Invoke-LuaScannerProgressHeartbeat
        $unit = $Context.units[$index]
        if ([string]::Equals($unit.containerPath, '$')) { continue }
        if (-not $Context.descendantsByRoot.ContainsKey($unit.rootKey)) {
            $Context.descendantsByRoot.Add($unit.rootKey, [Collections.Generic.List[object]]::new())
        }
        $Context.descendantsByRoot[$unit.rootKey].Add($unit)
    }
}

function Test-LuaLiteralLanguageTable {
    param([object[]] $Tokens, [int] $Open, [int] $Close, [switch] $AllLocales)
    $languages = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    # Keep the prelude grammar for single fields; only repeated fields need the unit exception.
    $fieldCounts = [Collections.Generic.Dictionary[string,int]]::new([StringComparer]::Ordinal)
    if ($AllLocales) {
        foreach ($field in (Get-LuaNamedConstructorFields $Tokens $Open $Close)) {
            if ($null -eq $field.key) { continue }
            if (-not $fieldCounts.ContainsKey($field.key)) { $fieldCounts[$field.key] = 0 }
            $fieldCounts[$field.key]++
        }
    }
    $position = $Open + 1
    while ($position -lt $Close) {
        $keyEnd = if ([string]::Equals($Tokens[$position].text, '[')) { $position + 2 } else { $position }
        $value = $keyEnd + 2
        if ($value -ge $Close -or -not [string]::Equals($Tokens[$keyEnd + 1].text, '=')) { return $false }
        $key = Get-LuaKey $Tokens $position $keyEnd
        if ($null -eq $key -or ($Tokens[$position].text -ceq '[' -and $Tokens[$position + 1].type -cne 'string')) { return $false }
        $repeated = $AllLocales -and $fieldCounts.ContainsKey($key) -and $fieldCounts[$key] -gt 1
        if ($repeated -and $Tokens[$value].text -ceq '{') { return $false }
        if (($AllLocales -and $key -cnotmatch '^[a-z]{2}(-[a-z]{2})?$' -and -not $repeated) -or
            (-not $AllLocales -and -not @('en', 'zh-cn', 'zh-tw').Contains($key))) { return $false }
        if (-not $languages.Add($key) -and
            (-not $AllLocales -or $key -ceq 'zh-tw')) { return $false }
        $valueEnd = Get-LuaTableElementEnd $Tokens $value $Close
        if ($valueEnd -lt $value -or $valueEnd -ge $Close) { return $false }
        if ($value -eq $valueEnd -and $Tokens[$value].type -ceq 'string') {
            try { $null = ConvertFrom-LuaKeyString $Tokens[$value].text -RequireUtf8 }
            catch { return $false }
        }
        elseif ($AllLocales) {
            $language = $key -cin @('en', 'zh-tw')
            $otherLocale = -not $language -and (Test-LuaLocaleFieldKey $key)
            $bindings = Get-LuaStaticConstantBindings $Tokens
            $proof = Test-LuaStaticStringExpression $Tokens $value $valueEnd $bindings -AllowLocalize:$otherLocale -AllowLanguageLocalize:$language
            if ($null -eq $proof -or ($proof.references.Count -eq 0 -and
                -not $repeated -and -not ($otherLocale -and @($Tokens[$value..$valueEnd] | Where-Object { $_.text -ceq 'Localize' }).Count))) {
                if (-not ($repeated -and -not (Test-LuaLocaleFieldKey $key) -and
                    (Test-ProvenLuaSourceFieldValue $Tokens $value $valueEnd $null -LanguageFieldsInventoried))) { return $false }
            }
            for ($i = $value; $i -le $valueEnd; $i++) {
                if ($Tokens[$i].type -ceq 'string') {
                    try { $null = ConvertFrom-LuaKeyString $Tokens[$i].text -RequireUtf8 }
                    catch { return $false }
                }
            }
        }
        else { return $false }
        $position = $valueEnd + 1
        if ($position -lt $Close) {
            if (-not @(',', ';').Contains($Tokens[$position].text)) { return $false }
            $position++
        }
    }
    $languages.Contains('en')
}

function Get-LuaLiteralListLoop {
    param($Context, [string] $Accumulator, [int] $Iterator, [int] $After)
    $tokens = $Context.tokens
    $start = $Iterator - 5
    if ($start -le $After -or ($Iterator + 7) -ge $tokens.Count -or $Context.layout.depths[$start] -ne 0 -or
        -not [string]::Equals($tokens[$start].text, 'for') -or -not [string]::Equals($tokens[$start + 1].text, '_') -or -not [string]::Equals($tokens[$start + 2].text, ',') -or
        $tokens[$start + 3].type -cne 'identifier' -or -not [string]::Equals($tokens[$start + 4].text, 'in') -or
        -not [string]::Equals($tokens[$Iterator + 1].text, '(')) { return }
    $parameter = $tokens[$start + 3].text
    if (@('_', $Accumulator).Contains($parameter) -or [string]::Equals($Accumulator, '_')) { return }

    $argument = $Iterator + 2
    $close = Get-MatchingTokenIndex $tokens ($Iterator + 1) '(' ')'
    $doIndex = $close + 1
    if (-not [string]::Equals($tokens[$doIndex].text, 'do') -or -not $Context.layout.closes.ContainsKey($doIndex)) { return }
    $end = $Context.layout.closes[$doIndex]
    if (-not [string]::Equals($tokens[$end].text, 'end')) { return }
    $list = if ([string]::Equals($tokens[$argument].text, '{') -and [string]::Equals($tokens[$close - 1].text, '}')) {
        if ((Get-MatchingTokenIndex $tokens $argument '{' '}') -eq ($close - 1)) { [pscustomobject]@{ open = $argument; close = $close - 1 } }
    }
    elseif ($close -eq ($argument + 1)) {
        Get-LuaLiteralLocalTable $Context $argument ([Collections.Generic.HashSet[int]]::new())
    }
    if ($null -eq $list) { return }
    $fields = Get-LuaLiteralList $tokens $list.open $list.close
    if ($null -eq $fields -or $fields.fields.Count -lt 1 -or $fields.fields.Count -gt 128) { return }
    $prefixes = [Collections.Generic.List[string]]::new()
    $seenPrefixes = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($field in $fields.fields) {
        try { $prefix = ConvertFrom-LuaKeyString $tokens[$field.valueStartIndex].text -RequireUtf8 }
        catch { return }
        if ($prefix -cnotmatch '\A[A-Za-z0-9_]+\z' -or -not $seenPrefixes.Add($prefix)) { return }
        $prefixes.Add($prefix)
    }

    $items = [Collections.Generic.List[object]]::new()
    $seenSuffixes = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $position = $doIndex + 1
    $overlay = $null
    while ($position -lt $end) {
        Invoke-LuaScannerProgressHeartbeat
        if ($items.Count -ge 128 -or ($position + 6) -ge $end -or -not [string]::Equals($tokens[$position].text, $Accumulator) -or
            -not [string]::Equals($tokens[$position + 1].text, '[') -or -not [string]::Equals($tokens[$position + 2].text, $parameter) -or
            -not [string]::Equals($tokens[$position + 3].text, '..') -or $tokens[$position + 4].type -cne 'string' -or
            -not [string]::Equals($tokens[$position + 5].text, ']')) { return }
        try { $suffix = ConvertFrom-LuaKeyString $tokens[$position + 4].text -RequireUtf8 }
        catch { return }
        if ($suffix -cnotmatch '\A_[A-Za-z0-9_]+\z' -or -not $seenSuffixes.Add($suffix)) { return }

        $fieldIndex = $position + 6
        $isOverlay = [string]::Equals($tokens[$fieldIndex].text, '[')
        if ($null -eq $overlay) { $overlay = $isOverlay }
        elseif ($overlay -ne $isOverlay) { return }
        if ($isOverlay) {
            $value = $fieldIndex + 4
            if ($value -ge $end -or -not [string]::Equals($tokens[$fieldIndex + 1].text, '"zh-tw"') -or
                -not [string]::Equals($tokens[$fieldIndex + 2].text, ']') -or -not [string]::Equals($tokens[$fieldIndex + 3].text, '=') -or
                $tokens[$value].type -cne 'string' -or -not (Test-LuaTableStatementBoundary $tokens $value)) { return }
            try { $null = ConvertFrom-LuaKeyString $tokens[$value].text -RequireUtf8 }
            catch { return }
            $items.Add([pscustomobject]@{ suffix = $suffix; field = [ordered]@{
                fieldStartIndex = $fieldIndex; valueStartIndex = $value; valueEndIndex = $value; separatorIndex = $null
            } })
            $position = $value + 1
        }
        else {
            $assignment = Get-LuaAccumulatorAssignment $tokens $position
            if ($null -eq $assignment -or $assignment.tableEnd -lt 0 -or $assignment.tableEnd -ge $end -or
                -not (Test-LuaLiteralLanguageTable $tokens $assignment.valueIndex $assignment.tableEnd)) { return }
            $items.Add([pscustomobject]@{ suffix = $suffix; tableIndex = $assignment.valueIndex })
            $position = $assignment.tableEnd + 1
        }
        if ([string]::Equals($tokens[$position].text, ';')) { $position++ }
    }
    if ($items.Count -eq 0 -or ($items.Count * $prefixes.Count) -gt 512) { return }

    $keys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($item in $items) {
        foreach ($prefix in $prefixes) {
            if (-not $keys.Add($prefix + $item.suffix)) { return }
        }
    }
    [pscustomobject]@{ start = $start; end = $end; parameter = $parameter; prefixes = $prefixes; items = $items; overlay = $overlay }
}

function Add-LuaLiteralListLoop {
    param($Context, $Loop, [Collections.Generic.Dictionary[string, object]] $PriorOutputs)
    foreach ($item in $Loop.items) {
        $overlayTable = $null
        foreach ($prefix in $Loop.prefixes) {
            Invoke-LuaScannerProgressHeartbeat
            $key = $prefix + $item.suffix
            if ($Loop.overlay) {
                $target = if ($PriorOutputs.ContainsKey($key)) { $PriorOutputs[$key] }
                if ($null -eq $target -or $null -ne $target.zhTwExpression -or $null -eq $target.tableOpenByte -or
                    -not [string]::Equals($target.generatedBinding.prefix, $prefix) -or -not [string]::Equals($target.generatedBinding.suffix, $item.suffix) -or
                    ($null -ne $overlayTable -and $target.tableOpenByte -ne $overlayTable)) {
                    Add-LuaGeneratedBlock $Context $key 'generated_literal_overlay_target_unproven'
                    return
                }
                # All users of this physical overlay value must be in one shared-table group.
                $overlayTable = $target.tableOpenByte
            }
            else {
                $binding = [ordered]@{ kind = 'literal-list-loop'; parameter = $Loop.parameter; prefix = $prefix; suffix = $item.suffix }
                Add-LuaGeneratedTable $Context $item.tableIndex $key $binding
                $unit = $Context.units[$Context.units.Count - 1]
                if (-not $PriorOutputs.TryAdd($key, $unit)) { $PriorOutputs[$key] = $null }
            }
        }
    }
    if ($Loop.overlay) {
        foreach ($item in $Loop.items) {
            $translation = New-ExpressionRecord -Text $Context.text -Tokens $Context.tokens -Field $item.field -BomLength $Context.bomLength -KnownStringLiteral
            foreach ($prefix in $Loop.prefixes) {
                $PriorOutputs[$prefix + $item.suffix].zhTwExpression = $translation
            }
        }
    }
}

function Test-LuaLocalizationUnitInRootNamespace {
    param($Unit, [string] $Prefix)
    if ($null -eq $Unit -or [string]::IsNullOrEmpty($Prefix)) { return $false }
    $container = [string]$Unit.containerPath
    # A computed root key has no proven literal namespace.
    if ([string]::Equals($container, '$')) {
        $key = [string]$Unit.key
        return $key.StartsWith($Prefix, [StringComparison]::Ordinal) -or $key.StartsWith('[', [StringComparison]::Ordinal)
    }
    $container.StartsWith('$.' + $Prefix, [StringComparison]::Ordinal) -or $container.StartsWith('$[', [StringComparison]::Ordinal)
}

function Get-LuaGameLocalizedPassthrough {
    param($Context, [string] $Accumulator, [int] $After)
    $prefix = 'game_class_name_'
    if (@('_', 'class', 'datalookup', 'lid', 'pairs', 'Localize').Contains($Accumulator)) { return }
    $tokens = $Context.tokens
    $lookupReferences = @($Context.references['datalookup'] | Where-Object { $null -ne $_ -and -not (Test-LuaReferenceIsField $Context $_) })
    if ($lookupReferences.Count -ne 2) { return }
    $lookupDeclaration = $lookupReferences[0]
    if ($lookupDeclaration -lt 1 -or $Context.layout.depths[$lookupDeclaration] -ne 0 -or
        ($lookupDeclaration + 4) -ge $tokens.Count -or
        -not (Test-LuaExactTokens $tokens ($lookupDeclaration - 1) ($lookupDeclaration + 4) 'local datalookup = mod.datalookup') -or
        -not (Test-LuaTableStatementBoundary $tokens ($lookupDeclaration + 4))) { return }

    # The only permitted runtime result is an active-locale game string under this prefix.
    $loop = @'
for _,class in pairs(datalookup.class_index) do
    ACCUMULATOR["game_class_name_"..class] = ACCUMULATOR["game_class_name_"..class] or {}
    ACCUMULATOR["game_class_name_"..class][lid] = Localize("loc_class_"..class.."_name")
end
'@
    $start = $lookupReferences[1] - 7
    $doIndex = $start + 11
    if ($start -le $After -or $start -le $lookupDeclaration -or $Context.layout.depths[$start] -ne 0 -or
        -not $Context.layout.closes.ContainsKey($doIndex)) { return }
    $end = $Context.layout.closes[$doIndex]
    if (-not (Test-LuaExactTokens $tokens $start $end ($loop.Replace('ACCUMULATOR', $Accumulator))) -or
        -not (Test-LuaUnshadowedPrimitive $Context 'pairs') -or
        -not (Test-LuaUnshadowedPrimitive $Context 'Localize') -or
        -not (Test-LuaActiveLocaleBinding $Context $start)) { return }

    [pscustomobject]@{ start = $start; end = $end; prefix = $prefix }
}

function Get-LuaMoodLocalizedPassthrough {
    param($Context, [string] $Accumulator, [int] $After)
    if (@('_', 'mood_type', 'label', 'MoodSettings', 'require', 'pairs', 'string', 'mood_names_zh_tw').Contains($Accumulator)) { return }
    $tokens = $Context.tokens
    $references = @($Context.references['MoodSettings'] | Where-Object { $null -ne $_ -and -not (Test-LuaReferenceIsField $Context $_) })
    if ($references.Count -ne 2) { return }
    $declaration = $references[0]
    $start = $references[1] - 7
    $doIndex = $start + 11
    if ($declaration -lt 1 -or $Context.layout.depths[$declaration] -ne 0 -or ($declaration + 5) -ge $start -or
        $start -le $After -or $Context.layout.depths[$start] -ne 0 -or -not $Context.layout.closes.ContainsKey($doIndex) -or
        -not (Test-LuaExactTokens $tokens ($declaration - 1) ($declaration + 5) 'local MoodSettings = require("scripts/settings/camera/mood/mood_settings")') -or
        -not (Test-LuaTableStatementBoundary $tokens ($declaration + 5))) { return }

    $loop = @'
for mood_type, _ in pairs(MoodSettings.mood_types) do
    local label = string.gsub(mood_type, "_", " ")
    ACCUMULATOR["hide_mood_vfx_" .. mood_type] = {
        en = "Disable " .. label,
    }
end
'@
    $end = $Context.layout.closes[$doIndex]
    if (-not (Test-LuaUnshadowedPrimitive $Context 'require') -or
        -not (Test-LuaUnshadowedPrimitive $Context 'pairs') -or
        -not (Test-LuaUnshadowedPrimitive $Context 'string' -MemberCalls)) { return }

    $prefix = 'hide_mood_vfx_'
    $loop = $loop.Replace('ACCUMULATOR', $Accumulator)
    if (Test-LuaExactTokens $tokens $start $end $loop) {
        return [pscustomobject]@{ start = $start; end = $end; prefix = $prefix; localized = $false }
    }
    $englishField = 'en = "Disable " .. label,'
    $zhTwField = '["zh-tw"] = "停用 " .. (mood_names_zh_tw[mood_type] or label)'
    # Upstream may place exactly this simplified Chinese field between en and zh-tw.
    $zhCnField = '["zh-cn"] = "禁用" .. label,'
    $hasZhCn = $false
    $matched = $false
    foreach ($middle in @('', $zhCnField)) {
        $localized = $loop.Replace($englishField, (@($englishField, $middle, $zhTwField) -join ' '))
        if ((Test-LuaExactTokens $tokens $start $end $localized) -or
            (Test-LuaExactTokens $tokens $start $end ($localized.Replace($zhTwField, "$zhTwField,")))) {
            $matched = $true
            $hasZhCn = $middle.Length -gt 0
            break
        }
    }
    if (-not $matched) { return }
    $mapLookup = @($Context.references['mood_names_zh_tw'] | Where-Object { $_ -gt $start -and $_ -lt $end })
    if ($mapLookup.Count -ne 1) { return }
    $table = Get-LuaLiteralLocalTable $Context $mapLookup[0] ([Collections.Generic.HashSet[int]]::new())
    if ($null -eq $table) {
        Add-LuaGeneratedBlock $Context $prefix 'dynamic_mood_name_table_unproven'
        return
    }
    try { $fields = Get-LuaMoodLiteralFields $tokens $table.open $table.close -Names }
    catch {
        if (-not $_.Exception.Message.StartsWith('dynamic_mood_name_', [StringComparison]::Ordinal)) { throw }
        Add-LuaGeneratedBlock $Context $prefix $_.Exception.Message
        return
    }
    [pscustomobject]@{
        start = $start; end = $end; prefix = $prefix; localized = $true; fields = $fields
        zhTwFieldIndex = $mapLookup[0] - 7
        # `["zh-cn"] = "禁用" .. label ,` is eight tokens directly before the zh-tw field.
        zhCnFieldIndex = if ($hasZhCn) { $mapLookup[0] - 15 } else { $null }
    }
}

function Add-LuaMoodUnits {
    param($Context, $Loop)
    if (-not $Context.moodNames.Count) { return }
    $missing = $false
    foreach ($name in $Context.moodNames) {
        if (-not $Loop.fields.ContainsKey($name)) {
            Add-LuaGeneratedBlock $Context ($Loop.prefix + $name) 'dynamic_mood_name_missing' '$'
            $missing = $true
        }
    }
    if ($missing) { return }
    $Context.moodExtraNames = @($Loop.fields.Keys | Where-Object { -not @($Context.moodNames).Contains($_) } | Sort-Object -CaseSensitive)
    $tokens = $Context.tokens
    # The loop shape proves these two fields. The writable zh-tw literal is
    # separately located in the lookup table and has one consumer per key.
    $enIndex = if ($null -ne $Loop.zhCnFieldIndex) { $Loop.zhCnFieldIndex - 6 } else { $Loop.zhTwFieldIndex - 6 }
    $null = $Context.provenLanguageFields.Add($Loop.zhTwFieldIndex + 1)
    foreach ($field in $Loop.fields.Values) {
        $index = $field.fieldStartIndex
        if ([string]::Equals($tokens[$index].text, '[')) { $index++ }
        $null = $Context.provenLanguageFields.Add($index)
    }
    $enField = [ordered]@{
        fieldStartIndex = $enIndex; valueStartIndex = $enIndex + 2; valueEndIndex = $enIndex + 4
        separatorIndex = $enIndex + 5
    }
    foreach ($name in $Context.moodNames) {
        $key = $Loop.prefix + $name
        $source = New-ExpressionRecord -Text $Context.text -Tokens $tokens -Field $enField -BomLength $Context.bomLength -KnownStringLiteral
        $source.constantValue = 'Disable ' + $name.Replace('_', ' ')
        $source.canonical = '"' + $source.constantValue + '"'
        $translation = New-ExpressionRecord -Text $Context.text -Tokens $tokens -Field $Loop.fields[$name] -BomLength $Context.bomLength -KnownStringLiteral
        $translation.constantValue = '停用 ' + (ConvertFrom-LuaKeyString $translation.raw -RequireUtf8)
        $translation.canonical = ConvertTo-Json -InputObject $translation.constantValue -Compress
        $Context.units.Add([pscustomobject]@{
            sourceId = $Context.sourceId; containerPath = '$'; key = $key; blockedReason = $null
            sourceExpression = $source; zhTwExpression = $translation; tableOpenByte = $null; tableCloseByte = $null
            generated = $true; generatedBinding = [ordered]@{ kind = 'mood-list-loop'; name = $name }
        })
    }
    $Context.moodExpanded = $true
}

$script:luaNativeBackendContainer = 'backend'
# The only accepted native backend registration. It must directly follow the
# literal native table declaration and directly precede the outer return.
$script:luaNativeBackendTail = @'
local localization_manager = Managers.localization
local language = localization_manager:language()
local backend_localizations = {}
for key, translations in pairs(native_localization) do
    backend_localizations[key] = translations[language] or translations.en
end
localization_manager:append_backend_localizations(backend_localizations)
localization_manager:reset_cache()
'@
# Each name has this exact number of binding references, all inside the proven span.
$script:luaNativeBackendNames = [ordered]@{
    native_localization = 2; Managers = 1; localization_manager = 4; language = 2
    backend_localizations = 3; key = 2; translations = 3
}

function Test-LuaNativeBackendTable {
    param([object[]] $Tokens, [int] $Open, [int] $Close)
    # Every entry is a game localization key mapped to a table of literal strings.
    $keys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $position = $Open + 1
    while ($position -lt $Close) {
        $keyEnd = if ([string]::Equals($Tokens[$position].text, '[')) { $position + 2 } else { $position }
        if (($keyEnd + 2) -ge $Close -or ($keyEnd -ne $position -and
                ($Tokens[$position + 1].type -cne 'string' -or -not [string]::Equals($Tokens[$keyEnd].text, ']'))) -or
            ($keyEnd -eq $position -and $Tokens[$position].type -cne 'identifier') -or
            -not [string]::Equals($Tokens[$keyEnd + 1].text, '=') -or -not [string]::Equals($Tokens[$keyEnd + 2].text, '{')) { return $false }
        try { $key = Get-LuaKey $Tokens $position $keyEnd } catch { return $false }
        if ($key -cnotmatch '\A[A-Za-z_][A-Za-z0-9_]*\z' -or -not $keys.Add($key)) { return $false }
        $innerOpen = $keyEnd + 2
        $innerClose = Get-MatchingTokenIndex $Tokens $innerOpen '{' '}'
        if ($innerClose -ge $Close) { return $false }
        $languages = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $inner = $innerOpen + 1
        while ($inner -lt $innerClose) {
            $languageEnd = if ([string]::Equals($Tokens[$inner].text, '[')) { $inner + 2 } else { $inner }
            $value = $languageEnd + 2
            if ($value -ge $innerClose -or ($languageEnd -ne $inner -and
                    ($Tokens[$inner + 1].type -cne 'string' -or -not [string]::Equals($Tokens[$languageEnd].text, ']'))) -or
                ($languageEnd -eq $inner -and $Tokens[$inner].type -cne 'identifier') -or
                -not [string]::Equals($Tokens[$languageEnd + 1].text, '=') -or $Tokens[$value].type -cne 'string') { return $false }
            try {
                $language = Get-LuaKey $Tokens $inner $languageEnd
                $null = ConvertFrom-LuaKeyString $Tokens[$value].text -RequireUtf8
            }
            catch { return $false }
            if ($language -cnotmatch '\A[a-z]{2}(-[a-z]{2})?\z' -or -not $languages.Add($language)) { return $false }
            $inner = $value + 1
            if ($inner -lt $innerClose) {
                if (-not @(',', ';').Contains($Tokens[$inner].text)) { return $false }
                $inner++
            }
        }
        if (-not $languages.Contains('en')) { return $false }
        $position = $innerClose + 1
        if ($position -lt $Close) {
            if (-not @(',', ';').Contains($Tokens[$position].text)) { return $false }
            $position++
        }
    }
    $keys.Count -gt 0
}

function Get-LuaNativeBackendLocalization {
    param($Context, [string] $Accumulator, [int] $ReturnIndex)
    $tokens = $Context.tokens
    if ($script:luaNativeBackendNames.Contains($Accumulator) -or -not $Context.references.ContainsKey('native_localization')) { return }
    $declaration = @($Context.references['native_localization'] | Where-Object { -not (Test-LuaReferenceIsField $Context $_) })[0]
    $start = $declaration - 1
    if ($start -lt 0 -or ($declaration + 2) -ge $ReturnIndex -or -not [string]::Equals($tokens[$start].text, 'local') -or
        -not $Context.layout.depths.ContainsKey($start) -or $Context.layout.depths[$start] -ne 0 -or
        -not [string]::Equals($tokens[$declaration + 1].text, '=') -or -not [string]::Equals($tokens[$declaration + 2].text, '{')) { return }
    $close = Get-MatchingTokenIndex $tokens ($declaration + 2) '{' '}'
    # Everything between the native table and the outer return is the fixed tail.
    $tailEnd = $ReturnIndex - 1
    if (-not (Test-LuaExactTokens $tokens ($close + 1) $tailEnd $script:luaNativeBackendTail)) { return }
    # A name used outside the span could alias, mutate, shadow, or re-register the table.
    foreach ($entry in $script:luaNativeBackendNames.GetEnumerator()) {
        if (-not $Context.references.ContainsKey($entry.Key)) { return }
        $bindings = @($Context.references[$entry.Key] | Where-Object { -not (Test-LuaReferenceIsField $Context $_) })
        if ($bindings.Count -ne $entry.Value) { return }
        foreach ($index in $bindings) { if ($index -le $start -or $index -gt $tailEnd) { return } }
    }
    if (-not (Test-LuaUnshadowedPrimitive $Context 'pairs') -or
        -not (Test-LuaNativeBackendTable $tokens ($declaration + 2) $close)) { return }
    [pscustomobject]@{ start = $start; end = $tailEnd; open = $declaration + 2; close = $close }
}

function Test-LuaNativeBackendLocalizationSource {
    param([Parameter(Mandatory)][AllowEmptyString()][string] $Text)
    # Execution binds the localization manager model only for this exact proven shape.
    try { $tokens = @(Get-LuaTokens -Text $Text) }
    catch { return $false }
    $last = $tokens.Count - 1
    while ($last -ge 0 -and [string]::Equals($tokens[$last].text, ';')) { $last-- }
    if ($last -lt 2 -or $tokens[$last].type -cne 'identifier' -or -not [string]::Equals($tokens[$last - 1].text, 'return')) { return $false }
    try { $layout = Get-LuaStatementLayout $tokens }
    catch { return $false }
    if ($layout.outerReturns.Count -ne 1 -or $layout.outerGotoOrLabel -or $layout.depths[$last - 1] -ne 0) { return $false }
    $references = [Collections.Generic.Dictionary[string, Collections.Generic.List[int]]]::new([StringComparer]::Ordinal)
    for ($index = 0; $index -lt $tokens.Count; $index++) {
        if ($tokens[$index].type -cne 'identifier') { continue }
        $name = $tokens[$index].text
        if (-not $references.ContainsKey($name)) { $references.Add($name, [Collections.Generic.List[int]]::new()) }
        $references[$name].Add($index)
    }
    $context = [pscustomobject]@{ tokens = $tokens; layout = $layout; references = $references }
    try { $null -ne (Get-LuaNativeBackendLocalization $context $tokens[$last].text ($last - 1)) }
    catch { $false }
}

# The tokenizer reports keywords as identifiers; an alias key may not be one.
$script:luaAliasKeywords = [Collections.Generic.HashSet[string]]::new([string[]]@('and', 'break', 'do', 'else', 'elseif', 'end',
    'false', 'for', 'function', 'goto', 'if', 'in', 'local', 'nil', 'not', 'or', 'repeat', 'return', 'then', 'true', 'until', 'while'),
    [StringComparer]::Ordinal)

function Test-LuaAccumulatorAliasTarget {
    param($Context, [string] $Key)
    # The target is exactly one unblocked literal language table of the initial table, without nested units.
    $targets = @($Context.units | Where-Object {
        [string]::Equals($_.containerPath, '$') -and [string]::Equals($_.key, $Key, [StringComparison]::Ordinal)
    })
    $targets.Count -eq 1 -and -not $targets[0].blockedReason -and $null -ne $targets[0].tableOpenByte -and
        -not $Context.descendantsByRoot.ContainsKey($Key)
}

function Test-LuaAccumulatorAliasKeyFresh {
    param($Context, [string] $Key)
    # The alias may not overwrite or extend any key path already present in the table.
    $path = Join-LuaContainerPath '$' $Key
    foreach ($known in $Context.keyPaths) {
        if ([string]::Equals($known, $path, [StringComparison]::Ordinal) -or
            $known.StartsWith($path + '.', [StringComparison]::Ordinal) -or
            $known.StartsWith($path + '[', [StringComparison]::Ordinal)) { return $false }
    }
    foreach ($unit in $Context.units) {
        if ([string]::Equals($unit.key, $Key, [StringComparison]::Ordinal) -and
            ([string]::Equals($unit.containerPath, '$') -or [string]::Equals($unit.containerPath, '$generated'))) { return $false }
    }
    $true
}

function Get-LuaAccumulatorAlias {
    param($Context, [int[]] $References, [int] $Declaration, [int] $ReturnIndex)
    # The only accepted alias: one top-level `acc.NEW = acc.OLD` between the
    # literal accumulator table and the outer return. The accumulator has no
    # other reference, OLD is a single literal language table of that initial
    # table, and NEW is a fresh key. NEW then shares OLD's table: it is not a
    # unit of its own, and only OLD's table is ever written back.
    $tokens = $Context.tokens
    # Exactly the declaration, both alias sides and the return. This also
    # excludes a deferred table assignment, and places the alias after the
    # initial table: a reference inside the table is not a top-level statement.
    if ($References.Count -ne 4) { return }
    $alias = $References[1]
    if ($References[0] -ne $Declaration -or $References[2] -ne ($alias + 4) -or $References[3] -ne ($ReturnIndex + 1)) { return }
    if (-not $Context.layout.depths.ContainsKey($alias) -or $Context.layout.depths[$alias] -ne 0 -or @('local', '.', ':', ',', '=').Contains($tokens[$alias - 1].text)) { return }
    if (-not [string]::Equals($tokens[$alias + 1].text, '.') -or $tokens[$alias + 2].type -cne 'identifier' -or -not [string]::Equals($tokens[$alias + 3].text, '=') -or -not [string]::Equals($tokens[$alias + 5].text, '.') -or $tokens[$alias + 6].type -cne 'identifier' -or $script:luaAliasKeywords.Contains($tokens[$alias + 2].text) -or $script:luaAliasKeywords.Contains($tokens[$alias + 6].text)) { return }
    if (-not (Test-LuaTableStatementBoundary $tokens ($alias + 6))) { return }
    $newKey = [string]$tokens[$alias + 2].text
    $oldKey = [string]$tokens[$alias + 6].text
    if (-not (Test-LuaAccumulatorAliasTarget $Context $oldKey)) { return }
    if (-not (Test-LuaAccumulatorAliasKeyFresh $Context $newKey)) { return }
    [pscustomobject]@{ start = $alias; end = $alias + 6; key = $newKey; targetKey = $oldKey }
}

# Another Scoreboard (Nexus 1203) is the only mod allowed to build localization
# rows from a sideloaded enemy registry. The prelude and the loop are matched
# token for token; any other mod, path, category list or loop body stays unproven.
$script:luaEnemyRegistryMod = 'AnotherScoreboard'
$script:luaEnemyRegistrySideload = 'AnotherScoreboard/scripts/mods/AnotherScoreboard/AnotherScoreboard_enemies'
$script:luaEnemyRegistryRelativePath = 'scripts/mods/AnotherScoreboard/AnotherScoreboard_enemies.lua'
$script:luaEnemyRegistryAccumulator = 'localization'
$script:luaEnemyRegistryPrelude = @'
local mod = get_mod("AnotherScoreboard")
local enemies = mod:io_dofile("AnotherScoreboard/scripts/mods/AnotherScoreboard/AnotherScoreboard_enemies")
'@
$script:luaEnemyRegistryLoop = @'
for _, category in ipairs({ "specials", "elites" }) do
	for _, enemy in ipairs(enemies[category]) do
		localization[enemy.label] = {
			en = enemy.name.en,
			["zh-cn"] = enemy.name["zh-cn"],
			["zh-tw"] = enemy.name["zh-tw"],
		}
	end
end
'@
$script:luaEnemyRegistryCategories = @('specials', 'elites')
# Each name has exactly this number of binding references: those of the prelude and the loop.
$script:luaEnemyRegistryNames = [ordered]@{ mod = 2; get_mod = 1; enemies = 2; _ = 2; category = 2; enemy = 5; ipairs = 2 }

function Get-LuaEnemyRegistryLoop {
    param($Context, [string] $Accumulator, [int[]] $References, [int] $Declaration, [int] $InitialClose, [int] $ReturnIndex)
    $tokens = $Context.tokens
    # The prelude is the first two statements and directly precedes `local localization = {`.
    $preludeCount = @(Get-LuaTokens -Text $script:luaEnemyRegistryPrelude).Count
    if ($Declaration -ne ($preludeCount + 1) -or -not (Test-LuaExactTokens $tokens 0 ($preludeCount - 1) $script:luaEnemyRegistryPrelude)) { return }
    # The loop directly follows the literal table and directly precedes the outer return.
    $start = $InitialClose + 1
    $end = $ReturnIndex - 1
    if ($start -gt $end -or -not $Context.layout.depths.ContainsKey($start) -or $Context.layout.depths[$start] -ne 0 -or
        -not (Test-LuaExactTokens $tokens $start $end $script:luaEnemyRegistryLoop)) { return }
    # The accumulator is referenced only by its declaration, the loop write and the return;
    # the exact loop names `localization`, so this also fixes the accumulator's name.
    $loopTokens = @(Get-LuaTokens -Text $script:luaEnemyRegistryLoop)
    $loopReference = $start + @(0..($loopTokens.Count - 1) | Where-Object { [string]::Equals($loopTokens[$_].text, $script:luaEnemyRegistryAccumulator) })[0]
    if ($References.Count -ne 3 -or $References[0] -ne $Declaration -or $References[1] -ne $loopReference -or $References[2] -ne ($ReturnIndex + 1)) { return }
    foreach ($entry in $script:luaEnemyRegistryNames.GetEnumerator()) {
        if (-not $Context.references.ContainsKey($entry.Key)) { return }
        # The exact prelude and loop already hold this many references, so none is elsewhere.
        $bindings = @($Context.references[$entry.Key] | Where-Object { -not (Test-LuaReferenceIsField $Context $_) })
        if ($bindings.Count -ne $entry.Value) { return }
    }
    if (-not (Test-LuaUnshadowedPrimitive $Context 'ipairs') -or -not (Test-LuaUnshadowedPrimitive $Context 'get_mod')) { return }
    [pscustomobject]@{ sideloadStart = 7; sideloadEnd = $preludeCount - 1; start = $start; end = $end; reference = $loopReference }
}

function Read-LuaEnemyRegistryTable {
    param([object[]] $Tokens, [int] $Open)
    # Only literal constructors: strings, unsigned numbers, booleans and nested
    # tables, keyed by names, bracketed strings, or position. Anything else throws.
    if ($Open -ge $Tokens.Count -or -not [string]::Equals($Tokens[$Open].text, '{')) { throw 'value' }
    $close = Get-MatchingTokenIndex $Tokens $Open '{' '}'
    $fields = [Collections.Generic.List[object]]::new()
    $keys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $position = $Open + 1
    while ($position -lt $close) {
        $key = $null
        $keyIsName = $false
        if ([string]::Equals($Tokens[$position].text, '[')) {
            if ($Tokens[$position + 1].type -cne 'string' -or -not [string]::Equals($Tokens[$position + 2].text, ']') -or
                -not [string]::Equals($Tokens[$position + 3].text, '=')) { throw 'key' }
            $key = ConvertFrom-LuaKeyString -Literal $Tokens[$position + 1].text -RequireUtf8
            $position += 4
        }
        elseif ($Tokens[$position].type -ceq 'identifier' -and ($position + 1) -lt $close -and [string]::Equals($Tokens[$position + 1].text, '=')) {
            $key = $Tokens[$position].text
            $keyIsName = $true
            if ($script:luaAliasKeywords.Contains($key)) { throw 'key' }
            $position += 2
        }
        if ($null -ne $key -and -not $keys.Add($key)) { throw 'duplicate key' }
        $valueIndex = $position
        $token = $Tokens[$valueIndex]
        $value = $null
        if ($token.type -ceq 'string') { $value = ConvertFrom-LuaKeyString -Literal $token.text -RequireUtf8; $valueEnd = $valueIndex }
        elseif ($token.type -ceq 'number' -or ($token.type -ceq 'identifier' -and @('true', 'false').Contains($token.text))) { $valueEnd = $valueIndex }
        elseif ([string]::Equals($token.text, '{')) {
            $value = Read-LuaEnemyRegistryTable $Tokens $valueIndex
            $valueEnd = $value.close
        }
        else { throw 'value' }
        $fields.Add([pscustomobject]@{ key = $key; keyIsName = $keyIsName; token = $token; value = $value; valueIndex = $valueIndex })
        $position = $valueEnd + 1
        if ($position -lt $close) {
            if (-not @(',', ';').Contains($Tokens[$position].text)) { throw 'separator' }
            $position++
        }
    }
    [pscustomobject]@{ open = $Open; close = $close; fields = @($fields) }
}

function Get-LuaEnemyRegistryField {
    param($Table, [string] $Key)
    foreach ($field in $Table.fields) {
        if ([string]::Equals($field.key, $Key, [StringComparison]::Ordinal)) { return $field }
    }
    $null
}

function Add-LuaEnemyRegistryUnits {
    param($Context, [byte[]] $Bytes, [scriptblock] $SyntaxCompilerForTest, [string] $LuaJitPath, [string] $LuaJitReceiptPath)
    # Each specials/elites entry becomes a `$.<label>` unit whose translatable
    # source is that entry's literal name table in the registry file. The units
    # carry registry byte offsets and are written back only in that file.
    $Context.enemyRegistry = [ordered]@{ sideloadPath = $script:luaEnemyRegistrySideload; relativePath = $script:luaEnemyRegistryRelativePath; sha256 = $null }
    if ($null -eq $Bytes) { $Context.enemyRegistryReason = 'enemy_registry_source_unavailable'; return }
    $sha = Get-LuaScannerSha256 -Bytes $Bytes
    $Context.enemyRegistry.sha256 = $sha
    $Context.enemyRegistry.size = $Bytes.LongLength
    $bomLength = if ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF) { 3 } else { 0 }
    $Context.enemyRegistry.bom = $bomLength -eq 3
    $Context.enemyRegistry.newline = $null
    $fail = { param($detail) $Context.enemyRegistryReason = 'enemy_registry_unproven: ' + $detail }
    $syntax = Get-LuaSyntaxStatus $Bytes $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
    if (-not [string]::Equals($syntax, 'valid')) { & $fail $syntax; return }
    try { $text = [Text.UTF8Encoding]::new($false, $true).GetString($Bytes, $bomLength, $Bytes.Length - $bomLength) }
    catch { & $fail 'utf8'; return }
    $Context.enemyRegistry.newline = if ($text.Contains("`r`n")) { if ($text.Replace("`r`n", '').Contains("`n") -or $text.Replace("`r`n", '').Contains("`r")) { 'mixed' } else { 'crlf' } }
        elseif ($text.Contains("`r")) { 'mixed' } else { 'lf' }
    if ([string]::Equals($Context.enemyRegistry.newline, 'mixed')) { & $fail 'mixed newlines'; return }
    try { $tokens = @(Get-LuaTokens -Text $text) } catch { & $fail 'lexical'; return }
    $last = $tokens.Count - 1
    while ($last -ge 0 -and [string]::Equals($tokens[$last].text, ';')) { $last-- }
    if ($last -lt 2 -or -not [string]::Equals($tokens[0].text, 'return') -or -not [string]::Equals($tokens[1].text, '{')) { & $fail 'return shape'; return }
    try {
        $root = Read-LuaEnemyRegistryTable $tokens 1
        if ($root.close -ne $last) { throw 'return shape' }
        if (@($root.fields | Where-Object { -not $_.keyIsName }).Count) { throw 'category key' }
        $labels = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $entries = foreach ($category in $script:luaEnemyRegistryCategories) {
            $field = Get-LuaEnemyRegistryField $root $category
            if ($null -eq $field -or $field.value -isnot [pscustomobject]) { throw "category $category" }
            foreach ($item in $field.value.fields) {
                if ($null -ne $item.key -or $item.value -isnot [pscustomobject]) { throw "entry in $category" }
                if (@($item.value.fields | Where-Object { -not $_.keyIsName }).Count) { throw "entry in $category" }
                $label = Get-LuaEnemyRegistryField $item.value 'label'
                $name = Get-LuaEnemyRegistryField $item.value 'name'
                if ($null -eq $label -or $label.token.type -cne 'string' -or $label.value -isnot [string] -or
                    $label.value -cnotmatch '\A[A-Za-z_][A-Za-z0-9_]*\z' -or $script:luaAliasKeywords.Contains($label.value)) { throw "label in $category" }
                if (-not $labels.Add($label.value)) { throw "duplicate label $($label.value)" }
                if (-not (Test-LuaAccumulatorAliasKeyFresh $Context $label.value)) { throw "label collides $($label.value)" }
                if ($null -eq $name -or $name.value -isnot [pscustomobject]) { throw "name of $($label.value)" }
                $languages = @($name.value.fields | ForEach-Object { $_.key })
                if (@($name.value.fields | Where-Object { $_.token.type -cne 'string' -or $_.key -cnotin @('en', 'zh-cn', 'zh-tw') }).Count -or
                    -not $languages.Contains('en')) { throw "name of $($label.value)" }
                [pscustomobject]@{ label = $label.value; open = $name.value.open }
            }
        }
        $units = [Collections.Generic.List[object]]::new()
        $gaps = [Collections.Generic.List[object]]::new()
        foreach ($entry in @($entries)) {
            $before = $units.Count
            $null = Read-LuaTable -Text $text -Tokens $tokens -OpenIndex $entry.open -ContainerPath '$' -AssignedKey $entry.label `
                -SourceId $Context.sourceId -Units $units -BomLength $bomLength -SourceGaps $gaps -KeyPaths ([Collections.Generic.List[string]]::new()) `
                -NumericConcatenations ([Collections.Generic.List[object]]::new()) -Calls ([Collections.Generic.SortedDictionary[int, object]]::new())
            if (($units.Count - $before) -ne 1 -or $gaps.Count) { throw "name of $($entry.label)" }
            $unit = $units[$before]
            if (-not [string]::Equals($unit.containerPath, '$') -or -not [string]::Equals($unit.key, $entry.label, [StringComparison]::Ordinal) -or
                $unit.blockedReason -or $null -eq $unit.sourceExpression -or $null -eq (Get-LuaExecutionLiteral $unit.sourceExpression.raw) -or
                ($null -ne $unit.zhTwExpression -and $null -eq (Get-LuaExecutionLiteral $unit.zhTwExpression.raw))) { throw "name of $($entry.label)" }
            $unit | Add-Member -NotePropertyName sideloadPath -NotePropertyValue $script:luaEnemyRegistrySideload
        }
    }
    catch { & $fail ([string]$_.Exception.Message); return }
    foreach ($unit in $units) { $Context.units.Add($unit) }
}

function Get-LuaEnemyRegistrySelfModIdentity {
    param([Parameter(Mandatory)][AllowEmptyString()][string] $Text)
    # Execution binds get_mod("AnotherScoreboard") to the executing mod only for
    # the exact proven enemy registry shape; the file has no self guard.
    try { $tokens = @(Get-LuaTokens -Text $Text) }
    catch { return }
    $last = $tokens.Count - 1
    while ($last -ge 0 -and [string]::Equals($tokens[$last].text, ';')) { $last-- }
    if ($last -lt 2 -or -not [string]::Equals($tokens[$last].text, $script:luaEnemyRegistryAccumulator) -or
        -not [string]::Equals($tokens[$last - 1].text, 'return')) { return }
    try { $layout = Get-LuaStatementLayout $tokens }
    catch { return }
    if ($layout.outerReturns.Count -ne 1 -or $layout.outerGotoOrLabel -or $layout.depths[$last - 1] -ne 0) { return }
    $references = [Collections.Generic.Dictionary[string, Collections.Generic.List[int]]]::new([StringComparer]::Ordinal)
    for ($index = 0; $index -lt $tokens.Count; $index++) {
        if ($tokens[$index].type -cne 'identifier') { continue }
        $name = $tokens[$index].text
        if (-not $references.ContainsKey($name)) { $references.Add($name, [Collections.Generic.List[int]]::new()) }
        $references[$name].Add($index)
    }
    $context = [pscustomobject]@{ tokens = $tokens; layout = $layout; references = $references }
    try {
        $accumulatorReferences = @($references[$script:luaEnemyRegistryAccumulator] | Where-Object { -not (Test-LuaReferenceIsField $context $_) })
        if ($accumulatorReferences.Count -lt 1) { return }
        $declaration = $accumulatorReferences[0]
        if (($declaration + 2) -ge $tokens.Count -or -not [string]::Equals($tokens[$declaration - 1].text, 'local') -or
            -not [string]::Equals($tokens[$declaration + 1].text, '=') -or -not [string]::Equals($tokens[$declaration + 2].text, '{')) { return }
        $initialClose = Get-MatchingTokenIndex $tokens ($declaration + 2) '{' '}'
        $loop = Get-LuaEnemyRegistryLoop $context $script:luaEnemyRegistryAccumulator $accumulatorReferences $declaration $initialClose ($last - 1)
        if ($null -eq $loop) { return }
    }
    catch { return }
    ConvertFrom-LuaKeyString ('"' + $script:luaEnemyRegistryMod + '"') -AsByteIdentity
}

function Get-LuaEnemyRegistrySideloads {
    param([Collections.IDictionary] $Document)
    # The registry bytes a proven document was scanned with, for controlled execution.
    if ($null -eq $Document -or -not $Document.Contains('enemyRegistryBytes') -or $Document.enemyRegistryBytes -isnot [byte[]]) { return ,@() }
    $bytes = [byte[]]$Document.enemyRegistryBytes
    ,@([ordered]@{ path = $script:luaEnemyRegistrySideload; bytes = $bytes; sha256 = Get-LuaScannerSha256 -Bytes $bytes })
}

function Add-LuaAccumulatorUnits {
    param($Context)
    $tokens = $Context.tokens
    $last = $tokens.Count - 1
    while ($last -ge 0 -and [string]::Equals($tokens[$last].text, ';')) { $last-- }
    if ($last -lt 2 -or $tokens[$last].type -cne 'identifier' -or -not [string]::Equals($tokens[$last - 1].text, 'return')) { return }
    $accumulator = $tokens[$last].text
    if (@('nil', 'true', 'false').Contains($accumulator)) { return }
    $Context.layout = Get-LuaStatementLayout $tokens
    if ($Context.layout.depths[$last - 1] -ne 0) { return }
    $references = [Collections.Generic.Dictionary[string, Collections.Generic.List[int]]]::new([StringComparer]::Ordinal)
    for ($index = 0; $index -lt $tokens.Count; $index++) {
        Invoke-LuaScannerProgressHeartbeat
        if ($tokens[$index].type -cne 'identifier') { continue }
        $name = $tokens[$index].text
        if (-not $references.ContainsKey($name)) { $references.Add($name, [Collections.Generic.List[int]]::new()) }
        $references[$name].Add($index)
    }
    $Context.references = $references
    $accumulatorReferences = @($references[$accumulator] | Where-Object { -not (Test-LuaReferenceIsField $Context $_) })
    $declarations = @($accumulatorReferences | Where-Object {
        $_ -gt 0 -and $_ -lt ($last - 1) -and $Context.layout.depths.ContainsKey($_) -and
        $Context.layout.depths[$_] -eq 0 -and [string]::Equals($tokens[$_ - 1].text, 'local')
    })
    if ($declarations.Count -eq 0) { return }
    $declaration = $declarations[0]
    $initial = $declaration
    if ([string]::Equals($tokens[$declaration + 1].text, ';') -or $tokens[$declaration + 1].type -ceq 'identifier') {
        $deferred = @($accumulatorReferences | Where-Object { $_ -gt $declaration })
        if ($deferred.Count -gt 0) { $initial = $deferred[0] }
    }
    if (($initial + 2) -ge $tokens.Count -or -not [string]::Equals($tokens[$initial + 1].text, '=') -or -not [string]::Equals($tokens[$initial + 2].text, '{')) {
        $writes = @($accumulatorReferences | Where-Object { $null -ne (Get-LuaAccumulatorAssignment $tokens $_) })
        if ($writes.Count -gt 0) { Add-LuaGeneratedBlock $Context $accumulator 'localization_accumulator_unproven' }
        return
    }
    $Context.namedAccumulator = $true
    if ($declarations.Count -gt 1) {
        Add-LuaGeneratedBlock $Context $accumulator 'localization_accumulator_reassigned'
        return
    }
    if ($Context.layout.outerReturns.Count -ne 1 -or $Context.layout.outerGotoOrLabel) {
        Add-LuaGeneratedBlock $Context $accumulator 'generated_control_flow_unproven'
        return
    }
    $initialClose = Get-MatchingTokenIndex $tokens ($initial + 2) '{' '}'
    if (-not $Context.layout.depths.ContainsKey($initial) -or $Context.layout.depths[$initial] -ne 0 -or
        -not (Test-LuaTableStatementBoundary $tokens $initialClose)) {
        Add-LuaGeneratedBlock $Context $accumulator 'localization_accumulator_unproven'
        return
    }
    Add-LuaAccumulatorRootTable $Context ($initial + 2)
    $Context.provenStatements[$declaration - 1] = if ($initial -eq $declaration) { $initialClose } else { $declaration }
    if ($initial -ne $declaration) { $Context.provenStatements[$initial] = $initialClose }
    $Context.provenStatements[$last - 1] = $last
    $alias = Get-LuaAccumulatorAlias $Context $accumulatorReferences $declaration ($last - 1)
    if ($null -ne $alias) {
        $Context.provenStatements[$alias.start] = $alias.end
        $Context.keyPaths.Add((Join-LuaContainerPath '$' $alias.key))
        $Context.accumulatorAlias = $alias
        $accumulatorReferences = @($accumulatorReferences | Where-Object { $_ -ne $alias.start -and $_ -ne ($alias.start + 4) })
    }
    $enemyLoop = Get-LuaEnemyRegistryLoop $Context $accumulator $accumulatorReferences $declaration $initialClose ($last - 1)
    if ($null -ne $enemyLoop) {
        $Context.provenStatements[$enemyLoop.sideloadStart] = $enemyLoop.sideloadEnd
        $Context.provenStatements[$enemyLoop.start] = $enemyLoop.end
        # The loop body's language fields read the registry's name tables, which become the units.
        for ($index = $enemyLoop.start; $index -le $enemyLoop.end; $index++) { $null = $Context.provenLanguageFields.Add($index) }
        $accumulatorReferences = @($accumulatorReferences | Where-Object { $_ -ne $enemyLoop.reference })
        $Context.enemyRegistryLoop = $enemyLoop
    }
    $native = Get-LuaNativeBackendLocalization $Context $accumulator ($last - 1)
    if ($null -ne $native -and $native.start -gt $initialClose) {
        $Context.provenStatements[$native.start] = $native.end
        $null = Read-LuaTable -Text $Context.text -Tokens $tokens -OpenIndex $native.open -ContainerPath $script:luaNativeBackendContainer -AssignedKey $null `
            -SourceId $Context.sourceId -Units $Context.units -BomLength $Context.bomLength -SourceGaps $Context.sourceGaps -KeyPaths $Context.keyPaths -ReviewedPath $Context.reviewedPath -NumericConcatenations $Context.numericConcatenations -Calls $Context.calls
    }

    $generator = Get-LuaPositionalGenerator $Context $accumulator
    $Context.sidecarPath = Get-LuaGeneratedSidecarPath $Context $generator
    $mood = Get-LuaMoodLocalizedPassthrough $Context $accumulator $initialClose
    $gameLocalized = @(Get-LuaGameLocalizedPassthrough $Context $accumulator $initialClose)
    if ($null -ne $mood -and -not $mood.localized) { $gameLocalized += $mood }
    $literalLoops = @(
        if ($Context.references.ContainsKey('ipairs') -and (Test-LuaUnshadowedPrimitive $Context 'ipairs')) {
            foreach ($iterator in $Context.references['ipairs']) {
                if ($null -ne $Context.enemyRegistryLoop -and $iterator -ge $Context.enemyRegistryLoop.start -and $iterator -le $Context.enemyRegistryLoop.end) { continue }
                Get-LuaLiteralListLoop $Context $accumulator $iterator $initialClose
            }
        }
    )
    $events = [Collections.Generic.SortedDictionary[int, object]]::new()
    $coveredReferences = [Collections.Generic.HashSet[int]]::new()
    if ($null -ne $mood -and $mood.localized) {
        $Context.provenStatements[$mood.start] = $mood.end
        $events.Add($mood.start, [pscustomobject]@{ type = 'moodLoop' })
        for ($index = $mood.start + 1; $index -lt $mood.end; $index++) { $null = $coveredReferences.Add($index) }
    }
    foreach ($loop in $gameLocalized) {
        $Context.provenStatements[$loop.start] = $loop.end
        $events.Add($loop.start, [pscustomobject]@{ type = 'gameLocalizedPassthrough' })
        for ($index = $loop.start + 1; $index -lt $loop.end; $index++) { $null = $coveredReferences.Add($index) }
    }
    foreach ($loop in $literalLoops) {
        $Context.provenStatements[$loop.start] = $loop.end
        $events.Add($loop.start, [pscustomobject]@{ type = 'literalListLoop'; loop = $loop })
        for ($index = $loop.start + 1; $index -lt $loop.end; $index++) { $null = $coveredReferences.Add($index) }
    }
    if ($null -ne $generator) {
        $Context.provenStatements[$generator.start - 2] = $generator.end
        foreach ($entry in $generator.calls.GetEnumerator()) {
            $Context.provenStatements[$entry.Key] = Get-MatchingTokenIndex $tokens ($entry.Key + 1) '(' ')'
            $events.Add($entry.Key, [pscustomobject]@{ type = 'positional'; arguments = $entry.Value })
        }
        foreach ($index in $generator.unresolved) {
            $events.Add($index, [pscustomobject]@{ type = 'unresolvedPositional' })
        }
    }

    foreach ($index in $accumulatorReferences) {
        if ($index -in @($declaration, $initial, $last)) { continue }
        if ($coveredReferences.Contains($index)) { continue }
        if ($null -ne $generator -and $index -gt $generator.start -and $index -lt $generator.end -and $initial -lt $generator.start) { continue }
        $assignment = Get-LuaAccumulatorAssignment $tokens $index
        if ($null -ne $assignment) {
            $events.Add($index, [pscustomobject]@{ type = 'assignment'; assignment = $assignment })
            continue
        }
        if ([string]::Equals($tokens[$index + 1].text, '=')) {
            $events.Add($index, [pscustomobject]@{ type = 'reassignment' })
            continue
        }
        $events.Add($index, [pscustomobject]@{ type = 'reference' })
    }

    $hasWritten = $false
    $templateGenerators = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    $literalLoopOutputs = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    foreach ($entry in $events.GetEnumerator()) {
        Invoke-LuaScannerProgressHeartbeat
        $index = $entry.Key
        switch ($entry.Value.type) {
            'moodLoop' { Add-LuaMoodUnits $Context $mood }
            'literalListLoop' { Add-LuaLiteralListLoop $Context $entry.Value.loop $literalLoopOutputs }
            'reassignment' {
                if (-not $hasWritten -and $index -gt $initialClose -and $initialClose -eq ($initial + 3) -and
                    $Context.layout.depths[$index] -eq 0 -and -not @('local', '.', ':', ',').Contains($tokens[$index - 1].text) -and
                    [string]::Equals($tokens[$index + 2].text, '{')) {
                    $close = Get-MatchingTokenIndex $tokens ($index + 2) '{' '}'
                    if (Test-LuaTableStatementBoundary $tokens $close) {
                        $Context.provenStatements[$index] = $close
                        Add-LuaAccumulatorRootTable $Context ($index + 2)
                        $hasWritten = $true
                        continue
                    }
                }
                Add-LuaGeneratedBlock $Context $accumulator 'localization_accumulator_reassigned'
            }
            'positional' {
                if ($generator.reason) { Add-LuaGeneratedBlock $Context $accumulator $generator.reason }
                elseif ($initial -gt $generator.start) { Add-LuaGeneratedBlock $Context $accumulator 'localization_accumulator_unproven' }
                else { Add-LuaPositionalRows $Context $entry.Value.arguments $generator.allowedReferences $generator.ambiguousTables }
            }
            'unresolvedPositional' {
                $key = if ([string]::Equals($tokens[$index + 1].text, '(')) {
                    $close = Get-MatchingTokenIndex $tokens ($index + 1) '(' ')'
                    Get-CanonicalTokenText $tokens $index $close
                } else { $tokens[$index].text }
                $conditionalSidecar = $null -ne $Context.sidecarPath -and $index -in $Context.sidecarPath.conditionalCallIndices
                Add-LuaGeneratedBlock $Context $key 'unsupported_generated_localization_call' -ConditionalZhTwSidecar:$conditionalSidecar
            }
            'assignment' {
                $assignment = $entry.Value.assignment
                $outputs = @(
                    if ($Context.layout.depths[$index] -eq 0 -and -not @('local', '.', ':', ',', '=').Contains($tokens[$index - 1].text) -and
                        (Test-LuaTableStatementBoundary $tokens $assignment.tableEnd)) {
                        $key = Get-LuaLiteralAccumulatorKey $tokens $index $assignment
                        if ($key) { [pscustomobject]@{ key = $key; binding = $null } }
                    }
                    elseif ($assignment.tableEnd -ge 0) { Get-LuaLimitedFormatOutputs $Context $index $assignment }
                )
                if ($index -gt $initialClose -and $outputs.Count -gt 0) {
                    if ($Context.layout.depths[$index] -eq 0) { $Context.provenStatements[$index] = $assignment.tableEnd }
                    else { $Context.provenStatements[$index - 7] = $assignment.tableEnd + 1 }
                    foreach ($item in $outputs) { Add-LuaGeneratedTable $Context $assignment.valueIndex $item.key $item.binding }
                }
                else {
                    $key = Get-LuaLiteralAccumulatorKey $tokens $index $assignment
                    if ($key) {
                        if ($index -gt $initialClose) { Set-LuaOverwrittenDescendants $Context $key }
                        Add-LuaGeneratedBlock $Context $key 'unsupported_generated_localization_assignment' '$'
                    }
                    else {
                        $shape = Get-CanonicalTokenText $tokens $assignment.keyStart $assignment.keyEnd
                        Add-LuaGeneratedBlock $Context $shape 'unsupported_generated_localization_key'
                    }
                }
            }
            'reference' {
                if ($index -gt ($initialClose + 1) -and $index -lt ($last - 3) -and
                    [string]::Equals($tokens[$index - 1].text, '(') -and $tokens[$index - 2].type -ceq 'identifier' -and
                    $Context.layout.depths[$index - 2] -eq 0 -and -not @('.', ':', '=', 'return', ',').Contains($tokens[$index - 3].text) -and
                    [string]::Equals($tokens[$index + 1].text, ',') -and $tokens[$index + 2].type -ceq 'string' -and
                    [string]::Equals($tokens[$index + 3].text, ')') -and (Test-LuaTableStatementBoundary $tokens ($index + 3))) {
                    $helperName = $tokens[$index - 2].text
                    if (-not $templateGenerators.ContainsKey($helperName)) {
                        $templateGenerators[$helperName] = Get-LuaTemplateGenerator $Context $helperName ($index - 2)
                    }
                    $helper = $templateGenerators[$helperName]
                    if ($null -ne $helper) {
                        $Context.provenStatements[$helper.start] = $helper.end
                        $Context.provenStatements[$index - 2] = $index + 3
                        $value = ConvertFrom-LuaKeyString -Literal $tokens[$index + 2].text
                        foreach ($template in $helper.templates) {
                            $binding = [ordered]@{
                                kind = 'literal-helper'; parameter = $helper.parameter; targetParameter = $helper.targetParameter
                                value = $value; prefix = $template.prefix; suffix = $template.suffix
                            }
                            Add-LuaGeneratedTable $Context $template.tableIndex ($template.prefix + $value + $template.suffix) $binding
                        }
                        $hasWritten = $true
                        continue
                    }
                }
                $shape = Get-CanonicalTokenText $tokens ([Math]::Max(0, $index - 2)) ([Math]::Min($last, $index + 3))
                Add-LuaGeneratedBlock $Context $shape 'localization_accumulator_reference_unproven'
            }
        }
        $hasWritten = $true
    }

    foreach ($loop in $gameLocalized) {
        $collides = $false
        foreach ($unit in $Context.units) {
            Invoke-LuaScannerProgressHeartbeat
            if (Test-LuaLocalizationUnitInRootNamespace $unit $loop.prefix) {
                $collides = $true
                break
            }
        }
        if ($collides) { Add-LuaGeneratedBlock $Context $loop.prefix 'game_localize_passthrough_prefix_collision' }
        else { $Context.gameLocalizedPassthroughPrefixes.Add($loop.prefix) }
    }
    $literalPaths = [Collections.Generic.HashSet[string]]::new([string[]]$Context.keyPaths, [StringComparer]::Ordinal)
    foreach ($key in $Context.inlinePositionalKeys) {
        if ($literalPaths.Contains((Join-LuaContainerPath '$' $key))) {
            Add-LuaGeneratedBlock $Context $key 'inline_positional_key_collision'
        }
    }
    if ($Context.moodExpanded) {
        foreach ($name in $Context.moodNames) {
            $key = $mood.prefix + $name
            if ($literalPaths.Contains((Join-LuaContainerPath '$' $key))) {
                Add-LuaGeneratedBlock $Context $key 'dynamic_mood_key_collision'
            }
        }
    }
    if ($null -ne $Context.enemyRegistryLoop) {
        Add-LuaEnemyRegistryUnits $Context $Context.enemyRegistryBytes $Context.syntaxCompilerForTest $Context.luaJitPath $Context.luaJitReceiptPath
    }
}

function Test-LuaActiveLocaleBinding {
    param($Context, [int] $LoaderStart)
    $tokens = $Context.tokens
    $declarations = [Collections.Generic.List[int]]::new()
    $memberWrites = [Collections.Generic.List[int]]::new()
    foreach ($index in $Context.references['lid']) {
        if (($index + 1) -ge $tokens.Count) { return $false }
        if ($index -ge 2 -and [string]::Equals($tokens[$index - 1].text, '.') -and [string]::Equals($tokens[$index - 2].text, 'mod')) {
            if ([string]::Equals($tokens[$index + 1].text, '=')) { $memberWrites.Add($index) }
            elseif ([string]::Equals($tokens[$index + 1].text, ',')) { return $false }
            continue
        }
        if (Test-LuaReferenceIsField $Context $index) { continue }
        if ($index -gt 0 -and [string]::Equals($tokens[$index - 1].text, 'local')) { $declarations.Add($index); continue }
        if (@('=', ',').Contains($tokens[$index + 1].text)) { return $false }
    }
    if ($declarations.Count -ne 1) { return $false }
    $declaration = $declarations[0]
    if ($declaration -ge $LoaderStart -or $Context.layout.depths[$declaration] -ne 0) { return $false }

    $oldBinding = 'local lid = Managers and Managers.localization and Managers.localization:language() or mod:get("user_lid") or "en"'
    $oldEnd = $declaration + @(Get-LuaTokens -Text $oldBinding).Count - 2
    if ($oldEnd -lt $tokens.Count -and $memberWrites.Count -eq 0 -and
        (Test-LuaExactTokens $tokens ($declaration - 1) $oldEnd $oldBinding) -and
        (Test-LuaTableStatementBoundary $tokens $oldEnd)) { return $true }

    if ($memberWrites.Count -ne 1 -or $memberWrites[0] -ge $declaration -or
        $Context.layout.depths[$memberWrites[0]] -ne 0 -or
        -not (Test-LuaExactTokens $tokens ($declaration - 1) ($declaration + 4) 'local lid = mod.lid') -or
        -not (Test-LuaTableStatementBoundary $tokens ($declaration + 4))) { return $false }
    $start = $memberWrites[0] - 2
    $newBinding = 'mod.lid = Managers and Managers.localization and Managers.localization:language() or Application.user_setting("language_id") or "en"'
    $newEnd = $start + @(Get-LuaTokens -Text $newBinding).Count - 1
    $newEnd -lt $declaration -and (Test-LuaExactTokens $tokens $start $newEnd $newBinding) -and
        (Test-LuaTableStatementBoundary $tokens $newEnd)
}

function Test-LuaNativeSidecarLoaderBinding {
    param($Context, [string] $LoaderPath, [int] $Start, [int] $End)
    $tokens = $Context.tokens
    $getModReferences = @($Context.references['get_mod'] | Where-Object { $null -ne $_ -and -not (Test-LuaReferenceIsField $Context $_) })
    if ($getModReferences.Count -ne 1 -or -not (Test-LuaUnshadowedPrimitive $Context 'get_mod')) { return $false }
    $getModIndex = $getModReferences[0]
    $modDeclaration = $getModIndex - 2
    if ($getModIndex -lt 3 -or ($getModIndex + 3) -ge $Start -or $Context.layout.depths[$modDeclaration] -ne 0) { return $false }
    $nameToken = $tokens[$getModIndex + 2]
    if ($nameToken.type -cne 'string' -or
        -not (Test-LuaExactTokens $tokens ($getModIndex - 3) ($getModIndex + 3) ('local mod = get_mod(' + $nameToken.text + ')')) -or
        -not (Test-LuaTableStatementBoundary $tokens ($getModIndex + 3))) { return $false }
    try { $modName = ConvertFrom-LuaKeyString -Literal $nameToken.text -RequireUtf8 }
    catch { return $false }
    $pathParts = $LoaderPath.Split('/')
    if (-not [string]::Equals($modName, $pathParts[0]) -or -not [string]::Equals($modName, $pathParts[3])) { return $false }

    # The receiver may use unrelated named members. Reject replacement or escape of
    # the receiver itself and allow references to io_dofile only as direct calls.
    $loaderCallFound = $false
    foreach ($index in $Context.references['mod']) {
        if ($index -eq $modDeclaration -or (Test-LuaReferenceIsField $Context $index)) { continue }
        if ($index -lt $modDeclaration -or ($index + 2) -ge $tokens.Count -or
            -not @('.', ':').Contains($tokens[$index + 1].text) -or $tokens[$index + 2].type -cne 'identifier') { return $false }
        if ([string]::Equals($tokens[$index + 2].text, 'io_dofile')) {
            if ([string]::Equals($tokens[$index - 1].text, 'function') -or
                ($index + 3) -ge $tokens.Count -or -not [string]::Equals($tokens[$index + 3].text, '(')) { return $false }
            if ($index -gt $Start -and $index -lt $End) { $loaderCallFound = $true }
        }
    }
    if (-not $loaderCallFound) { return $false }

    # Both the native I/O chain and its local alias must be confined to the exact
    # initializer and the loader's single open call.
    $ioReferences = @($Context.references['_io'] | Where-Object { $null -ne $_ -and -not (Test-LuaReferenceIsField $Context $_) })
    $modsReferences = @($Context.references['Mods'] | Where-Object { $null -ne $_ -and -not (Test-LuaReferenceIsField $Context $_) })
    if ($ioReferences.Count -ne 2 -or $modsReferences.Count -ne 1) { return $false }
    $ioDeclaration = $ioReferences[0]
    $ioCall = $ioReferences[1]
    $ioDeclaration -gt 0 -and ($ioDeclaration + 6) -lt $Start -and
        $Context.layout.depths[$ioDeclaration] -eq 0 -and $modsReferences[0] -eq ($ioDeclaration + 2) -and
        $ioCall -gt $Start -and ($ioCall + 3) -lt $End -and
        (Test-LuaExactTokens $tokens ($ioDeclaration - 1) ($ioDeclaration + 6) 'local _io = Mods.lua.io') -and
        (Test-LuaTableStatementBoundary $tokens ($ioDeclaration + 6)) -and
        [string]::Equals($tokens[$ioCall + 1].text, '.') -and [string]::Equals($tokens[$ioCall + 2].text, 'open') -and [string]::Equals($tokens[$ioCall + 3].text, '(')
}

function Get-LuaGeneratedSidecarPath {
    param($Context, $Generator)
    $tokens = $Context.tokens
    if ($null -eq $Generator -or $Generator.reason -or $Generator.unresolved.Count -ne 3) { return }
    $beforeOpen = @'
if lid and type(lid) == "string" then
    local _mod_directory = "./../mods/"
    local my_lid = SIDECAR_PATH .. lid
'@
    # Verify the path operand and literal read-only mode directly in the Lua tokens.
    $readOnlyOpen = @(
        'local', 'file', '=', '_io', '.', 'open', '('
        '_mod_directory', '..', 'my_lid', '..', '".lua"'
        ',', '"r"', ')'
    )
    $afterOpen = @'
    if file ~= nil then
        file:close()
        my_lid = mod:io_dofile(my_lid)
        if my_lid.common then
            local myl_nt = my_lid.common.player_notable_talents or my_lid.common.setting_player_notable_talents
            if my_nt then
                my_lid.common.mod_description = generate_notable_talents_description(myl_nt)
            end
            generate_translation(my_lid.common,nil,nil,lid)
        end
        if my_lid.talents then generate_translation(my_lid.talents,"def_",nil,lid) end
        if my_lid.notable then generate_translation(my_lid.notable,"highlight_",nil,lid) end
    end
end
'@
    foreach ($index in $Context.references['my_lid']) {
        if ($index -lt 2 -or -not [string]::Equals($tokens[$index - 1].text, 'local') -or
            -not [string]::Equals($tokens[$index + 1].text, '=') -or $tokens[$index + 2].type -cne 'string') { continue }
        $pathToken = $tokens[$index + 2].text
        $path = ConvertFrom-LuaKeyString -Literal $pathToken
        if ($path -cnotmatch '\A[A-Za-z0-9_-]+/scripts/mods/[A-Za-z0-9_-]+/(?<stem>[A-Za-z0-9_-]+)_localization_\z') { continue }
        $start = $index - 15
        if ($start -lt 0 -or -not [string]::Equals($tokens[$start].text, 'if') -or $Context.layout.depths[$start] -ne 0) { continue }
        $end = $Context.layout.closes[$start]
        $openStart = $index + 5
        $afterOpenStart = $openStart + $readOnlyOpen.Count
        if (-not $end -or $afterOpenStart -gt $end -or
            -not (Test-LuaExactTokens $tokens $start ($openStart - 1) ($beforeOpen.Replace('SIDECAR_PATH', $pathToken))) -or
            -not (Test-LuaExactTokens $tokens $afterOpenStart $end $afterOpen)) { continue }

        $matchesReadOnlyOpen = $true
        for ($offset = 0; $offset -lt $readOnlyOpen.Count; $offset++) {
            if (-not [string]::Equals($tokens[$openStart + $offset].text, $readOnlyOpen[$offset])) {
                $matchesReadOnlyOpen = $false
                break
            }
        }
        if ($matchesReadOnlyOpen) {
            $localeBindingProven = Test-LuaActiveLocaleBinding $Context $start
            $outsideCalls = @($Generator.unresolved | Where-Object { $_ -le $start -or $_ -ge $end })
            return [pscustomobject]@{
                path = $path + 'zh-tw.lua'
                localeBindingProven = $localeBindingProven
                conditionalCallIndices = if ($localeBindingProven -and $outsideCalls.Count -eq 0 -and
                    (Test-LuaNativeSidecarLoaderBinding $Context $path $start $end)) {
                    @($Generator.unresolved)
                } else { @() }
            }
        }
    }
}

function Read-LuaGeneratedSidecarValues {
    param([object[]] $Tokens)
    $values = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
    $groups = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $prefixes = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
    $prefixes.Add('common', '')
    $prefixes.Add('talents', 'def_')
    $prefixes.Add('notable', 'highlight_')
    if ($Tokens.Count -lt 3 -or -not [string]::Equals($Tokens[0].text, 'return') -or -not [string]::Equals($Tokens[1].text, '{')) { return }
    $last = Get-MatchingTokenIndex $Tokens 1 '{' '}'
    if ($last -ne ($Tokens.Count - 1)) { return }
    $groupStart = 2
    while ($groupStart -lt $last) {
        Invoke-LuaScannerProgressHeartbeat
        $group = $Tokens[$groupStart].text
        if (-not $prefixes.ContainsKey($group) -or -not $groups.Add($group) -or
            -not [string]::Equals($Tokens[$groupStart + 1].text, '=') -or -not [string]::Equals($Tokens[$groupStart + 2].text, '{')) { return }
        $groupEnd = Get-MatchingTokenIndex $Tokens ($groupStart + 2) '{' '}'
        $position = $groupStart + 3
        while ($position -lt $groupEnd) {
            Invoke-LuaScannerProgressHeartbeat
            $keyEnd = if ([string]::Equals($Tokens[$position].text, '[')) { Get-MatchingTokenIndex $Tokens $position '[' ']' } else { $position }
            $key = if ($keyEnd -eq $position -or ($keyEnd -eq ($position + 2) -and $Tokens[$position + 1].type -ceq 'string')) {
                Get-LuaKey $Tokens $position $keyEnd
            }
            if (-not $key -or -not [string]::Equals($Tokens[$keyEnd + 1].text, '=') -or $Tokens[$keyEnd + 2].type -cne 'string') { return }
            try { $value = ConvertFrom-LuaKeyString -Literal $Tokens[$keyEnd + 2].text -RequireUtf8 }
            catch {
                return [pscustomobject]@{ values = $null; blockedReason = 'generated_sidecar_literal_value_unproven' }
            }
            if (-not $values.TryAdd($prefixes[$group] + $key, $value)) { return }
            $position = $keyEnd + 3
            if ($position -lt $groupEnd) {
                if (-not @(',', ';').Contains($Tokens[$position].text)) { return }
                $position++
            }
        }
        $groupStart = $groupEnd + 1
        if ($groupStart -lt $last) {
            if (-not @(',', ';').Contains($Tokens[$groupStart].text)) { return }
            $groupStart++
        }
    }
    [pscustomobject]@{ values = $values; blockedReason = $null }
}

function Set-LuaGeneratedDuplicateReasons {
    param([Collections.Generic.List[object]] $Units)
    $identities = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    foreach ($unit in $Units) {
        Invoke-LuaScannerProgressHeartbeat
        if (-not [string]::Equals($unit.containerPath, '$')) { continue }
        if (-not $identities.ContainsKey($unit.key)) { $identities[$unit.key] = [Collections.Generic.List[object]]::new() }
        $identities[$unit.key].Add($unit)
    }
    foreach ($group in $identities.Values) {
        if ($group.Count -le 1 -or @($group | Where-Object { $_.PSObject.Properties['generated'] }).Count -eq 0) { continue }
        foreach ($unit in $group) {
            if (-not $unit.blockedReason) { $unit.blockedReason = 'duplicate_generated_localization_key' }
        }
    }
}

# This is a document whitelist, not Lua control/data-flow analysis. Even when a
# prefix fails, inspect the terminal return constructor for diagnostic units.
# A rejected global unit is inspected only for duplicate-key diagnostics.
# Coverage must reject the document independently of those diagnostics.
function Get-LuaReturnTableShape {
    param([object[]] $Tokens, [switch] $FindSelfGuard)
    $layout = if (-not $FindSelfGuard) { Get-LuaStatementLayout $Tokens }
    $result = [ordered]@{ open = -1; close = -1; preludeEnd = -1; layout = $layout; globalTables = [Collections.Generic.List[int]]::new(); diagnosticGlobalUnit = $null; needsRequireProof = $false; getModTarget = $null; getModPreludeEnd = -1; selfGuardTarget = $null; reason = 'document_return_shape_unproven' }
    $return = $Tokens.Count
    if (-not $FindSelfGuard) {
        $returns = @($layout.outerReturns | Where-Object { $layout.depths[$_] -eq 0 })
        if ($returns.Count -ne 1) { return $result }
        $return = $returns[0]
        if (($return + 1) -ge $Tokens.Count -or -not [string]::Equals($Tokens[$return + 1].text, '{')) { return $result }
        $close = Get-MatchingTokenIndex $Tokens ($return + 1) '{' '}'
        for ($i = $close + 1; $i -lt $Tokens.Count; $i++) {
            if (-not [string]::Equals($Tokens[$i].text, ';')) { return $result }
        }
        $result.open = $return + 1
        $result.close = $close
        $result.preludeEnd = $return - 1
    }
    $result.reason = 'document_prelude_unproven'
    $position = 0
    $hasMod = $false
    $hasModGuard = $false
    $locals = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    while ($position -lt $return) {
        if ([string]::Equals($Tokens[$position].text, ';')) { $position++; continue }
        # InterT44's legacy language-named scalar is not a localization table.
        # Keep this narrow exception; global table assembly/writes remain blocked.
        if (($position + 2) -lt $return -and [string]::Equals($Tokens[$position].text, 'en') -and
            [string]::Equals($Tokens[$position + 1].text, '=') -and $Tokens[$position + 2].type -ceq 'string') {
            $position += 3; continue
        }
        if ($hasMod -and ($position + 5) -lt $return -and
            (Test-LuaExactTokens $Tokens $position ($position + 5) 'if not mod then return end')) {
            if ($FindSelfGuard) {
                if (-not $locals.Contains('get_mod')) { $result.selfGuardTarget = $result.getModTarget }
                return $result
            }
            $hasModGuard = $true
            $result.getModPreludeEnd = $position + 5
            $position += 6; continue
        }
        if ($hasModGuard -and ($position + 4) -lt $return -and
            (Test-LuaExactTokens $Tokens $position ($position + 4) 'mod : add_global_localize_strings ( {')) {
            $open = $position + 4
            $close = Get-MatchingTokenIndex $Tokens $open '{' '}'
            if ($close + 1 -ge $return -or $Tokens[$close + 1].text -cne ')') { return $result }
            $field = $open + 1
            while ($field -lt $close) {
                $endKey = if ($Tokens[$field].text -ceq '[') { $field + 2 } else { $field }
                $value = $endKey + 2
                if ($value -ge $close -or -not (Get-LuaKey $Tokens $field $endKey) -or
                    $Tokens[$endKey + 1].text -cne '=' -or $Tokens[$value].text -cne '{') { return $result }
                $endValue = Get-MatchingTokenIndex $Tokens $value '{' '}'
                if (-not (Test-LuaLiteralLanguageTable $Tokens $value $endValue -AllLocales)) {
                    $result.diagnosticGlobalUnit = [pscustomobject]@{ open = $value; key = (Get-LuaKey $Tokens $field $endKey) }
                    return $result
                }
                $field = $endValue + 1
                if ($field -lt $close -and $Tokens[$field].text -cnotin @(',', ';')) { return $result }
                $field++
            }
            $result.globalTables.Add($open)
            $position = $close + 2
            continue
        }
        if (($position + 3) -ge $return -or -not [string]::Equals($Tokens[$position].text, 'local') -or
            $Tokens[$position + 1].type -cne 'identifier') { return $result }
        $name = $Tokens[$position + 1].text
        $equals = $position + 2
        $nameCount = 1
        if (-not $locals.Add($name)) { return $result }
        while ($equals -lt $return -and [string]::Equals($Tokens[$equals].text, ',')) {
            if (($equals + 1) -ge $return -or $Tokens[$equals + 1].type -cne 'identifier' -or
                -not $locals.Add($Tokens[$equals + 1].text)) { return $result }
            $nameCount++; $equals += 2
        }
        if ($equals -ge $return -or -not [string]::Equals($Tokens[$equals].text, '=')) { return $result }
        $value = $equals + 1
        $end = $value
        # A declaration ends only at a statement keyword or semicolon outside
        # delimiters. Arbitrary calls/writes cannot disappear between declarations.
        while (($end + 1) -lt $return) {
            if (@('(', '[', '{').Contains($Tokens[$end].text)) {
                $closing = switch -CaseSensitive -Regex ($Tokens[$end].text) { '\A\(\z' { ')' } '\A\[\z' { ']' } '\A\{\z' { '}' } }
                $end = Get-MatchingTokenIndex $Tokens $end $Tokens[$end].text $closing
            }
            if (($end + 1) -ge $return -or @(';', 'local', 'if').Contains($Tokens[$end + 1].text)) { break }
            if (($end + 3) -lt $return -and (Test-LuaExactTokens $Tokens ($end + 1) ($end + 3) 'mod : add_global_localize_strings')) { break }
            $end++
        }
        $safe = $false
        if ($nameCount -gt 1) {
            $valueCount = 0; $part = $value; $safe = $true
            while ($part -le $end) {
                $partEnd = Get-LuaTableElementEnd $Tokens $part ($end + 1)
                if (-not (Test-ProvenLuaSourceFieldValue $Tokens $part $partEnd $null)) { $safe = $false; break }
                $valueCount++; $part = $partEnd + 2
            }
            $safe = $safe -and $valueCount -eq $nameCount
        }
        elseif ([string]::Equals($name, 'mod') -and ($end - $value) -eq 3 -and
            [string]::Equals($Tokens[$value].text, 'get_mod') -and [string]::Equals($Tokens[$value + 1].text, '(') -and
            $Tokens[$value + 2].type -ceq 'string' -and [string]::Equals($Tokens[$end].text, ')')) {
            $safe = $true; $hasMod = $true
            $result.getModTarget = ConvertFrom-LuaKeyString $Tokens[$value + 2].text -AsByteIdentity
            $result.getModPreludeEnd = $end
        }
        elseif ($end -eq $value + 3 -and $Tokens[$value].text -ceq 'require' -and
            $Tokens[$value + 1].text -ceq '(' -and $Tokens[$end].text -ceq ')' -and
            $Tokens[$value + 2].type -ceq 'string' -and
            (ConvertFrom-LuaKeyString $Tokens[$value + 2].text) -ceq 'scripts/utilities/ui/text') {
            $safe = $true
            $result.needsRequireProof = $true
        }
        elseif ([string]::Equals($name, 'Localize') -and $end -eq $value -and [string]::Equals($Tokens[$value].text, 'Localize')) { $safe = $true }
        else { $safe = Test-ProvenLuaSourceFieldValue $Tokens $value $end $null }
        if (-not $safe) { return $result }
        $position = $end + 1
    }
    if (-not $result.needsRequireProof) { $result.reason = $null }
    $result
}

function Get-LuaDocumentEscapeReasons {
    param([object[]] $Tokens)
    foreach ($token in $Tokens) {
        if ($token.type -ceq 'identifier' -and @('_G', '_ENV', 'setfenv', 'getfenv', 'debug').Contains($token.text)) {
            'document_environment_escape: ' + $token.text
        }
        if ($token.type -cne 'string' -and @('goto', '::').Contains($token.text)) { 'document_control_flow_unproven' }
    }
}

function Get-LuaPrerequisiteBindingReasons {
    param([object[]] $Tokens)
    # Fail closed across scopes: these names are dependencies of the whitelist,
    # not arbitrary helper names. Parameters and loop variables are bindings too.
    $dependencies = @('get_mod', 'Localize', 'require', 'pairs', 'ipairs', 'tostring', 'string')
    for ($i = 0; $i -lt $Tokens.Count; $i++) {
        if ($Tokens[$i].type -cne 'identifier') { continue }
        $keyword = $Tokens[$i].text
        $names = [Collections.Generic.List[int]]::new()
        if (@('local', 'for').Contains($keyword)) {
            $j = $i + 1
            if ($j -lt $Tokens.Count -and [string]::Equals($Tokens[$j].text, 'function')) { $j++ }
            while ($j -lt $Tokens.Count -and $Tokens[$j].type -ceq 'identifier') {
                $names.Add($j)
                if (($j + 1) -ge $Tokens.Count -or -not [string]::Equals($Tokens[$j + 1].text, ',')) { break }
                $j += 2
            }
        }
        elseif ([string]::Equals($keyword, 'function')) {
            $j = $i + 1
            while ($j -lt $Tokens.Count -and -not [string]::Equals($Tokens[$j].text, '(')) { $j++ }
            $j++
            while ($j -lt $Tokens.Count -and -not [string]::Equals($Tokens[$j].text, ')')) {
                if ($Tokens[$j].type -ceq 'identifier') { $names.Add($j) }
                $j++
            }
        }
        foreach ($index in $names) {
            $name = $Tokens[$index].text
            if (-not @($dependencies).Contains($name)) { continue }
            if ([string]::Equals($keyword, 'local') -and $names.Count -eq 1 -and [string]::Equals($name, 'Localize') -and
                ($index + 2) -lt $Tokens.Count -and [string]::Equals($Tokens[$index + 1].text, '=') -and
                [string]::Equals($Tokens[$index + 2].text, 'Localize') -and (Test-LuaIdentifierIsOnlyCalled $Tokens 'Localize')) { continue }
            'document_prerequisite_shadowed: ' + $name
        }
    }
}

function Get-LuaAccumulatorStatementReasons {
    param($Context)
    $tokens = $Context.tokens
    for ($i = 0; $i -lt $tokens.Count; $i++) {
        if ($Context.provenStatements.ContainsKey($i)) { $i = $Context.provenStatements[$i]; continue }
        if ([string]::Equals($tokens[$i].text, ';')) { continue }
        # Only constant local declarations and the exact prerequisite bindings
        # of existing #67 forms are allowed outside their proven statement spans.
        if (($i + 3) -lt $tokens.Count -and [string]::Equals($tokens[$i].text, 'local') -and
            $tokens[$i + 1].type -ceq 'identifier' -and [string]::Equals($tokens[$i + 2].text, '=')) {
            $value = $i + 3
            $end = $value
            if ([string]::Equals($tokens[$value].text, '{')) { $end = Get-MatchingTokenIndex $tokens $value '{' '}' }
            elseif (($value + 1) -lt $tokens.Count -and [string]::Equals($tokens[$value + 1].text, '(')) {
                $end = Get-MatchingTokenIndex $tokens ($value + 1) '(' ')'
            }
            elseif (($value + 2) -lt $tokens.Count -and [string]::Equals($tokens[$value + 1].text, '.')) { $end = $value + 2 }
            $safe = Test-ProvenLuaSourceFieldValue $tokens $value $end $null
            $isGetMod = ($end - $i) -eq 6 -and [string]::Equals($tokens[$i + 1].text, 'mod') -and
                [string]::Equals($tokens[$value].text, 'get_mod') -and $tokens[$value + 2].type -ceq 'string'
            if (-not $safe) {
                $safe = (Test-LuaExactTokens $tokens $i $end 'local Localize = Localize') -or
                    (Test-LuaExactTokens $tokens $i $end 'local datalookup = mod.datalookup') -or
                    (Test-LuaExactTokens $tokens $i $end 'local MoodSettings = require("scripts/settings/camera/mood/mood_settings")') -or
                    $isGetMod
            }
            if ($safe -and (Test-LuaTableStatementBoundary $tokens $end)) {
                if ($isGetMod) {
                    $Context.getModTargets.Add((ConvertFrom-LuaKeyString $tokens[$value + 2].text -AsByteIdentity))
                    $Context.getModPreludes.Add((Get-CanonicalLuaPreludeText $tokens $end $Context.layout))
                }
                $i = $end
                continue
            }
        }
        $endIndex = $tokens.Count - 1
        $matchedRequireEnd = -1
        if (($i + 6) -lt $tokens.Count -and
            [string]::Equals($tokens[$i].text, 'local') -and $tokens[$i + 1].type -ceq 'identifier' -and
            [string]::Equals($tokens[$i + 2].text, '=') -and [string]::Equals($tokens[$i + 3].text, 'require') -and
            [string]::Equals($tokens[$i + 4].text, '(')) {
            try {
                $requireClose = Get-MatchingTokenIndex $tokens ($i + 4) '(' ')'
                if ($requireClose -eq ($i + 6) -and $tokens[$i + 5].type -ceq 'string' -and
                    (Test-LuaTableStatementBoundary $tokens $requireClose)) {
                    $matchedRequireEnd = $requireClose
                }
            }
            catch { $matchedRequireEnd = -1 }
        }
        if ($matchedRequireEnd -ge 0) {
            $endIndex = $matchedRequireEnd
        }
        else {
            for ($candidate = $i + 1; $candidate -lt $tokens.Count; $candidate++) {
                if ([string]::Equals($tokens[$candidate].text, ';') -and
                    $Context.layout.depths.ContainsKey($candidate) -and $Context.layout.depths[$candidate] -eq 0) {
                    $endIndex = $candidate - 1
                    break
                }
                if ($candidate -gt $i) {
                    $previous = $tokens[$candidate - 1]
                    $gapStart = $previous.start + $previous.length
                    $gapLength = $tokens[$candidate].start - $gapStart
                    if ($gapLength -gt 0) {
                        $gap = $Context.text.Substring($gapStart, $gapLength)
                        if ($gap.Contains("`n") -or $gap.Contains("`r")) {
                            $endIndex = $candidate - 1
                            break
                        }
                    }
                }
            }
        }
        $startChar = [int]$tokens[$i].start
        $endChar = [int]($tokens[$endIndex].start + $tokens[$endIndex].length)
        $rangeLength = $endChar - $startChar
        $tokenIndexes = $i..$endIndex
        $Context.firstUnprovenStatement = [ordered]@{
            startByte = ConvertTo-Utf8ByteOffset -Text $Context.text -CharacterIndex $startChar -BomLength $Context.bomLength
            lengthByte = Get-LuaUtf8ByteCount -Text $Context.text -StartIndex $startChar -CharacterCount $rangeLength
            text = $Context.text.Substring($startChar, $rangeLength)
            tokens = @($tokenIndexes | ForEach-Object { [string]$tokens[$_].text })
            tokenTypes = @($tokenIndexes | ForEach-Object { [string]$tokens[$_].type })
            complete = [bool](Test-LuaTableStatementBoundary $tokens $endIndex)
        }
        'accumulator_statement_unproven: ' + $tokens[$i].text
        return
    }
}

function Get-LuaLocalizationDocument {
    [CmdletBinding(DefaultParameterSetName = 'Path')]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Path')][string] $Path,
        [Parameter(Mandatory, ParameterSetName = 'Bytes')][byte[]] $Bytes,
        [Parameter(ParameterSetName = 'Bytes')][string] $DisplayPath = '<memory>',
        [Parameter(Mandatory)][string] $SourceId,
        [switch] $ZhTwSidecar,
        [scriptblock] $HeartbeatAction,
        [scriptblock] $SyntaxCompilerForTest,
        [string] $LuaJitPath,
        [Collections.IDictionary] $ReviewedLocator,
        [string[]] $MoodNames = @(),
        [string] $LuaJitReceiptPath,
        [AllowNull()][byte[]] $EnemyRegistryBytes
    )
    $previousHeartbeatAction = $script:luaScannerHeartbeatAction
    $previousHeartbeatProgress = $script:luaScannerHeartbeatProgress
    $script:luaScannerHeartbeatAction = $HeartbeatAction
    $script:luaScannerHeartbeatProgress = 0
    try {
        Invoke-LuaScannerHeartbeat
        $fullPath = if ($PSCmdlet.ParameterSetName -eq 'Path') { [IO.Path]::GetFullPath($Path) } else { $DisplayPath }
        if ($PSCmdlet.ParameterSetName -eq 'Path') {
            if (Test-PortableReparseItem -Path $fullPath -Label 'Lua localization source') { throw 'Lua localization source path contains a symlink or reparse point.' }
            if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) { throw 'Lua localization source does not exist.' }
            $Bytes = Read-LuaScannerFileBytes -Path $fullPath
        }
        $bytes = $Bytes
        $syntaxStatus = Get-LuaSyntaxStatus $bytes $SyntaxCompilerForTest -LuaJitPath $LuaJitPath -LuaJitReceiptPath $LuaJitReceiptPath
        $bomLength = if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { 3 } else { 0 }
        $encoding = [Text.UTF8Encoding]::new($false, $true)
        try { $text = $encoding.GetString($bytes, $bomLength, $bytes.Length - $bomLength) }
        catch { throw 'Lua localization source must be valid UTF-8.' }
        Invoke-LuaScannerHeartbeat
        $lexicalReason = $null
        try { $tokens = @(Get-LuaTokens -Text $text) }
        catch {
            if ($_.Exception.Message -cnotmatch '^lexical_error_') { throw }
            $lexicalReason = $_.Exception.Message
            # Never parse a successful prefix of a document that failed lexing.
            $tokens = @()
        }
        if ($ZhTwSidecar) {
            $sidecar = if (-not $lexicalReason) { Read-LuaGeneratedSidecarValues $tokens }
            return [ordered]@{
                sourceId = $SourceId; path = $fullPath; size = $bytes.LongLength
                sha256 = Get-LuaScannerSha256 -Bytes $bytes
                values = if ($null -ne $sidecar) { $sidecar.values } else { $null }
                blockedReason = if (-not [string]::Equals($syntaxStatus, 'valid')) { $syntaxStatus } elseif ($lexicalReason) { $lexicalReason } elseif ($null -eq $sidecar) { 'generated_sidecar_structure_unproven' } else { $sidecar.blockedReason }
            }
        }
        $units = [Collections.Generic.List[object]]::new()
        # Invalid Lua can contain unmatched call delimiters. Keep its compiler
        # verdict and the existing diagnostic scan without extracting calls.
        $calls = if ($syntaxStatus -ceq 'valid' -and -not $lexicalReason) {
            ,([Collections.Generic.SortedDictionary[int, object]]::new())
        }
        $reviewedPath = if ($ReviewedLocator) {
            Join-LuaContainerPath -ContainerPath $ReviewedLocator.containerPath -Key $ReviewedLocator.key
        }
        $context = [pscustomobject]@{
            tokens = $tokens; text = $text; units = $units; sourceId = $SourceId; bomLength = $bomLength
            layout = $null; references = $null; sidecarPath = $null; namedAccumulator = $false
            reviewedPath = $reviewedPath
            moodNames = @($MoodNames | Where-Object { $_ }); moodExpanded = $false; moodExtraNames = @()
            provenLanguageFields = [Collections.Generic.HashSet[int]]::new()
            inlinePositionalKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            tableCache = [Collections.Generic.Dictionary[int, object]]::new()
            tableKeyPaths = [Collections.Generic.Dictionary[int, object]]::new()
            tableCalls = [Collections.Generic.Dictionary[int, object]]::new()
            keyPaths = [Collections.Generic.List[string]]::new()
            descendantsByRoot = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
            gameLocalizedPassthroughPrefixes = [Collections.Generic.List[string]]::new()
            sourceGaps = [Collections.Generic.List[object]]::new()
            numericConcatenations = [Collections.Generic.List[object]]::new()
            calls = $calls
            getModTargets = [Collections.Generic.List[string]]::new()
            getModPreludes = [Collections.Generic.List[string]]::new()
            provenStatements = [Collections.Generic.Dictionary[int, int]]::new()
            firstUnprovenStatement = $null
            accumulatorAlias = $null
            enemyRegistryLoop = $null; enemyRegistry = $null; enemyRegistryReason = $null
            enemyRegistryBytes = $EnemyRegistryBytes; syntaxCompilerForTest = $SyntaxCompilerForTest
            luaJitPath = $LuaJitPath; luaJitReceiptPath = $LuaJitReceiptPath
        }
        Add-LuaAccumulatorUnits $context
        $documentReasons = [Collections.Generic.List[string]]::new()
        if (-not [string]::Equals($syntaxStatus, 'valid')) { $documentReasons.Add($syntaxStatus) }
        if ($lexicalReason) { $documentReasons.Add($lexicalReason) }
        if ($context.enemyRegistryReason) { $documentReasons.Add($context.enemyRegistryReason) }
        foreach ($reason in @(Get-LuaPrerequisiteBindingReasons $tokens | Select-Object -Unique)) { $documentReasons.Add($reason) }
        foreach ($reason in @(Get-LuaDocumentEscapeReasons $tokens | Select-Object -Unique)) { $documentReasons.Add($reason) }
        $preludeCanonical = ''
        if ($context.namedAccumulator) {
            foreach ($reason in @(Get-LuaAccumulatorStatementReasons $context)) { $documentReasons.Add($reason) }
            $preludeEnd = $context.layout.outerReturns[-1] - 1
            $preludeCanonical = if ($context.getModTargets.Count) { Get-CanonicalLuaPreludeText $tokens $preludeEnd $context.layout }
                else { Get-CanonicalTokenText $tokens 0 $preludeEnd }
        }
        if (-not $context.namedAccumulator) {
            $shape = Get-LuaReturnTableShape $tokens
            if ($null -ne $shape.getModTarget) {
                $context.getModTargets.Add($shape.getModTarget)
                $context.getModPreludes.Add((Get-CanonicalLuaPreludeText $tokens $shape.getModPreludeEnd $shape.layout))
                $preludeCanonical = Get-CanonicalLuaPreludeText $tokens $shape.preludeEnd $shape.layout
            }
            else { $preludeCanonical = Get-CanonicalTokenText $tokens 0 $shape.preludeEnd }
            if ($shape.reason -and -not (Test-IoDofileOnlyLoaderTokens $tokens)) { $documentReasons.Add($shape.reason) }
            if ($syntaxStatus -ceq 'valid' -and $null -ne $shape.diagnosticGlobalUnit) {
                # Use fresh tokens and discard units so a rejected prelude cannot affect proof state.
                $diagnosticTokens = @(Get-LuaTokens $text)
                $diagnosticGaps = [Collections.Generic.List[object]]::new()
                $diagnosticUnits = [Collections.Generic.List[object]]::new()
                $unit = $shape.diagnosticGlobalUnit
                $null = Read-LuaTable -Text $text -Tokens $diagnosticTokens -OpenIndex $unit.open -ContainerPath 'global' -AssignedKey $unit.key -SourceId $SourceId -Units $diagnosticUnits -BomLength $bomLength -RootKey $unit.key -SourceGaps $diagnosticGaps
                foreach ($gap in $diagnosticGaps) {
                    if ($gap.reason -ceq 'duplicate_static_key') { $context.sourceGaps.Add($gap) }
                }
            }
            foreach ($open in $shape.globalTables) {
                $null = Read-LuaTable -Text $text -Tokens $tokens -OpenIndex $open -ContainerPath 'global' -AssignedKey $null -SourceId $SourceId -Units $units -BomLength $bomLength -SourceGaps $context.sourceGaps -KeyPaths $context.keyPaths -ReviewedPath $reviewedPath -NumericConcatenations $context.numericConcatenations -Calls $context.calls
            }
            if ($shape.open -ge 0) {
                $null = Read-LuaTable -Text $text -Tokens $tokens -OpenIndex $shape.open -ContainerPath '$' -AssignedKey $null -SourceId $SourceId -Units $units -BomLength $bomLength -SourceGaps $context.sourceGaps -KeyPaths $context.keyPaths -ReviewedPath $reviewedPath -NumericConcatenations $context.numericConcatenations -Calls $context.calls
            }
        }
        $globalPaths = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($unit in $units) {
            if ($unit.containerPath -ceq 'global' -and -not $globalPaths.Add($unit.key)) {
                $documentReasons.Add('duplicate_static_key: global.' + $unit.key)
            }
        }
        Set-LuaGeneratedDuplicateReasons $units
        foreach ($unit in $units) {
            if (($context.moodExpanded -or $context.inlinePositionalKeys.Count) -and
                (($unit.sourceExpression -and $unit.sourceExpression['requiresPreludeReview']) -or
                    ($unit.zhTwExpression -and $unit.zhTwExpression['requiresPreludeReview']))) {
                $documentReasons.Add('generated_prerequisite_opaque_expression: ' + $unit.key)
            }
            if ($unit.key -match '[.\[\]:\x00-\x1f]' -or [string]::IsNullOrWhiteSpace($unit.key)) {
                $documentReasons.Add('ambiguous_key_path: ' + $unit.key)
            }
            # Generated positional rows have no literal output constructor.
            $path = Join-LuaContainerPath $unit.containerPath $unit.key
            $context.keyPaths.Add($path)
            if ($null -ne $unit.sourceExpression) { $context.keyPaths.Add($path + '.en') }
            if ($null -ne $unit.zhTwExpression) { $context.keyPaths.Add($path + '.zh-tw') }
        }

        $occurrences = [Collections.Generic.Dictionary[string, int]]::new([StringComparer]::Ordinal)
        $positionalLiteralsById = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
        $unitIndex = 0
        $numbered = foreach ($unit in $units) {
            Invoke-LuaScannerProgressHeartbeat
            $unitIndex++
            $identityBase = ('{0} :: {1} :: {2}' -f $unit.sourceId, $unit.containerPath, $unit.key)
            if (-not $occurrences.ContainsKey($identityBase)) { $occurrences[$identityBase] = 0 }
            $occurrences[$identityBase]++
            $numberedUnit = [ordered]@{
                sourceId = $unit.sourceId
                containerPath = $unit.containerPath
                key = $unit.key
                occurrence = $occurrences[$identityBase]
                unitId = ('{0} :: {1}' -f $identityBase, $occurrences[$identityBase])
                blockedReason = $unit.blockedReason
                sourceExpression = $unit.sourceExpression
                zhTwExpression = $unit.zhTwExpression
                tableOpenByte = $unit.tableOpenByte
                tableCloseByte = $unit.tableCloseByte
            }
            if ($unit.PSObject.Properties['positionalLocale'] -and $unit.positionalLocale) {
                $numberedUnit.positionalLocale = $true
                $positionalLiteralsById.Add($numberedUnit.unitId, $unit.positionalLiterals)
                if ($null -ne $unit.positionalZhCnValue) { $numberedUnit.positionalZhCnValue = $unit.positionalZhCnValue }
                if (-not $unit.blockedReason -and $null -ne $unit.positionalWrite) {
                    $numberedUnit.positionalWrite = $unit.positionalWrite
                }
                if ($null -ne $unit.zhTwExpression) {
                    $numberedUnit.positionalZhTwValue = $unit.positionalZhTwValue
                }
            }
            if ($unit.PSObject.Properties['conditionalZhTwSidecar'] -and $unit.conditionalZhTwSidecar) {
                $numberedUnit.conditionalZhTwSidecar = $true
            }
            if ($unit.PSObject.Properties['generatedBinding'] -and $null -ne $unit.generatedBinding) { $numberedUnit.generatedBinding = $unit.generatedBinding }
            if ($unit.PSObject.Properties['sideloadPath']) { $numberedUnit.sideloadPath = $unit.sideloadPath }
            $numberedUnit
        }
        $hasCrlf = $false
        $hasLf = $false
        $hasBareCr = $false
        for ($newlineIndex = 0; $newlineIndex -lt $text.Length; $newlineIndex++) {
            Invoke-LuaScannerProgressHeartbeat
            if ($text[$newlineIndex] -eq [string][char]13) {
                if (($newlineIndex + 1) -lt $text.Length -and $text[$newlineIndex + 1] -eq [string][char]10) {
                    $hasCrlf = $true
                    $newlineIndex++
                }
                else { $hasBareCr = $true }
            }
            elseif ($text[$newlineIndex] -eq [string][char]10) { $hasLf = $true }
        }
        $newline = if ($hasCrlf -and ($hasLf -or $hasBareCr)) { 'mixed' }
            elseif ($hasCrlf) { 'crlf' }
            elseif ($hasBareCr) { 'mixed' }
            else { 'lf' }
        Invoke-LuaScannerHeartbeat
        $callSequence = @(if ($null -ne $context.calls) { $context.calls.Values })
        $document = [ordered]@{
            schemaVersion = 1
            sourceId = $SourceId
            path = $fullPath
            sha256 = Get-LuaScannerSha256 -Bytes $bytes
            size = $bytes.LongLength
            bom = $bomLength -eq 3
            newline = $newline
            # The proven enemy registry sideload is not a loader call.
            ioDofileLoaderCallCount = (Get-IoDofileLoaderCallCount -Tokens $tokens) - [int]($null -ne $context.enemyRegistryLoop)
            isIoDofileOnlyLoader = Test-IoDofileOnlyLoaderTokens -Tokens $tokens
            units = @($numbered)
            preludeCanonical = $preludeCanonical
            callSequence = $callSequence
            hasOpaqueCalls = $callSequence.Where({ $_.isOpaque }, 'First').Count -gt 0
            getModTargetSequence = @($context.getModTargets)
            getModPreludeSequence = @($context.getModPreludes)
            documentBlockedReasons = @($documentReasons)
        }
        if (-not $context.namedAccumulator -and @($tokens | Where-Object text -CEQ 'add_global_localize_strings').Count -gt $shape.globalTables.Count) {
            $document.unlocatedGlobalRegistration = $true
        }
        if ($context.sidecarPath) {
            $document.zhTwSidecarPath = $context.sidecarPath.path
            $document.zhTwSidecarLocaleBindingProven = $context.sidecarPath.localeBindingProven
        }
        if ($null -ne $context.accumulatorAlias) {
            # Execution emits NEW's row from OLD's shared table; coverage maps it to this unit.
            $target = @($document.units | Where-Object {
                [string]::Equals($_.containerPath, '$') -and [string]::Equals($_.key, $context.accumulatorAlias.targetKey, [StringComparison]::Ordinal)
            })
            if ($target.Count -ne 1) { throw 'accumulator alias target is not a single unit' }
            $document.accumulatorAlias = [ordered]@{
                key = $context.accumulatorAlias.key; targetKey = $context.accumulatorAlias.targetKey; targetUnitId = $target[0].unitId
            }
        }
        if ($null -ne $context.enemyRegistry) {
            $document.enemyRegistry = $context.enemyRegistry
            # Kept for controlled execution of the sideload; never part of a workset contract.
            if ($null -ne $EnemyRegistryBytes) { $document.enemyRegistryBytes = $EnemyRegistryBytes }
        }
        if ($context.gameLocalizedPassthroughPrefixes.Count -gt 0) {
            $document.gameLocalizedPassthroughPrefixes = @($context.gameLocalizedPassthroughPrefixes)
        }
        # Inventory language fields independently of emitted units. A partial parse
        # must not conceal an unconsumed language table (including helper inputs).
        $uncovered = [Collections.Generic.List[object]]::new()
        $fieldContexts = [Collections.Generic.Stack[string]]::new()
        $tokenCache = Get-LuaTokenAnalysisCache $tokens
        for ($index = 0; $index -lt ($tokens.Count - 1); $index++) {
            Invoke-LuaScannerProgressHeartbeat
            if ($tokens[$index].type -cne 'string') {
                switch ($tokens[$index].text) {
                    { @('{', '(', '[', 'function', 'if', 'do', 'repeat').Contains($_) } { $fieldContexts.Push($_) }
                    { @('}', ')', ']', 'end', 'until').Contains($_) } { if ($fieldContexts.Count) { $null = $fieldContexts.Pop() } }
                }
            }
            $language = $null
            # A bare identifier assignment is a language field only at the start
            # of a constructor field, not a local or a statement in a function.
            if ($tokens[$index].type -ceq 'identifier' -and [string]::Equals($tokens[$index].text, 'en') -and
                [string]::Equals($tokens[$index + 1].text, '=') -and $index -gt 0 -and
                ([string]::Equals($tokens[$index - 1].text, '.') -or
                    (@('{', ',', ';').Contains($tokens[$index - 1].text) -and
                        $fieldContexts.Count -gt 0 -and [string]::Equals($fieldContexts.Peek(), '{')))) { $language = 'en' }
            elseif ($tokens[$index].type -ceq 'string' -and $index -gt 0 -and ($index + 2) -lt $tokens.Count -and
                [string]::Equals($tokens[$index - 1].text, '[') -and [string]::Equals($tokens[$index + 1].text, ']') -and [string]::Equals($tokens[$index + 2].text, '=')) {
                $name = ConvertFrom-LuaKeyString $tokens[$index].text
                if (@('en', 'zh-tw').Contains($name)) { $language = $name }
            }
            if (-not $language -or $context.provenLanguageFields.Contains($index) -or
                ($tokenCache.ContainsKey('duplicateEnglishFields') -and $tokenCache.duplicateEnglishFields.Contains($index))) { continue }
            $offset = ConvertTo-Utf8ByteOffset $text $tokens[$index].start $bomLength
            $covered = $false
            foreach ($unit in $document.units) {
                # Registry units hold offsets in another file.
                if ($unit.Contains('sideloadPath')) { continue }
                foreach ($expression in @($unit.sourceExpression, $unit.zhTwExpression)) {
                    if ($null -ne $expression -and $offset -ge $expression.fieldStartByte -and
                        $offset -lt $expression.startByte) { $covered = $true; break }
                }
                if ($covered) { break }
            }
            if (-not $covered) {
                $uncovered.Add([ordered]@{ language = $language; startByte = $offset; reason = 'uncovered_language_field' })
            }
        }
        $methods = @(for ($index = 0; $index -lt $units.Count; $index++) {
            $unit = $units[$index]
            $method = if ($unit.PSObject.Properties['positionalLocale'] -and $unit.positionalLocale) { 'positional-array' }
                elseif ($unit.PSObject.Properties['generatedBinding'] -and $null -ne $unit.generatedBinding) { $unit.generatedBinding.kind }
                elseif ($unit.PSObject.Properties['generated'] -and $unit.generated) { 'dynamic-assignment' }
                else { 'named-language-table' }
            [ordered]@{ unitId = $document.units[$index].unitId; method = $method }
        })
        $hasMoodList = $false; $hasMoodPrefix = $false
        for ($index = 0; $index -lt $tokens.Count; $index++) {
            if (($index + 2) -lt $tokens.Count -and [string]::Equals($tokens[$index].text, 'MoodSettings') -and
                [string]::Equals($tokens[$index + 1].text, '.') -and [string]::Equals($tokens[$index + 2].text, 'mood_types')) { $hasMoodList = $true }
            if ($tokens[$index].type -ceq 'string' -and [string]::Equals((ConvertFrom-LuaKeyString $tokens[$index].text), 'hide_mood_vfx_')) { $hasMoodPrefix = $true }
        }
        [string[]]$keyPaths = @([Collections.Generic.HashSet[string]]::new([string[]]$context.keyPaths, [StringComparer]::Ordinal))
        [Array]::Sort($keyPaths, [StringComparer]::Ordinal)
        $document.sourceInventory = [ordered]@{
            keyPaths = @($keyPaths)
            languageFieldsOutsideUnits = @($uncovered); methods = $methods; unprovenFields = @($context.sourceGaps)
            dynamicSources = @(if ($hasMoodList -and ($hasMoodPrefix -or
                    ($null -ne $context.references -and $context.references.ContainsKey('mood_names_zh_tw')))) { 'MoodSettings.mood_types' })
        }
        if ($null -ne $context.firstUnprovenStatement) {
            $document.sourceInventory.firstUnprovenStatement = $context.firstUnprovenStatement
        }
        if ($context.moodExpanded) { $document.sourceInventory.moodExtraNames = $context.moodExtraNames }
        if ($positionalLiteralsById.Count) { $document.sourceInventory.positionalLiteralsById = $positionalLiteralsById }
        if ($context.numericConcatenations.Count) { $document.sourceInventory.numericConcatenations = @($context.numericConcatenations) }
        $document
    }
    finally {
        $script:luaScannerHeartbeatAction = $previousHeartbeatAction
        $script:luaScannerHeartbeatProgress = $previousHeartbeatProgress
    }
}

$script:luaFormatSpecifier = '%(?:%|[-+ #0]*[0-9]*(?:\.[0-9]+)?[cdiouxXeEfgGqs])'

function Test-LuaFormatFunctionToken {
    param([object[]] $Tokens, [int] $Index)
    if ($Index -lt 0 -or $Tokens[$Index].type -cne 'identifier' -or -not [string]::Equals($Tokens[$Index].text, 'format')) {
        return $false
    }
    if ($Index -gt 0 -and [string]::Equals($Tokens[$Index - 1].text, '.')) {
        if ($Index -lt 2 -or -not [string]::Equals($Tokens[$Index - 2].text, 'string')) { return $false }
        $Index -= 2
    }
    $Index -eq 0 -or -not @('.', ':', 'function').Contains($Tokens[$Index - 1].text)
}

function Get-LuaFormatSpans {
    param([object[]] $Tokens)
    $delimiters = [Collections.Generic.Stack[object]]::new()
    $openingByClosing = @{ ')' = '('; ']' = '['; '}' = '{' }
    for ($index = 0; $index -lt $Tokens.Count; $index++) {
        Invoke-LuaScannerProgressHeartbeat
        $token = $Tokens[$index]
        if ($token.type -ceq 'string') {
            if (Test-LuaFormatFunctionToken -Tokens $Tokens -Index ($index - 1)) {
                @{ start = $index; end = $index }
            }
        }
        elseif (@('(', '[', '{').Contains($token.text)) {
            $delimiters.Push(@{ start = $index; firstComma = -1 })
        }
        elseif ([string]::Equals($token.text, ',') -and $delimiters.Count -gt 0) {
            $frame = $delimiters.Peek()
            if ($frame.firstComma -lt 0) { $frame.firstComma = $index }
        }
        elseif ($openingByClosing.ContainsKey($token.text) -and $delimiters.Count -gt 0) {
            $frame = $delimiters.Pop()
            $open = $frame.start
            if (-not [string]::Equals($Tokens[$open].text, $openingByClosing[$token.text]) -or [string]::Equals($token.text, ']')) { continue }

            if (Test-LuaFormatFunctionToken -Tokens $Tokens -Index ($open - 1)) {
                if ([string]::Equals($token.text, '}')) {
                    @{ start = $open; end = $index }
                }
                else {
                    # Only a comma at this call's nesting level ends the first argument.
                    $end = if ($frame.firstComma -ge 0) { $frame.firstComma - 1 } else { $index - 1 }
                    @{ start = $open + 1; end = $end }
                }
            }
            if (-not [string]::Equals($token.text, ')') -or ($index + 3) -ge $Tokens.Count -or
                -not [string]::Equals($Tokens[$index + 1].text, ':') -or -not [string]::Equals($Tokens[$index + 2].text, 'format') -or
                ($Tokens[$index + 3].type -cne 'string' -and -not @('(', '{').Contains($Tokens[$index + 3].text))) { continue }

            # Match a parenthesized receiver, excluding the argument list of a preceding call.
            if ($open -gt 0) {
                $previous = $Tokens[$open - 1]
                if ($previous.type -ceq 'string' -or @(')', ']', '}').Contains($previous.text) -or
                    ($previous.type -ceq 'identifier' -and -not @('and', 'or', 'not').Contains($previous.text))) { continue }
            }
            @{ start = $open + 1; end = $index - 1 }
        }
    }
}

function Get-LuaFormatSignature {
    param([object[]] $Tokens, [object[]] $FormatSpans)
    $literals = [Collections.Generic.SortedDictionary[int,string]]::new()
    for ($index = 0; $index -lt $Tokens.Count; $index++) {
        Invoke-LuaScannerProgressHeartbeat
        if ($Tokens[$index].type -ceq 'string') {
            $literals.Add($index, (ConvertFrom-LuaKeyString -Literal ([string]$Tokens[$index].text)))
        }
    }

    $grouped = [Collections.Generic.HashSet[int]]::new()
    $values = [Collections.Generic.List[string]]::new()
    foreach ($span in $FormatSpans) {
        $text = [Text.StringBuilder]::new()
        for ($index = $span.start; $index -le $span.end; $index++) {
            Invoke-LuaScannerProgressHeartbeat
            if ($literals.ContainsKey($index)) {
                $null = $text.Append($literals[$index])
                $null = $grouped.Add($index)
            }
        }
        $values.Add($text.ToString())
    }
    foreach ($literal in $literals.GetEnumerator()) {
        if (-not $grouped.Contains($literal.Key)) { $values.Add($literal.Value) }
    }

    $signature = [Text.StringBuilder]::new()
    foreach ($text in $values) {
        Invoke-LuaScannerProgressHeartbeat
        $formats = @([regex]::Matches($text, $script:luaFormatSpecifier) | ForEach-Object Value)
        $null = $signature.Append('|').Append(($formats -join ','))
    }
    $signature.ToString()
}

function Test-LuaNonStringTokenSequence {
    param([string] $Source, [string] $Translation)

    # Compare the full structure while allowing ordinary string literal text to change.
    $sourceTokens = @(Get-LuaTokens -Text $Source)
    $translationTokens = @(Get-LuaTokens -Text $Translation)
    if ($sourceTokens.Count -ne $translationTokens.Count) { return $false }
    $localizeEnd = -1
    $changedLiteral = $false
    for ($index = 0; $index -lt $sourceTokens.Count; $index++) {
        $sourceToken = $sourceTokens[$index]
        $translationToken = $translationTokens[$index]
        if ($sourceToken.type -cne $translationToken.type) { return $false }
        if ($sourceToken.type -cne 'string') {
            if (-not [string]::Equals($sourceToken.text, $translationToken.text)) { return $false }
            $argumentStart = -1
            if ($index -gt $localizeEnd -and $sourceToken.type -ceq 'identifier') {
                if ($sourceToken.text -ceq 'Localize') { $argumentStart = $index + 1 }
                elseif (($index + 3) -lt $sourceTokens.Count -and
                    (($sourceToken.text -ceq 'mod' -and $sourceTokens[$index + 1].text -ceq ':' -and
                        $sourceTokens[$index + 2].text -ceq 'localize') -or
                     ($sourceTokens[$index + 1].text -ceq '.' -and
                        $sourceTokens[$index + 2].text -ceq 'localize_to_upper'))) {
                    $argumentStart = $index + 3
                }
            }
            if ($argumentStart -ge 0 -and $argumentStart -lt $sourceTokens.Count) {
                $nextToken = $sourceTokens[$argumentStart]
                if ([string]::Equals($nextToken.text, '(')) {
                    $localizeEnd = Get-MatchingTokenIndex -Tokens $sourceTokens -StartIndex $argumentStart -Open '(' -Close ')'
                }
                elseif ($nextToken.type -ceq 'string') { $localizeEnd = $argumentStart }
            }
            continue
        }
        if ([string]::Equals($sourceToken.text, $translationToken.text)) { continue }
        $changedLiteral = $true
        $sourceText = ConvertFrom-LuaKeyString -Literal ([string]$sourceToken.text)
        $translationText = ConvertFrom-LuaKeyString -Literal ([string]$translationToken.text)
        # Keep locale-like literals protected even if the decoded key ends in LF.
        if (($index -le $localizeEnd -or $sourceText -cmatch '\Aloc_[A-Za-z0-9_]+\n?\z') -and
            -not [string]::Equals($sourceText, $translationText)) { return $false }
    }
    if (-not $changedLiteral) { return $true }
    $formatSpans = @(Get-LuaFormatSpans -Tokens $sourceTokens)
    [string]::Equals((Get-LuaFormatSignature -Tokens $sourceTokens -FormatSpans $formatSpans), (Get-LuaFormatSignature -Tokens $translationTokens -FormatSpans $formatSpans))
}

function Get-LuaMoodLiteralFields {
    param([object[]] $Tokens, [int] $Open, [int] $Close, [switch] $Names)
    $reason = if ($Names) { 'dynamic_mood_name_table_unproven' } else { 'dynamic_list_source_unproven' }
    $fields = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    for ($i = $Open + 1; $i -lt $Close;) {
        $first = $i
        $keyEnd = $i
        if ([string]::Equals($Tokens[$i].text, '[')) { $keyEnd += 2 }
        if (($keyEnd + 2) -ge $Close -or -not [string]::Equals($Tokens[$keyEnd + 1].text, '=')) {
            throw "$($reason): expected a literal mood field"
        }
        $key = Get-LuaKey $Tokens $first $keyEnd
        if ($key -cnotmatch '\A[a-z][a-z0-9_]*\z' -or ($keyEnd -eq $first -and
            @('and', 'break', 'do', 'else', 'elseif', 'end', 'false', 'for', 'function', 'goto', 'if', 'in',
                'local', 'nil', 'not', 'or', 'repeat', 'return', 'then', 'true', 'until', 'while').Contains($key))) {
            throw "$($reason): invalid literal mood key"
        }
        $valueIndex = $keyEnd + 2
        $value = $Tokens[$valueIndex]
        if ($Names) {
            $decoded = if ($value.type -ceq 'string') {
                try { ConvertFrom-LuaKeyString $value.text -RequireUtf8 } catch { $null }
            }
            if ([string]::IsNullOrWhiteSpace($decoded)) { throw "dynamic_mood_name_value_unproven: $key" }
        }
        elseif (($value.type -cnotin @('string', 'number') -and -not @('true', 'false').Contains($value.text)) -or
            ($value.type -ceq 'number' -and $value.text.Contains('_'))) {
            throw "$($reason): expected a scalar mood value"
        }
        $i = $valueIndex + 1
        $separator = $null
        if ($i -lt $Close) {
            if (-not @(',', ';').Contains($Tokens[$i].text)) {
                if ($Names) { throw "dynamic_mood_name_value_unproven: $key" }
                throw "$($reason): expected a field separator"
            }
            $separator = $i
            $i++
        }
        $field = [ordered]@{
            fieldStartIndex = $first; valueStartIndex = $valueIndex; valueEndIndex = $valueIndex; separatorIndex = $separator
        }
        if (-not $fields.TryAdd($key, $field)) {
            if ($Names) { throw "dynamic_mood_name_duplicate: $key" }
            throw "$($reason): duplicate mood $key"
        }
    }
    return ,$fields
}

function Get-LuaMoodListKeys {
    param([byte[]] $Bytes)
    try {
        $text = [Text.UTF8Encoding]::new($false, $true).GetString($Bytes)
        if ($text.StartsWith([char]0xfeff)) { $text = $text.Substring(1) }
        $tokens = @(Get-LuaTokens $text)
    }
    catch { throw "dynamic_list_source_unproven: $($_.Exception.Message)" }
    if ($tokens.Count -lt 7 -or -not (Test-LuaExactTokens $tokens 0 3 'return { mood_types =')) {
        throw 'dynamic_list_source_unproven: expected a direct return of mood_types'
    }
    $last = $tokens.Count - 1
    if ([string]::Equals($tokens[$last].text, ';')) { $last-- }
    if (-not [string]::Equals($tokens[$last].text, '}')) { throw 'dynamic_list_source_unproven: expected a direct return of mood_types' }
    $end = $last - 1
    if (@(',', ';').Contains($tokens[$end].text)) { $end-- }
    $start = 4
    $keys = [Collections.Generic.List[string]]::new()
    if ([string]::Equals($tokens[$start].text, '{')) {
        if (-not [string]::Equals($tokens[$end].text, '}')) { throw 'dynamic_list_source_unproven: expected a literal mood_types table' }
        $keys.AddRange([string[]](Get-LuaMoodLiteralFields $tokens $start $end).Keys)
    }
    elseif (($start + 4) -lt $end -and [string]::Equals($tokens[$end].text, ')') -and
        (Test-LuaExactTokens $tokens $start ($start + 3) 'table.enum(')) {
        for ($i = $start + 4; $i -lt $end; $i += 2) {
            if ($tokens[$i].type -cne 'string' -or (($i + 1) -lt $end -and
                (-not [string]::Equals($tokens[$i + 1].text, ',') -or ($i + 2) -eq $end))) {
                throw 'dynamic_list_source_unproven: expected literal enum members'
            }
            $keys.Add((ConvertFrom-LuaKeyString $tokens[$i].text))
        }
    }
    else { throw 'dynamic_list_source_unproven: unsupported mood_types structure' }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($key in $keys) {
        if ($key -cnotmatch '\A[a-z][a-z0-9_]*\z' -or -not $seen.Add($key)) { throw "dynamic_list_source_unproven: invalid or duplicate mood $key" }
    }
    if ($keys.Count -eq 0) { throw 'dynamic_list_source_unproven: empty mood_types' }
    @($keys | Sort-Object -CaseSensitive)
}

function ConvertFrom-LuaQuotedLiteral {
    param([string] $Expression)

    $tokens = @(Get-LuaTokens -Text $Expression)
    if ($tokens.Count -ne 1 -or $tokens[0].type -cne 'string' -or -not [string]::Equals($tokens[0].text, $Expression) -or
        $Expression[0] -cnotin @('"', "'") -or $Expression -cmatch '[\r\n]') {
        throw 'Reviewed terminology requires a single-line quoted Lua literal.'
    }
    ConvertFrom-LuaKeyString -Literal $Expression -RequireUtf8
}

# Emit an independent recording version of the already text-only input. Each
# constructor field becomes a key/value pair so Lua cannot fold duplicate keys
# before the recorder sees them. Keep token boundaries and literal bytes intact.
function ConvertTo-LuaAuditTokenRange {
    param($Tokens, [int] $Start, [int] $End, [int] $Depth)
    if ($Depth -gt 64) { throw 'execution_budget_exceeded' }
    $parts = [Collections.Generic.List[string]]::new()
    for ($i = $Start; $i -le $End; $i++) {
        # Rewrite only the lvalue of a table assignment. Guest code retains
        # ordinary Lua tables (including their length and rawget semantics).
        if ($Tokens[$i].type -ceq 'identifier' -and $i -lt $End -and
            $Tokens[$i + 1].text -cin @('.', '[') -and ($i -eq $Start -or $Tokens[$i - 1].text -cnotin @('.', ':'))) {
            $cursor = $i + 1
            $lastAccess = $cursor
            while ($cursor -le $End -and $Tokens[$cursor].text -cin @('.', '[')) {
                $lastAccess = $cursor
                if ($Tokens[$cursor].text -ceq '.') { $cursor += 2 }
                else { $cursor = 1 + (Get-MatchingTokenIndex $Tokens $cursor '[' ']') }
            }
            if ($cursor -le $End -and $Tokens[$cursor].text -ceq '=') {
                if ($i -gt $Start -and $Tokens[$i - 1].text -ceq ',') { throw 'execution_unsupported_value:multiple_assignment' }
                $parent = ConvertTo-LuaAuditTokenRange $Tokens $i ($lastAccess - 1) ($Depth + 1)
                $access = ConvertTo-LuaAuditTokenRange $Tokens $lastAccess ($cursor - 1) ($Depth + 1)
                $parts.Add('__localization_writer(' + $parent + ')' + $access + ' =')
                $i = $cursor
                continue
            }
        }
        if ($Tokens[$i].text -ceq '=' -and ($i -lt 1 -or $Tokens[$i - 1].type -cne 'identifier' -or
            ($i -ge 2 -and $Tokens[$i - 2].text -cin @('.', ',')))) { throw 'execution_unsupported_value:assignment_target' }
        if ($Tokens[$i].text -ceq 'function' -and $i + 2 -le $End -and $Tokens[$i + 2].text -cin @('.', ':')) {
            throw 'execution_unsupported_value:method_assignment'
        }
        if ($Tokens[$i].text -cne '{') { $parts.Add($Tokens[$i].text); continue }
        $close = Get-MatchingTokenIndex $Tokens $i '{' '}'
        if ($close -gt $End) { throw 'execution_invalid_source' }
        $fields = [Collections.Generic.List[string]]::new()
        $position = $i + 1
        $ordinal = 0
        while ($position -lt $close) {
            $last = Get-LuaTableElementEnd $Tokens $position $close
            if ($last -lt $position -or $last -ge $close) { throw 'execution_invalid_source' }
            $value = $position
            if ($Tokens[$position].type -ceq 'identifier' -and $Tokens[$position + 1].text -ceq '=') {
                $key = '"' + $Tokens[$position].text + '"'
                $value += 2
            }
            elseif ($Tokens[$position].text -ceq '[') {
                $endKey = Get-MatchingTokenIndex $Tokens $position '[' ']'
                if ($endKey + 2 -gt $last -or $Tokens[$endKey + 1].text -cne '=') { throw 'execution_invalid_source' }
                $key = ConvertTo-LuaAuditTokenRange $Tokens ($position + 1) ($endKey - 1) ($Depth + 1)
                $value = $endKey + 2
            }
            else { $ordinal++; $key = [string]$ordinal }
            $expression = ConvertTo-LuaAuditTokenRange $Tokens $value $last ($Depth + 1)
            $fields.Add('{' + $key + ', ' + $expression + '}')
            $position = $last + 2
        }
        $parts.Add('(__localization_constructor{' + ($fields -join ', ') + '})')
        $i = $close
    }
    $parts -join ' '
}

function ConvertTo-LuaExecutionLengthSource {
    param([string] $Text)
    if (-not $Text.Contains('#') -and -not $Text.Contains('__localization_length')) { return $Text }
    $result = [Text.StringBuilder]::new()
    $start = 0
    foreach ($token in (Get-LuaTokens $Text)) {
        if ($token.text -ceq '__localization_length') { throw 'execution_unsupported_value:reserved_identifier' }
        if ($token.text -cne '#') { continue }
        [void]$result.Append($Text, $start, $token.start - $start).Append(' __localization_length ^ ')
        $start = $token.start + 1
    }
    $result.Append($Text, $start, $Text.Length - $start).ToString()
}

function ConvertTo-LuaExecutionAuditSource {
    param([AllowEmptyString()][string] $Text)
    $tokens = @(Get-LuaTokens $Text)
    if (@($tokens | Where-Object { $_.text -cin @('__localization_constructor','__localization_writer') }).Count) {
        throw 'execution_unsupported_value:reserved_identifier'
    }
    ConvertTo-LuaAuditTokenRange $tokens 0 ($tokens.Count - 1) 0
}

function Get-LuaExecutionLiteral {
    param([string] $Expression)
    $tokens = @(Get-LuaTokens $Expression)
    if ($tokens.Count -eq 1 -and $tokens[0].type -ceq 'string') {
        return ConvertFrom-LuaKeyString $tokens[0].text -RequireUtf8
    }
}

# Reconstruct only literal strings and the three driver-provided localization calls.
# Lua concatenation is right associative, and adjacent literal strings are folded.
function ConvertTo-LuaExecutionJsonString([string] $Value) {
    $builder = [Text.StringBuilder]::new()
    $null = $builder.Append('"')
    foreach ($character in $Value.ToCharArray()) {
        $number = [int]$character
        if ($number -lt 32 -or $number -eq 34 -or $number -eq 92) {
            $null = $builder.Append('\u').Append($number.ToString('x4', [Globalization.CultureInfo]::InvariantCulture))
        } else { $null = $builder.Append($character) }
    }
    $null = $builder.Append('"')
    $builder.ToString()
}

function Get-LuaExecutionProvenPart {
    param([object[]] $Tokens, [int] $Start, [int] $End, [int] $Depth)
    if ($Start -gt $End -or $Depth -gt 24) { return $null }
    while ($Start -lt $End -and $Tokens[$Start].text -ceq '(' -and
        (Get-MatchingTokenIndex -Tokens $Tokens -StartIndex $Start -Open '(' -Close ')' -AllowUnmatched) -eq $End) {
        $Start++; $End--
    }
    $nesting = 0
    for ($i = $Start; $i -le $End; $i++) {
        switch -CaseSensitive ($Tokens[$i].text) {
            '(' { $nesting++ }
            ')' { $nesting-- }
            '..' {
                if ($nesting -ne 0) { break }
                $left = Get-LuaExecutionProvenPart $Tokens $Start ($i - 1) ($Depth + 1)
                $right = Get-LuaExecutionProvenPart $Tokens ($i + 1) $End ($Depth + 1)
                if ($null -eq $left -or $null -eq $right) { return $null }
                if (-not $left.symbol -and -not $right.symbol) {
                    $value = $left.value + $right.value
                    return [pscustomobject]@{ symbol=$false; value=$value; json=(ConvertTo-LuaExecutionJsonString $value) }
                }
                return [pscustomobject]@{ symbol=$true; value=$null; json=('{"kind":"concat","parts":[' + $left.json + ',' + $right.json + ']}') }
            }
        }
        if ($nesting -lt 0) { return $null }
    }
    if ($Start -eq $End -and $Tokens[$Start].type -ceq 'string') {
        try { $value = ConvertFrom-LuaKeyString -Literal ([string]$Tokens[$Start].text) -RequireUtf8 }
        catch { return $null }
        return [pscustomobject]@{ symbol=$false; value=$value; json=(ConvertTo-LuaExecutionJsonString $value) }
    }
    $name = $null; $argument = -1
    if (($End - $Start) -eq 3 -and $Tokens[$Start].text -ceq 'Localize' -and
        $Tokens[$Start + 1].text -ceq '(' -and $Tokens[$End].text -ceq ')') {
        $name = 'Localize'; $argument = $Start + 2
    } elseif (($End - $Start) -eq 5 -and $Tokens[$Start].type -ceq 'identifier' -and $Tokens[$Start].text -ceq 'mod' -and
        $Tokens[$Start + 1].text -ceq ':' -and $Tokens[$Start + 2].text -ceq 'localize' -and
        $Tokens[$Start + 3].text -ceq '(' -and $Tokens[$End].text -ceq ')') {
        $name = 'mod:localize'; $argument = $Start + 4
    } elseif (($End - $Start) -eq 5 -and $Tokens[$Start].type -ceq 'identifier' -and
        $Tokens[$Start + 1].text -ceq '.' -and $Tokens[$Start + 2].text -ceq 'localize_to_upper' -and
        $Tokens[$Start + 3].text -ceq '(' -and $Tokens[$End].text -ceq ')') {
        $name = 'TextUtils.localize_to_upper'; $argument = $Start + 4
    }
    if ($null -eq $name -or $Tokens[$argument].type -cne 'string') { return $null }
    try { $key = ConvertFrom-LuaKeyString -Literal ([string]$Tokens[$argument].text) -RequireUtf8 }
    catch { return $null }
    $json = '{"kind":"call","name":' + (ConvertTo-LuaExecutionJsonString $name) + ',"args":[' + (ConvertTo-LuaExecutionJsonString $key) + ']}'
    [pscustomobject]@{ symbol=$true; value=$null; json=$json }
}

function Get-LuaExecutionProvenValue([string] $Expression) {
    try {
        $tokens = @(Get-LuaTokens $Expression)
        $part = Get-LuaExecutionProvenPart $tokens 0 ($tokens.Count - 1) 0
        if ($null -eq $part) { return $null }
        if ($part.symbol) { return [ordered]@{ '$sym' = $part.json } }
        return $part.value
    } catch { return $null }
}

function Get-LuaExecutionSelfModIdentity {
    param([AllowEmptyString()][string] $Text)
    if (-not $Text.Contains('get_mod', [StringComparison]::Ordinal)) { return }
    # Use the scanner's guarded prelude even when execution handles the remaining statements.
    $shape = Get-LuaReturnTableShape -Tokens @(Get-LuaTokens $Text) -FindSelfGuard
    $shape.selfGuardTarget
}

function Find-LuaSymbolObservationToken {
    param([AllowEmptyString()][string] $Text)
    $tokens = @(Get-LuaTokens $Text)
    for ($index = 0; $index -lt $tokens.Count; $index++) {
        $token = $tokens[$index]
        if ($token.type -cne 'symbol') { continue }
        if ($token.text -cin @('==', '~=')) { return $token }
        if ($token.text -ceq '[' -and
            ($index + 2 -ge $tokens.Count -or $tokens[$index + 1].type -cnotin @('string', 'number') -or
                $tokens[$index + 2].text -cne ']')) { return $token }
    }
}

function Test-LuaModLocalizeCall {
    param([Parameter(Mandatory)][AllowEmptyString()][string] $Text)
    $tokens = @(Get-LuaTokens $Text)
    for ($i = 0; $i + 2 -lt $tokens.Count; $i++) {
        if ($tokens[$i].type -ceq 'identifier' -and $tokens[$i].text -ceq 'mod' -and
            $tokens[$i + 1].text -ceq ':' -and $tokens[$i + 2].text -ceq 'localize') { return $true }
    }
    return $false
}

Export-ModuleMember -Function Get-LuaEnemyRegistrySideloads, Get-LuaEnemyRegistrySelfModIdentity, Test-LuaNativeBackendLocalizationSource, ConvertTo-LuaExecutionLengthSource, ConvertTo-LuaExecutionAuditSource, Get-LuaExecutionLiteral, Get-LuaExecutionProvenValue, Get-LuaExecutionSelfModIdentity, Find-LuaSymbolObservationToken, Test-LuaModLocalizeCall, Get-LuaLocalizationDocument, Test-LuaTableFieldAssignment, Test-LuaNonStringTokenSequence, ConvertFrom-LuaQuotedLiteral, Test-LuaLocalizationUnitInRootNamespace, Get-LuaMoodListKeys, Get-LuaJitInstallIntegrity, Assert-LuaJitIntegrity, Get-LuaJitScanIntegrityReason, Assert-LuaJitScanIntegrity
