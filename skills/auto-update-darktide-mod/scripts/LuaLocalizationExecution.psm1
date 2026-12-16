# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'LuaLocalizationScanner.psm1') -Scope Local
Import-Module (Join-Path $PSScriptRoot 'PathSafety.psm1') -Scope Local -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot 'LocalizationWorksetContract.psm1') -Scope Local

if (-not ('LuaLocalizationExecutionTestSettingsRegistry' -as [type])) {
    Add-Type -TypeDefinition @'
public static class LuaLocalizationExecutionTestSettingsRegistry
{
    private static object settings;
    internal static void Set(object value) { settings = value; }
    internal static object Get() { return settings; }
}
'@ -ErrorAction Stop
}

function Get-ExecutionHash([byte[]] $Bytes) {
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
}

function Get-VerifiedExecutionSourceBuffer([byte[]] $Bytes, [string] $Expected) {
    if ([string]::Equals((Get-ExecutionHash $Bytes), $Expected, [StringComparison]::Ordinal)) { return ,$Bytes }
    # core.autocrlf may materialize a LF Git blob as CRLF in the read-only worktree.
    # Remove only CR bytes that are part of CRLF pairs before comparing with the pin.
    $normalized = [byte[]]::new($Bytes.Length)
    $written = 0
    for ($index = 0; $index -lt $Bytes.Length; ) {
        if ($Bytes[$index] -eq 13 -and $index + 1 -lt $Bytes.Length -and $Bytes[$index + 1] -eq 10) {
            $normalized[$written] = 10
            $written++
            $index += 2
            continue
        }
        $normalized[$written] = $Bytes[$index]
        $written++
        $index++
    }
    if ($written -ne $normalized.Length) { [Array]::Resize([ref]$normalized, $written) }
    if ([string]::Equals((Get-ExecutionHash $normalized), $Expected, [StringComparison]::Ordinal)) { return ,$normalized }
    return $null
}

function Set-LuaExecutionTestSettings {
    param([AllowNull()][scriptblock] $Engine, [AllowNull()][Collections.IDictionary] $Pin, [switch] $VerifyPureCalls)
    $settings = [pscustomobject]@{ engine=$Engine; pin=$Pin; verifyPureCalls=[bool]$VerifyPureCalls }
    $registry = 'LuaLocalizationExecutionTestSettingsRegistry' -as [type]
    $method = $registry.GetMethod('Set', [Reflection.BindingFlags]::Static -bor [Reflection.BindingFlags]::NonPublic)
    $null = $method.Invoke($null, [object[]]@($settings))
}

function Get-LuaExecutionTestSettings {
    $registry = 'LuaLocalizationExecutionTestSettingsRegistry' -as [type]
    $method = $registry.GetMethod('Get', [Reflection.BindingFlags]::Static -bor [Reflection.BindingFlags]::NonPublic)
    $settings = $method.Invoke($null, [object[]]::new(0))
    if ($null -eq $settings) { return [ordered]@{ engine=$null; pin=$null; verifyPureCalls=$false } }
    [ordered]@{ engine=$settings.engine; pin=$settings.pin; verifyPureCalls=$settings.verifyPureCalls }
}

function Get-LuaExecutionGameSourcePin {
    $testSettings = Get-LuaExecutionTestSettings
    if ($null -ne $testSettings.pin) { return $testSettings.pin }
    $path = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../assets/game-source-pin.json'))
    try {
        $bytes = [IO.File]::ReadAllBytes($path)
        $json = [Text.UTF8Encoding]::new($false, $true).GetString($bytes)
        $pin = ConvertFrom-Json -InputObject $json -AsHashtable
    }
    catch { throw 'execution_invalid_binding' }
    $pin
}

function Test-LuaExecutionGameSourcePath([string] $Path) {
    $Path -cmatch '\A(?!/)(?!.*(?:^|/)\.{1,2}(?:/|$))[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*\.lua\z'
}

