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

# The pinned game data module scripts/managers/ui/ui_fonts_definitions.lua. Its
# exact shape is checked; it yields the `fonts` member as name/type pairs in file
# order. FONT_TYPES = table.enum("serif", "sans_serif") maps each type name to
# itself, so every value is the literal type name. Any other shape throws.
$script:FontDefinitionsPath = 'scripts/managers/ui/ui_fonts_definitions.lua'
function Get-LuaExecutionFontDefinitions([byte[]] $Bytes) {
    try { $text = [Text.UTF8Encoding]::new($false, $true).GetString($Bytes) } catch { throw 'execution_invalid_binding' }
    if ($text.StartsWith([char]0xfeff)) { $text = $text.Substring(1) }
    $localeLine = '\t\t\t*(?:[a-z_]+ = "[a-z0-9_/]*",|\[FONT_TYPES\.(?:serif|sans_serif)\] = (?:"[a-z0-9_]*",|\{)|(?:\["[a-z]{2}-[a-z]{2}"\]|[a-z]{2}) = \{|"[a-z0-9_]*",|\},)\n'
    $pattern = '\A-- chunkname: @scripts/managers/ui/ui_fonts_definitions\.lua\n\nlocal FONT_TYPES = table\.enum\("serif", "sans_serif"\)\n' +
        'local definitions = \{\n\tbase_path = "[a-z0-9_/]*",\n\tcustom_font = "[a-z0-9_]*",\n\tFontTypes = FONT_TYPES,\n' +
        '\tfonts = \{\n((?:\t\t[a-z][a-z0-9_]* = FONT_TYPES\.(?:serif|sans_serif),\n)+)\t\},\n' +
        '\tlocale_specific_fonts = \{\n(?:' + $localeLine + ')+\t\},\n\}\n\nreturn definitions\n\z'
    $match = [regex]::Match($text, $pattern)
    if (-not $match.Success) { throw 'execution_invalid_binding' }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $pairs = [Collections.Generic.List[string]]::new()
    foreach ($line in [regex]::Matches($match.Groups[1].Value, '\t\t([a-z][a-z0-9_]*) = FONT_TYPES\.(serif|sans_serif),\n')) {
        if (-not $seen.Add($line.Groups[1].Value)) { throw 'execution_invalid_binding' }
        $pairs.Add($line.Groups[1].Value); $pairs.Add($line.Groups[2].Value)
    }
    ,@($pairs)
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
    $fontDefinitions = @()
    foreach ($source in $sources) {
        if ([string]::Equals($source.path, $script:FontDefinitionsPath, [StringComparison]::Ordinal)) {
            $fontDefinitions = Get-LuaExecutionFontDefinitions $source.bytes
        }
    }
    [ordered]@{ enabled=$enabled; pin=$Pin; sources=@($sources); pureFunctions=@($pureFunctions); verifyPureCalls=$false; fontDefinitions=@($fontDefinitions) }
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
    [Collections.IDictionary] $GameSourceBindings, [string] $Locale, [string[]] $AbsentFiles = @(), [string[]] $GameTextIds = @()) {
    $packet = [Text.StringBuilder]::new()
    Add-LuaExecutionPacketLine $packet $Mode
    Add-LuaExecutionPacketLine $packet $SelfMod
    foreach ($key in @('')) {
        $data = $Sources[$key]
        $sourceText = [Text.UTF8Encoding]::new($false, $true).GetString($data)
        if ($sourceText.StartsWith([char]0xfeff)) { $sourceText = $sourceText.Substring(1) }
        if ($Mode -ceq 'audit') { $sourceText = ConvertTo-LuaExecutionObservationSource $sourceText 'main' }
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
    # A side load that the audit rewrite cannot express is left unbound in both
    # modes: binding is optional, and a chunk that loads an unbound path fails
    # with execution_unbound_sideload, so unrelated siblings cannot block a proof.
    $sideTexts = [ordered]@{}
    foreach ($path in @($Sources.Keys | Where-Object { $_ } | Sort-Object -CaseSensitive)) {
        $sourceText = [Text.UTF8Encoding]::new($false, $true).GetString($Sources[$path])
        if ($sourceText.StartsWith([char]0xfeff)) { $sourceText = $sourceText.Substring(1) }
        $rawText = ConvertTo-LuaExecutionLengthSource $sourceText
        try { $auditText = ConvertTo-LuaExecutionAuditSource (ConvertTo-LuaExecutionLengthSource (ConvertTo-LuaExecutionObservationSource $sourceText $path)) }
        catch { if ([string]$_.Exception.Message -clike 'execution_unsupported_value:*') { continue }; throw }
        $sideTexts[$path] = if ($Mode -ceq 'audit') { $auditText } else { $rawText }
    }
    Add-LuaExecutionPacketLine $packet ([string]$sideTexts.Count)
    foreach ($path in $sideTexts.Keys) {
        Add-LuaExecutionPacketHexLine $packet $path
        Add-LuaExecutionPacketHexLine $packet $sideTexts[$path]
    }
    # Host environment: an optional active locale and native sidecar paths verified absent.
    $locales = @(if ($Locale) { $Locale })
    Add-LuaExecutionPacketLine $packet ([string]$locales.Count)
    foreach ($value in $locales) { Add-LuaExecutionPacketHexLine $packet $value }
    Add-LuaExecutionPacketLine $packet ([string]@($AbsentFiles).Count)
    foreach ($value in @($AbsentFiles)) { Add-LuaExecutionPacketHexLine $packet $value }
    # Game localization IDs that Managers.localization:localize may resolve (Markers game-pickup helper).
    Add-LuaExecutionPacketLine $packet ([string]@($GameTextIds).Count)
    foreach ($value in @($GameTextIds)) { Add-LuaExecutionPacketHexLine $packet $value }
    $fontDefinitions = @(if ($null -ne $GameSourceBindings -and $GameSourceBindings.Contains('fontDefinitions')) { $GameSourceBindings.fontDefinitions })
    Add-LuaExecutionPacketLine $packet ([string]$fontDefinitions.Count)
    foreach ($value in $fontDefinitions) { Add-LuaExecutionPacketHexLine $packet $value }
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
            $output.calls = @($document.RootElement.GetProperty('calls').EnumerateArray() | ForEach-Object { $_.GetString() })
            $output.symbolCount = $document.RootElement.GetProperty('symbolCount').GetInt32()
            $output.loadedSideloads = @($document.RootElement.GetProperty('loadedSideloads').EnumerateArray() | ForEach-Object { $_.GetString() })
            # Sorted multiset of Markers setting IDs read (rule 4); the raw runs
            # compare it through the output hash and audit compares it below.
            $settingReadsElement = [Text.Json.JsonElement]::new()
            $output.settingReads = @()
            if ($document.RootElement.TryGetProperty('settingReads', [ref]$settingReadsElement)) {
                $output.settingReads = @($settingReadsElement.EnumerateArray() | ForEach-Object { $_.GetString() })
            }
            # Sorted row paths of constant-key duplicates in one table constructor
            # (audit run only); the coverage host accepts only scanner-proven ones.
            $duplicatesElement = [Text.Json.JsonElement]::new()
            # Assign arrays directly: an if-expression would turn an empty one into $null.
            $output.constructorDuplicates = @()
            if ($document.RootElement.TryGetProperty('constructorDuplicates', [ref]$duplicatesElement)) {
                $output.constructorDuplicates = @($duplicatesElement.EnumerateArray() | ForEach-Object { $_.GetString() })
            }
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

# Names the first differing output field (and row key or list index) for an
# execution_nondeterministic blocker; the comparison itself stays unchanged.
function Get-ExecutionOutputDifference($First, $Second, [string[]] $Fields) {
    foreach ($field in $Fields) {
        $a = $First[$field]; $b = $Second[$field]
        if ((ConvertTo-Json -InputObject $a -Depth 40 -Compress) -ceq (ConvertTo-Json -InputObject $b -Depth 40 -Compress)) { continue }
        if ($a -is [Collections.IDictionary] -and $b -is [Collections.IDictionary]) {
            $keys = [Collections.Generic.SortedSet[string]]::new([StringComparer]::Ordinal)
            foreach ($key in @($a.Keys) + @($b.Keys)) { $null = $keys.Add([string]$key) }
            foreach ($key in $keys) {
                if ((ConvertTo-Json -InputObject $a[$key] -Depth 40 -Compress) -cne (ConvertTo-Json -InputObject $b[$key] -Depth 40 -Compress)) { return "$field.$key" }
            }
        } elseif ($a -is [array] -and $b -is [array]) {
            for ($index = 0; $index -lt [Math]::Max($a.Count, $b.Count); $index++) {
                if ($index -ge $a.Count -or $index -ge $b.Count -or [string]$a[$index] -cne [string]$b[$index]) { return "$field[$index]" }
            }
        }
        return $field
    }
    $null
}

function Invoke-LuaLocalizationExecution {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][byte[]] $Bytes, [object[]] $Sideloads = @(),
        [string] $LuaJitPath, [string] $LuaJitReceiptPath, [string] $GameSourceRoot,
        [string] $Locale, [string[]] $AbsentFiles = @(), [string[]] $GameTextIds = @(), [string[]] $SettingTemplates = @())
    $testBinding = Get-LuaExecutionTestSettings
    $testEngine = $testBinding.engine
    # Test settings live in private module state and never bind workset or entry-script parameters.
    $integrity = if ($null -eq $testEngine) {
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
        if (($Locale -and $Locale -cnotmatch '\A[a-z]{2}(?:-[a-z]{2})?\z') -or @($AbsentFiles).Count -gt 16) { throw 'execution_invalid_binding' }
        $gameTextSeen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        if (@($GameTextIds).Count -gt 256) { throw 'execution_invalid_binding' }
        foreach ($id in @($GameTextIds)) {
            if ($id -cnotmatch '\Aloc_[a-z0-9_]+\z' -or -not $gameTextSeen.Add($id)) { throw 'execution_invalid_binding' }
        }
        $absentSeen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($absent in @($AbsentFiles)) {
            if ($absent -cnotmatch '\A\./\.\./mods(?!.*/\.{1,2}(?:/|$))(?:/[A-Za-z0-9_.-]+)+\.lua\z' -or
                -not $absentSeen.Add($absent)) { throw 'execution_invalid_binding' }
        }
        if ($Bytes.Length -and $Bytes[0] -eq 27) { throw 'execution_bytecode' }
        $main = $utf8.GetString($Bytes)
        if ($main.StartsWith([char]0xfeff)) { $main = $main.Substring(1) }
        # Rule 4: the setting entry points are reserved for the host rewrite of
        # scanner-proven settings templates.
        foreach ($path in @($sources.Keys)) {
            $text = $utf8.GetString($sources[$path])
            if ($text.Contains('__localization_setting', [StringComparison]::Ordinal)) { throw 'execution_unsupported_value:reserved_identifier' }
        }
        if (@($SettingTemplates).Count -gt 0) {
            $sources[''] = $utf8.GetBytes((ConvertTo-LuaExecutionSettingSource $main @($SettingTemplates)))
        }
        $selfMod = Get-LuaExecutionSelfModIdentity $main
        if ($null -eq $selfMod) { $selfMod = '-' }
        # Rule 4: with the apply_colours snapshot, the second raw run iterates
        # it in descending order; the raw comparison then proves the rows do
        # not depend on the traversal order.
        $runModes = if (@($SettingTemplates) -ccontains 'apply_colours') { @('raw','raw-desc','audit') } else { @('raw','raw','audit') }
        $packets = @{}
        foreach ($mode in @($runModes | Select-Object -Unique)) {
            foreach ($path in $sources.Keys) {
                $data = $sources[$path]
                if ($data.Length -and $data[0] -eq 27) { throw 'execution_bytecode' }
            }
            $packets[$mode] = New-LuaExecutionPacket $mode $selfMod $sources $gameSourceBindings $Locale @($AbsentFiles) @($GameTextIds)
        }
        $inputSha = if ($null -ne $testEngine) { Get-ExecutionHash $Bytes }
        $first = $null
        $auditData = $null
        foreach ($mode in $runModes) {
            if ($null -eq $testEngine) {
                $run = Invoke-ExecutionProcess $integrity.executable $driver $packets[$mode]
            } else {
                $callingTestEngine = $true
                $run = & $testEngine $driver $inputSha $packets[$mode] ${function:Invoke-ExecutionProcess}
                $callingTestEngine = $false
                if ($run['failure']) {
                    if ($testBinding.verifyPureCalls -and $run['selfTestEvidence']) { $result.selfTestEvidence = $run.selfTestEvidence }
                    throw $run.failure
                }
            }
            # Setting reads are compared as a set of distinct IDs.
            if ($null -ne $run.data -and $run.data.Contains('settingReads')) {
                $run.data.settingReads = @(@($run.data.settingReads) | Where-Object { $null -ne $_ } | Sort-Object -Unique -CaseSensitive)
            }
            if ($null -eq $first) { $first = $run }
            elseif ($mode -cne 'audit' -and $first.sha256 -cne $run.sha256) {
                $fields = @(@($first.data.Keys) + @($run.data.Keys) | ForEach-Object { [string]$_ } | Sort-Object -Unique -CaseSensitive)
                $difference = Get-ExecutionOutputDifference $first.data $run.data $fields
                throw ('execution_nondeterministic:raw' + $(if ($difference) { '.' + $difference }))
            }
            elseif ($mode -ceq 'audit') {
                $difference = Get-ExecutionOutputDifference $first.data $run.data @('units','globalStrings','calls','symbolCount','loadedSideloads','gameSource','settingReads')
                if ($difference) { throw "execution_nondeterministic:audit.$difference" }
                $auditData = $run.data
            }
        }
        if ($null -eq $auditData) { throw 'execution_nondeterministic' }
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
        # The audit run's guards stop at the first symbolic equality or computed key.
        if ($reason.StartsWith('execution_symbol_observation_unsupported:', [StringComparison]::Ordinal)) {
            $result.symbolObservation = $reason.Substring('execution_symbol_observation_unsupported:'.Length)
        }
        $result.blockers = @(ConvertTo-LocalizationBlockers -Scope document -Reason $reason)
    }
    $result
}
Export-ModuleMember -Function Invoke-LuaLocalizationExecution