function Get-LuaExecutionGameSourceBindings([Collections.IDictionary] $Pin, [string] $Root) {
    if ($null -eq $Pin -or $Pin['schemaVersion'] -ne 1 -or
        [string]::IsNullOrWhiteSpace([string]$Pin['repository']) -or
        [string]::IsNullOrWhiteSpace([string]$Pin['commit']) -or
        [string]::IsNullOrWhiteSpace([string]$Pin['gameVersion']) -or
        $Pin['files'] -isnot [Collections.IDictionary] -or
        $Pin['preload'] -isnot [array] -or $Pin['globals'] -isnot [array] -or
        $Pin['exportGlobals'] -isnot [array] -or $Pin['stringExtensions'] -isnot [array] -or
        $Pin['exportStringExtensions'] -isnot [array] -or $Pin['exportSources'] -isnot [Collections.IDictionary] -or
        $Pin['stubGlobals'] -isnot [array] -or $Pin['stubMemberWrites'] -isnot [array] -or
        $Pin['absentEngineGlobals'] -isnot [array] -or $Pin['strictMissingMembers'] -isnot [array] -or
        $Pin['callTimePureFunctions'] -isnot [array] -or
        $Pin.Contains('globalTables') -or $Pin.Contains('dataFunctions')) {
        throw 'execution_invalid_binding'
    }
    $files = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    foreach ($path in $Pin.files.Keys) {
        $name = [string]$path
        $digest = [string]$Pin.files[$path]
        if (-not (Test-LuaExecutionGameSourcePath $name) -or $digest -cnotmatch '\A[0-9a-f]{64}\z' -or
            -not $files.TryAdd($name, $digest)) { throw 'execution_invalid_binding' }
    }
    foreach ($field in @('preload','globals','exportGlobals','stringExtensions','exportStringExtensions','stubGlobals','absentEngineGlobals')) {
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($value in $Pin[$field]) {
            $text = [string]$value
            if ([string]::IsNullOrWhiteSpace($text) -or -not $seen.Add($text)) { throw 'execution_invalid_binding' }
            if ($field -ceq 'preload' -and -not $files.ContainsKey($text)) { throw 'execution_invalid_binding' }
            if ($field -cin @('globals','exportGlobals','stringExtensions','exportStringExtensions','stubGlobals','absentEngineGlobals') -and $text -cnotmatch '\A[A-Za-z_][A-Za-z0-9_]*\z') {
                throw 'execution_invalid_binding'
            }
        }
    }
    foreach ($name in @($Pin.globals)) {
        if (@($Pin.stubGlobals) -ccontains [string]$name) { throw 'execution_invalid_binding' }
    }
    $absentEngineGlobals = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $previousAbsentEngineGlobal = $null
    $reservedGlobalNames = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($field in @('globals','stubGlobals','exportGlobals')) {
        foreach ($name in $Pin[$field]) { $null = $reservedGlobalNames.Add([string]$name) }
    }
    foreach ($value in @($Pin.absentEngineGlobals)) {
        $name = [string]$value
        if (-not $absentEngineGlobals.Add($name) -or $reservedGlobalNames.Contains($name) -or
            ($null -ne $previousAbsentEngineGlobal -and
                [StringComparer]::Ordinal.Compare($previousAbsentEngineGlobal, $name) -ge 0)) {
            throw 'execution_invalid_binding'
        }
        $previousAbsentEngineGlobal = $name
    }
    $stubMemberWrites = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($value in @($Pin.stubMemberWrites)) {
        $name = [string]$value
        if ($name -cnotmatch '\A([A-Za-z_][A-Za-z0-9_]*)\.([A-Za-z_][A-Za-z0-9_]*)\z') {
            throw 'execution_invalid_binding'
        }
        if (@($Pin.stubGlobals) -cnotcontains $Matches[1] -or -not $stubMemberWrites.Add($name)) {
            throw 'execution_invalid_binding'
        }
    }
    foreach ($name in @($Pin.exportGlobals)) {
        if (@($Pin.globals) -cnotcontains [string]$name) { throw 'execution_invalid_binding' }
    }
    $strictMissingMembers = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($name in @($Pin.strictMissingMembers)) {
        if ([string]$name -cnotmatch '\Aglobal\.[A-Za-z_][A-Za-z0-9_]*\z' -or
            -not $strictMissingMembers.Add([string]$name) -or
            @($Pin.exportGlobals) -cnotcontains ([string]$name).Substring(7)) { throw 'execution_invalid_binding' }
    }
    foreach ($name in @($Pin.exportStringExtensions)) {
        if (@($Pin.stringExtensions) -cnotcontains [string]$name) { throw 'execution_invalid_binding' }
    }
    $expectedExports = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($name in @($Pin.exportGlobals)) { $null = $expectedExports.Add('global.' + [string]$name) }
    foreach ($name in @($Pin.exportStringExtensions)) { $null = $expectedExports.Add('string.' + [string]$name) }
    foreach ($key in $Pin.exportSources.Keys) {
        $name = [string]$key
        $path = [string]$Pin.exportSources[$key]
        if (-not $expectedExports.Remove($name) -or -not (Test-LuaExecutionGameSourcePath $path) -or
            -not $files.ContainsKey($path) -or @($Pin.preload) -cnotcontains $path) { throw 'execution_invalid_binding' }
    }
    if ($expectedExports.Count -ne 0) { throw 'execution_invalid_binding' }

    $pureFunctions = [Collections.Generic.List[object]]::new()
    $pureNames = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $pureHashesMatch = $true
    foreach ($entry in $Pin.callTimePureFunctions) {
        if ($entry -isnot [Collections.IDictionary] -or $entry.Count -ne 3 -or
            $entry['function'] -isnot [string] -or $entry['file'] -isnot [string] -or
            $entry['sha256'] -isnot [string]) { throw 'execution_invalid_binding' }
        $name = [string]$entry['function']
        $path = [string]$entry['file']
        $digest = [string]$entry['sha256']
        if (-not $pureNames.Add($name) -or -not (Test-LuaExecutionGameSourcePath $path) -or
            $digest -cnotmatch '\A[0-9a-f]{64}\z' -or -not $files.ContainsKey($path)) {
            throw 'execution_invalid_binding'
        }
        if (($name -ceq 'Color.<list-member>' -and $path -cne [string]$Pin.exportSources['global.Color']) -or
            ($name -ceq 'InputUtils.apply_color_to_input_text' -and $path -cne 'scripts/managers/input/input_utils.lua') -or
            ($name -cin @('string.split','string.trim') -and $path -cne [string]$Pin.exportSources[$name]) -or
            $name -cnotin @('Color.<list-member>', 'InputUtils.apply_color_to_input_text', 'string.split', 'string.trim')) {
            throw 'execution_invalid_binding'
        }
        if ($files[$path] -cne $digest) { $pureHashesMatch = $false }
        $pureFunctions.Add([ordered]@{ name=$name; file=$path; sha256=$digest })
    }
    if (-not $pureHashesMatch) { $pureFunctions.Clear() }

    $sources = [Collections.Generic.List[object]]::new()
    $enabled = -not [string]::IsNullOrWhiteSpace($Root)
    if ($enabled) {
        $rootFull = [IO.Path]::GetFullPath($Root)
        $first = if ($Pin.preload.Count) { [string]$Pin.preload[0] } else { [string]($files.Keys | Sort-Object -CaseSensitive | Select-Object -First 1) }
        if (-not (Test-Path -LiteralPath $rootFull -PathType Container)) {
            throw "execution_game_source_unavailable:$first"
        }
        $rootFull = [IO.Path]::TrimEndingDirectorySeparator($rootFull)
        # Build the case-comparison cache read-only first so PathSafety does not write a probe into this external root.
        try { $null = Get-PortablePathComparison -Paths @($rootFull) }
        catch { throw "execution_game_source_unavailable:$first" }
        foreach ($name in ($files.Keys | Sort-Object -CaseSensitive)) {
            try {
                $candidate = Resolve-PortableContainedPath -Root $rootFull -Path ($name.Replace('/', [IO.Path]::DirectorySeparatorChar))
                if (Test-PortableReparseItem -Path $candidate -TrustedRoot $rootFull -Label 'Game source') {
                    throw "execution_game_source_unavailable:$name"
                }
            }
            catch { throw "execution_game_source_unavailable:$name" }
            if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) { throw "execution_game_source_unavailable:$name" }
            try { $bytes = [IO.File]::ReadAllBytes($candidate) }
            catch { throw "execution_game_source_unavailable:$name" }
            [byte[]]$verifiedBytes = Get-VerifiedExecutionSourceBuffer $bytes $files[$name]
            if ($null -eq $verifiedBytes) {
                throw "execution_game_source_unavailable:$name"
            }
            $sources.Add([ordered]@{ path=$name; sha256=$files[$name]; bytes=$verifiedBytes })
        }
    }
    [ordered]@{ enabled=$enabled; pin=$Pin; sources=@($sources); pureFunctions=@($pureFunctions); verifyPureCalls=$false }
}

function Add-LuaExecutionPacketLine([Text.StringBuilder] $Builder, [string] $Value) {
    [void]$Builder.Append($Value).Append([char]10)
}

function Add-LuaExecutionPacketHexLine([Text.StringBuilder] $Builder, [string] $Value) {
    Add-LuaExecutionPacketLine $Builder ([Convert]::ToHexString([Text.Encoding]::UTF8.GetBytes($Value)))
}

function Add-LuaExecutionPacketHexBytesLine([Text.StringBuilder] $Builder, [byte[]] $Value) {
    Add-LuaExecutionPacketLine $Builder ([Convert]::ToHexString($Value))
}

function New-LuaExecutionPacket([string] $Mode, [string] $SelfMod, [Collections.Generic.Dictionary[string,byte[]]] $Sources,
    [Collections.IDictionary] $GameSourceBindings, [string] $NativeLanguage) {
    $packet = [Text.StringBuilder]::new()
    Add-LuaExecutionPacketLine $packet $Mode
    Add-LuaExecutionPacketLine $packet $SelfMod
    foreach ($key in @('')) {
        $data = $Sources[$key]
        $sourceText = [Text.UTF8Encoding]::new($false, $true).GetString($data)
        if ($sourceText.StartsWith([char]0xfeff)) { $sourceText = $sourceText.Substring(1) }
        $sourceText = ConvertTo-LuaExecutionLengthSource $sourceText
        if ($Mode -ceq 'audit') { $sourceText = ConvertTo-LuaExecutionAuditSource $sourceText }
        Add-LuaExecutionPacketHexLine $packet $sourceText
    }
    $pin = $GameSourceBindings.pin
    Add-LuaExecutionPacketLine $packet ([string][int][bool]$GameSourceBindings.enabled)
    Add-LuaExecutionPacketHexLine $packet ([string]$pin.commit)
    foreach ($field in @('preload','globals','exportGlobals','stringExtensions','exportStringExtensions','stubGlobals','stubMemberWrites','absentEngineGlobals','strictMissingMembers')) {
        $values = @($pin[$field])
        Add-LuaExecutionPacketLine $packet ([string]$values.Count)
        foreach ($value in $values) { Add-LuaExecutionPacketHexLine $packet ([string]$value) }
    }
    Add-LuaExecutionPacketLine $packet ([string][int][bool]$GameSourceBindings.verifyPureCalls)
    Add-LuaExecutionPacketLine $packet ([string]@($GameSourceBindings.pureFunctions).Count)
    foreach ($entry in $GameSourceBindings.pureFunctions) {
        Add-LuaExecutionPacketHexLine $packet ([string]$entry.name)
        Add-LuaExecutionPacketHexLine $packet ([string]$entry.file)
        Add-LuaExecutionPacketLine $packet ([string]$entry.sha256)
    }
    $exportSourceNames = @($pin.exportSources.Keys | Sort-Object -CaseSensitive)
    Add-LuaExecutionPacketLine $packet ([string]$exportSourceNames.Count)
    foreach ($name in $exportSourceNames) {
        Add-LuaExecutionPacketHexLine $packet ([string]$name)
        Add-LuaExecutionPacketHexLine $packet ([string]$pin.exportSources[$name])
    }
    $allowedPaths = @($pin.files.Keys | Sort-Object -CaseSensitive)
    Add-LuaExecutionPacketLine $packet ([string]$allowedPaths.Count)
    foreach ($path in $allowedPaths) { Add-LuaExecutionPacketHexLine $packet ([string]$path) }
    $gameFiles = @($GameSourceBindings.sources)
    Add-LuaExecutionPacketLine $packet ([string]$gameFiles.Count)
    foreach ($file in $gameFiles) {
        Add-LuaExecutionPacketHexLine $packet ([string]$file.path)
        Add-LuaExecutionPacketLine $packet ([string]$file.sha256)
        Add-LuaExecutionPacketHexBytesLine $packet ([byte[]]$file.bytes)
    }
    $sidePaths = @($Sources.Keys | Where-Object { $_ } | Sort-Object -CaseSensitive)
    Add-LuaExecutionPacketLine $packet ([string]$sidePaths.Count)
    foreach ($path in $sidePaths) {
        Add-LuaExecutionPacketHexLine $packet $path
        $sourceText = [Text.UTF8Encoding]::new($false, $true).GetString($Sources[$path])
        if ($sourceText.StartsWith([char]0xfeff)) { $sourceText = $sourceText.Substring(1) }
        $sourceText = ConvertTo-LuaExecutionLengthSource $sourceText
        if ($Mode -ceq 'audit') { $sourceText = ConvertTo-LuaExecutionAuditSource $sourceText }
        Add-LuaExecutionPacketHexLine $packet $sourceText
    }
    # Present only for the scanner-proven native backend shape; other packets are unchanged.
    if ($NativeLanguage) { Add-LuaExecutionPacketLine $packet $NativeLanguage }
    [Text.Encoding]::ASCII.GetBytes($packet.ToString())
}

function Get-LuaExecutionProcessTimeoutMilliseconds {
    # Empirical verification cannot authorize a workset proof. Its additional
    # snapshot checks need a separate host deadline from the production path.
    if ((Get-LuaExecutionTestSettings).verifyPureCalls) { return 120000 }
    return 60000
}

function Invoke-ExecutionProcess($Executable, $Driver, [byte[]] $Packet) {
    $timeoutMilliseconds = Get-LuaExecutionProcessTimeoutMilliseconds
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
        if (-not $write.Wait($timeoutMilliseconds)) { throw 'execution_budget_exceeded' }
        $process.StandardInput.Close()
        $count = 0
        while ($true) {
            if (-not $read.Wait([Math]::Max(1, $timeoutMilliseconds - [int]$clock.ElapsedMilliseconds))) { throw 'execution_budget_exceeded' }
            if ($read.Result -eq 0) { break }
            $count += $read.Result
            if ($count -ge $buffer.Length -or $clock.ElapsedMilliseconds -ge $timeoutMilliseconds) { throw 'execution_budget_exceeded' }
            $read = $stream.ReadAsync($buffer, $count, $buffer.Length - $count)
        }
        if (-not $process.WaitForExit([Math]::Max(1, $timeoutMilliseconds - [int]$clock.ElapsedMilliseconds))) { throw 'execution_budget_exceeded' }
        $json = [Text.UTF8Encoding]::new($false, $true).GetString($buffer, 0, $count)
        if ($process.ExitCode -ne 0) {
            if ($process.ExitCode -eq 2) {
                $failure = ConvertFrom-Json -AsHashtable -InputObject $json
                $exception = [Exception]::new($failure.code + ':' + $failure.key)
                if ($failure.ContainsKey('selfTestEvidence')) { $exception.Data['selfTestEvidence'] = $failure.selfTestEvidence }
                throw $exception
            }
            throw 'execution_unavailable'
        }
        # JsonDocument preserves date-shaped Lua strings and case-distinct keys
        # on every supported PowerShell version.
        $document = [Text.Json.JsonDocument]::Parse($json)
        try {
            $output = [ordered]@{}
        foreach ($section in @('units','globalStrings','constructionUnits','constructionGlobalStrings')) {
                $entries = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
            foreach ($entry in $document.RootElement.GetProperty($section).EnumerateObject()) {
                    $languages = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
                    foreach ($language in $entry.Value.EnumerateObject()) {
                        $value = $language.Value
                        if ($value.ValueKind -eq 'Object') {
                            $typeElement = [System.Text.Json.JsonElement]::new()
                            if ($value.TryGetProperty('type', [ref]$typeElement)) {
                                $kind = $typeElement.GetString()
                                $payload = $value.GetProperty('value')
                                switch -CaseSensitive ($kind) {
                                    'string' { $decoded = $payload.GetString() }
                                    'number' { $decoded = [double]::Parse($payload.GetString(), [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture) }
                                    'boolean' { $decoded = $payload.GetBoolean() }
                                    'symbol' { $decoded = [ordered]@{ '$sym' = $payload.GetRawText() } }
                                    default { throw 'execution_invalid_binding' }
                                }
                                $languages.Add($language.Name, $decoded)
                            } else {
                                # Read older private fixtures until their next explicit regeneration.
                                $languages.Add($language.Name, [ordered]@{ '$sym' = $value.GetProperty('$sym').GetRawText() })
                            }
                        } else {
                            $languages.Add($language.Name, $value.GetString())
                        }
                    }
                    $entries.Add($entry.Name, $languages)
                }
                $output[$section] = $entries
            }
            $backendElement = [System.Text.Json.JsonElement]::new()
            if ($document.RootElement.TryGetProperty('backendStrings', [ref]$backendElement)) {
                $backend = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
                foreach ($entry in $backendElement.EnumerateObject()) {
                    $languages = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
                    foreach ($language in $entry.Value.EnumerateObject()) {
                        $value = $language.Value
                        if ($value.ValueKind -ne 'Object' -or $value.GetProperty('type').GetString() -cne 'string') { throw 'execution_invalid_binding' }
                        $languages.Add($language.Name, $value.GetProperty('value').GetString())
                    }
                    $backend.Add($entry.Name, $languages)
                }
                $output.backendStrings = $backend
            }
            $output.calls = @($document.RootElement.GetProperty('calls').EnumerateArray() | ForEach-Object { $_.GetString() })
            $output.symbolCount = $document.RootElement.GetProperty('symbolCount').GetInt32()
            $output.loadedSideloads = @($document.RootElement.GetProperty('loadedSideloads').EnumerateArray() | ForEach-Object { $_.GetString() })
        $output.generatedKeyWrites = @($document.RootElement.GetProperty('generatedKeyWrites').EnumerateArray() | ForEach-Object { $_.GetString() })
        $gameSourceElement = $document.RootElement.GetProperty('gameSource')
        $output.gameSource = [ordered]@{
            commit = $gameSourceElement.GetProperty('commit').GetString()
            files = @($gameSourceElement.GetProperty('files').EnumerateArray() | ForEach-Object {
                [ordered]@{ path=$_.GetProperty('path').GetString(); sha256=$_.GetProperty('sha256').GetString() }
            })
        }
        $selfTestEvidence = [System.Text.Json.JsonElement]::new()
        if ($document.RootElement.TryGetProperty('selfTestEvidence', [ref]$selfTestEvidence)) {
            $output.selfTestEvidence = [ordered]@{
                pureCalls = $selfTestEvidence.GetProperty('pureCalls').GetInt32()
                pureMutations = $selfTestEvidence.GetProperty('pureMutations').GetInt32()
                pureTaintedTouches = $selfTestEvidence.GetProperty('pureTaintedTouches').GetInt32()
            }
        }
            [ordered]@{ data = $output; sha256 = Get-ExecutionHash ([Text.Encoding]::UTF8.GetBytes($json)) }
        } finally { $document.Dispose() }
    } finally {
        try { if (-not $process.HasExited) { $process.Kill($true) } } finally { $process.Dispose() }
    }
}

function Invoke-LuaLocalizationExecution {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][byte[]] $Bytes, [object[]] $Sideloads = @(),
        [string] $LuaJitPath, [string] $LuaJitReceiptPath, [string] $GameSourceRoot)
    $testBinding = Get-LuaExecutionTestSettings
    $testEngine = $testBinding.engine
    # Test settings live in private module state and never bind workset or entry-script parameters.
    $integrity = if ($null -eq $testEngine) {
        Get-LuaJitInstallIntegrity $LuaJitPath $LuaJitReceiptPath
    } else {
        @{ reason = $null; executable = $null; evidence = [ordered]@{ luajitIntegrity = 'test fixture'; luajitProvenance = 'NOT VERIFIED (no independent build witness)' } }
    }
    $driver = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../assets/localization-exec-driver.lua'))
    $result = [ordered]@{ succeeded = $false; blockers = @(); outputSha256 = $null; output = $null; symbolObservation = $null
        driverSha256 = (Get-FileHash -LiteralPath $driver -Algorithm SHA256).Hash.ToLowerInvariant()
        luajitIntegrity = $integrity.evidence }
    $callingTestEngine = $false
    try {
        # Extra empirical checks are an isolated test facility. They must not
        # authorize a workset proof or be accepted as output revalidation.
        if ($testBinding.verifyPureCalls -and @(
            Get-PSCallStack | Where-Object { $_.Command -cin @('Set-LocalizationExecutionPair','Assert-LocalizationExecutionOutput') }
        ).Count -gt 0) { throw 'execution_invalid_binding' }
        if ($null -eq $testEngine -and ($integrity.reason -or -not $integrity.executable)) { throw 'execution_unavailable' }
        $gameSourcePin = Get-LuaExecutionGameSourcePin
        $gameSourceBindings = Get-LuaExecutionGameSourceBindings $gameSourcePin $GameSourceRoot
        $gameSourceBindings.verifyPureCalls = [bool]$testBinding.verifyPureCalls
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
        if ($null -eq $selfMod) { $selfMod = Get-LuaEnemyRegistrySelfModIdentity -Text $main }
        if ($null -eq $selfMod) { $selfMod = '-' }
        # The localization manager model is bound only for the exact native backend shape.
        # Each modeled language is executed separately; all other output must agree.
        $nativeLanguages = @(if (Test-LuaNativeBackendLocalizationSource -Text $main) { 'en'; 'zh-tw' } else { '' })
        $packets = @{}
        foreach ($language in $nativeLanguages) {
            foreach ($mode in @('raw','audit')) {
                foreach ($path in $sources.Keys) {
                    $data = $sources[$path]
                    if ($data.Length -and $data[0] -eq 27) { throw 'execution_bytecode' }
                }
                $packets["$mode/$language"] = New-LuaExecutionPacket $mode $selfMod $sources $gameSourceBindings $language
            }
        }
        $inputSha = if ($null -ne $testEngine) { Get-ExecutionHash $Bytes }
        $languageRuns = [ordered]@{}
        foreach ($language in $nativeLanguages) {
            $first = $null
            $auditData = $null
            foreach ($mode in @('raw','raw','audit')) {
                $packet = $packets["$mode/$language"]
                if ($null -eq $testEngine) {
                    $run = Invoke-ExecutionProcess $integrity.executable $driver $packet
                } else {
                    $callingTestEngine = $true
                    $run = & $testEngine $driver $inputSha $packet ${function:Invoke-ExecutionProcess}
                    $callingTestEngine = $false
                    if ($run['failure']) {
                        if ($testBinding.verifyPureCalls -and $run['selfTestEvidence']) { $result.selfTestEvidence = $run.selfTestEvidence }
                        throw $run.failure
                    }
                }
                if ($null -eq $first) { $first = $run }
                elseif ($mode -ceq 'raw' -and $first.sha256 -cne $run.sha256) { throw 'execution_nondeterministic' }
                elseif ($mode -ceq 'audit') {
                    foreach ($field in @('units','globalStrings','backendStrings','calls','symbolCount','loadedSideloads','gameSource')) {
                        $rawValue = ConvertTo-Json -InputObject $first.data[$field] -Depth 40 -Compress
                        $auditValue = ConvertTo-Json -InputObject $run.data[$field] -Depth 40 -Compress
                        if (-not [string]::Equals($rawValue, $auditValue, [StringComparison]::Ordinal)) { throw 'execution_nondeterministic' }
                    }
                    $auditData = $run.data
                }
            }
            if ($null -eq $auditData) { throw 'execution_nondeterministic' }
            $hasBackend = ([Collections.IDictionary]$auditData).Contains('backendStrings')
            if ($hasBackend -ne [bool]$language) { throw 'execution_invalid_binding' }
            $languageRuns[$language] = @{ first = $first; data = $auditData; sha256 = $run.sha256 }
        }
        $auditData = $languageRuns[$nativeLanguages[0]].data
        $run = @{ sha256 = $languageRuns[$nativeLanguages[0]].sha256 }
        $first = $languageRuns[$nativeLanguages[0]].first
        if ($nativeLanguages.Count -gt 1) {
            $zhTwData = $languageRuns['zh-tw'].data
            foreach ($field in @('units','globalStrings','constructionUnits','constructionGlobalStrings','generatedKeyWrites','calls','symbolCount','loadedSideloads','gameSource')) {
                $enValue = ConvertTo-Json -InputObject $auditData[$field] -Depth 40 -Compress
                $zhTwValue = ConvertTo-Json -InputObject $zhTwData[$field] -Depth 40 -Compress
                if (-not [string]::Equals($enValue, $zhTwValue, [StringComparison]::Ordinal)) { throw 'execution_nondeterministic' }
            }
            # Merge the two modeled locale results. A key is recorded only when both runs produced it.
            $backend = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
            $enRows = $auditData.backendStrings
            $zhTwRows = $zhTwData.backendStrings
            if ($enRows.Count -ne $zhTwRows.Count) { throw 'execution_nondeterministic' }
            foreach ($path in @($enRows.Keys)) {
                $enRow = $enRows[$path]
                $zhTwRow = if (([Collections.IDictionary]$zhTwRows).Contains([string]$path)) { $zhTwRows[$path] } else { $null }
                if ($null -eq $zhTwRow -or $enRow.Count -ne 1 -or $zhTwRow.Count -ne 1 -or
                    -not ([Collections.IDictionary]$enRow).Contains('en') -or -not ([Collections.IDictionary]$zhTwRow).Contains('zh-tw') -or
                    $enRow['en'] -isnot [string] -or $zhTwRow['zh-tw'] -isnot [string]) { throw 'execution_nondeterministic' }
                $row = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
                $row.Add('en', $enRow['en'])
                $row.Add('zh-tw', $zhTwRow['zh-tw'])
                $backend.Add([string]$path, $row)
            }
            # Build new objects: the per-language run results stay unchanged.
            $merged = [ordered]@{}
            foreach ($field in @($auditData.Keys)) { $merged[$field] = $auditData[$field] }
            $merged.backendStrings = $backend
            $auditData = $merged
            $run.sha256 = Get-ExecutionHash ([Text.Encoding]::UTF8.GetBytes($languageRuns['en'].sha256 + "`n" + $languageRuns['zh-tw'].sha256))
            $first = @{ data = $null; sha256 = $null }
        }
        $expectedGameFiles = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
        foreach ($file in $gameSourceBindings.sources) { $expectedGameFiles.Add([string]$file.path, [string]$file.sha256) }
        $seenGameFiles = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        if (-not [string]::Equals([string]$auditData.gameSource.commit, [string]$gameSourcePin.commit, [StringComparison]::Ordinal)) {
            throw 'execution_invalid_binding'
        }
        foreach ($file in $auditData.gameSource.files) {
            if (-not $expectedGameFiles.ContainsKey([string]$file.path) -or
                -not [string]::Equals([string]$expectedGameFiles[[string]$file.path], [string]$file.sha256, [StringComparison]::Ordinal) -or
                -not $seenGameFiles.Add([string]$file.path)) { throw 'execution_invalid_binding' }
        }
        if (-not $gameSourceBindings.enabled -and $auditData.gameSource.files.Count -gt 0) { throw 'execution_invalid_binding' }
        if ($gameSourceBindings.enabled) {
            foreach ($path in $gameSourcePin.preload) {
                if (-not $seenGameFiles.Contains([string]$path)) { throw 'execution_invalid_binding' }
            }
        }
        $first.data = $auditData
        $first.sha256 = $run.sha256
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
        $result.gameSource = $first.data.gameSource
        $result.succeeded = $true
    } catch {
        if ($callingTestEngine) { throw }
        if ($testBinding.verifyPureCalls -and $_.Exception.Data['selfTestEvidence']) {
            $result.selfTestEvidence = $_.Exception.Data['selfTestEvidence']
        }
        $reason = $_.Exception.Message
        if ($reason -cnotmatch '^execution_[a-z_]+(:|$)') { $reason = 'execution_unsupported_value' }
        $result.blockers = @(ConvertTo-LocalizationBlockers -Scope document -Reason $reason)
    }
    $result
}
Export-ModuleMember -Function Invoke-LuaLocalizationExecution
