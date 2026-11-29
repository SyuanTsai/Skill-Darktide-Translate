# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0

[CmdletBinding()]
param(
    [string] $RepositoryRoot = (Split-Path -Parent $PSScriptRoot),
    [string] $RegisterPath,
    [switch] $PassThru
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '../skills/auto-update-darktide-mod/scripts/PathSafety.psm1') -Scope Local

function Test-NonEmptyString {
    param($Value)

    return $Value -is [string] -and -not [string]::IsNullOrWhiteSpace($Value)
}

function Assert-UniqueJsonProperties {
    param([System.Text.Json.JsonElement] $Element, [string] $Location)

    switch ($Element.ValueKind) {
        Object {
            $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            foreach ($property in $Element.EnumerateObject()) {
                if (-not $names.Add($property.Name)) {
                    throw "JSON object at $Location has duplicate property '$($property.Name)'."
                }
                Assert-UniqueJsonProperties $property.Value "$Location.$($property.Name)"
            }
        }
        Array {
            $index = 0
            foreach ($item in $Element.EnumerateArray()) {
                Assert-UniqueJsonProperties $item "$Location[$index]"
                $index++
            }
        }
    }
}

function Resolve-GapDecisionPath {
    param([string] $SkillRoot, [string] $DecisionRef)

    $relativePath = $DecisionRef.Replace('\', '/')
    if ([IO.Path]::IsPathRooted($relativePath) -or $relativePath.Contains(':')) {
        throw 'The path must be relative to the docs directory.'
    }
    if (($relativePath -split '/') -cmatch '^\.\.[. ]*$') {
        throw 'Parent traversal is not allowed within a decisionRef.'
    }

    $path = [IO.Path]::GetFullPath($relativePath, $SkillRoot)
    if (-not $path.StartsWith($SkillRoot + [IO.Path]::DirectorySeparatorChar, [StringComparison]::Ordinal)) {
        throw 'The normalized path must be inside the docs directory.'
    }
    if (Test-PortableReparseItem -Path $path -Label 'decisionRef') {
        throw 'The path contains a symlink or reparse point.'
    }
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw 'The path does not point to an existing file.'
    }
    $path
}

function Read-GapDecision {
    param([string] $Text)

    $fields = @{}
    $headerStarted = $false
    $headerEnded = $false
    $titleSeen = $false
    $inNotVerified = $false
    $hasNotVerifiedContent = $false
    $inComment = $false
    $fence = ''
    foreach ($line in ($Text -split '\r?\n')) {
        if ($fence) {
            $closingPattern = '^ {0,3}' + [regex]::Escape([string]$fence[0]) + '{' + $fence.Length + ',}[ \t]*$'
            if ($line -cmatch $closingPattern) { $fence = '' }
            continue
        }
        if ($inComment -or $line -cmatch '^ {0,3}<!--') {
            $inComment = -not $line.Contains('-->')
            $headerEnded = $headerEnded -or $headerStarted
            continue
        }
        if ($line -cmatch '^ {0,3}(?<Fence>`{3,})[^`]*$|^ {0,3}(?<Fence>~{3,}).*$') {
            $fence = $Matches['Fence']
            $headerEnded = $true
            continue
        }
        if ($line -cmatch '^ {0,3}(?<Level>#{1,6})(?:[ \t]+(?<Heading>.*)|$)') {
            $level = $Matches['Level'].Length
            $heading = ([string]$Matches['Heading'] -creplace '[ \t]+#+[ \t]*$', '').Trim()
            if (-not $titleSeen -and -not $headerStarted -and -not $headerEnded -and $level -eq 1 -and $heading) {
                $titleSeen = $true
            }
            else {
                $headerEnded = $true
            }
            if ($level -le 2) {
                $inNotVerified = $level -eq 2 -and $heading -ceq 'NOT VERIFIED'
            }
            continue
        }
        if ([string]::IsNullOrWhiteSpace($line)) {
            $headerEnded = $headerEnded -or $headerStarted
            continue
        }
        if (-not $headerEnded) {
            if ($line -cmatch '^(?<Field>[A-Za-z][A-Za-z0-9_-]*):[ \t]*(?<Value>.*?)[ \t]*$') {
                $headerStarted = $true
                $field = $Matches['Field']
                if (-not $fields.ContainsKey($field)) {
                    $fields[$field] = [Collections.Generic.List[string]]::new()
                }
                $fields[$field].Add($Matches['Value'])
            }
            else {
                $headerEnded = $true
            }
        }
        if ($inNotVerified -and $line -cnotmatch '^(?: {4}|\t)') {
            $hasNotVerifiedContent = $true
        }
    }

    [pscustomobject]@{ Fields = $fields; HasTitle = $titleSeen; HasNotVerifiedContent = $hasNotVerifiedContent }
}

$repositoryPath = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$skillRoot = [IO.Path]::GetFullPath((Join-Path $repositoryPath 'docs'))
if (-not $RegisterPath) {
    $RegisterPath = Join-Path $skillRoot 'known-gap-register.json'
}
elseif (-not [IO.Path]::IsPathFullyQualified($RegisterPath)) {
    $RegisterPath = Join-Path $repositoryPath $RegisterPath
}

try {
    $json = Get-Content -LiteralPath $RegisterPath -Raw
    $document = [System.Text.Json.JsonDocument]::Parse($json)
    try {
        Assert-UniqueJsonProperties $document.RootElement '$'
    }
    finally {
        $document.Dispose()
    }
    $register = ConvertFrom-Json -InputObject $json -NoEnumerate
}
catch {
    throw "Cannot read known gap register '$RegisterPath': $($_.Exception.Message)"
}
if ($register -isnot [pscustomobject]) {
    throw "Known gap register '$RegisterPath' must be a JSON object."
}

$errors = [Collections.Generic.List[string]]::new()
$schemaVersion = $register.PSObject.Properties['schemaVersion']
if ($null -eq $schemaVersion -or ($schemaVersion.Value -isnot [int] -and $schemaVersion.Value -isnot [long]) -or
    $schemaVersion.Value -ne 1) {
    $errors.Add('Register schemaVersion must be integer 1.')
}
$entries = $register.PSObject.Properties['entries']
$rows = @()
if ($null -eq $entries -or $entries.Value -isnot [array]) {
    $errors.Add('Register entries must be an array.')
}
else {
    $rows = $entries.Value
}

$ids = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
$basicFields = @('id', 'title', 'direction', 'class', 'severity', 'status', 'trackingIssue', 'reviewCondition')
$acceptanceFields = @('version', 'introducedIn', 'scope', 'failClosedBoundary', 'limitDisclosure', 'decisionRef', 'sample', 'expected')
$allowedValues = @{
    direction = @('wrong-pass', 'false-block')
    class = @('silent', 'reported', 'false-block', 'unverified-defense')
    severity = @('P1', 'P2', 'P3')
    status = @('accepted', 'open', 'fixed', 'withdrawn')
}

for ($index = 0; $index -lt $rows.Count; $index++) {
    $entry = $rows[$index]
    if ($entry -isnot [pscustomobject]) {
        $errors.Add("entries[$index] must be a JSON object.")
        continue
    }

    $entryLabel = "entries[$index]"
    $id = $entry.PSObject.Properties['id']
    if ($null -ne $id -and (Test-NonEmptyString $id.Value)) {
        $entryLabel = "Entry '$($id.Value)' (entries[$index])"
        if (-not $ids.Add($id.Value)) {
            $errors.Add("${entryLabel}: duplicate id.")
        }
    }

    $statusProperty = $entry.PSObject.Properties['status']
    $isAccepted = $null -ne $statusProperty -and $statusProperty.Value -is [string] -and
        $statusProperty.Value -ceq 'accepted'
    $requiredStrings = $basicFields
    if ($isAccepted) { $requiredStrings += $acceptanceFields }

    $values = @{}
    foreach ($field in $requiredStrings) {
        $property = $entry.PSObject.Properties[$field]
        if ($null -eq $property -or -not (Test-NonEmptyString $property.Value)) {
            $errors.Add("${entryLabel}: $field must be a non-empty string.")
            continue
        }
        $values[$field] = $property.Value
        if ($allowedValues.ContainsKey($field) -and $allowedValues[$field] -cnotcontains $property.Value) {
            $errors.Add("${entryLabel}: invalid $field '$($property.Value)'.")
        }
    }

    if ($isAccepted) {
        $defenses = $entry.PSObject.Properties['independentDefenses']
        if ($null -eq $defenses -or $defenses.Value -isnot [array] -or $defenses.Value.Count -eq 0 -or
            @($defenses.Value | Where-Object { -not (Test-NonEmptyString $_) }).Count -gt 0) {
            $errors.Add("${entryLabel}: independentDefenses must be a non-empty array of non-empty strings.")
        }
    }

    if ($values['severity'] -ceq 'P1' -and $values['status'] -ceq 'accepted') {
        $errors.Add("${entryLabel}: P1 cannot have status accepted.")
    }
    if ($values['direction'] -ceq 'wrong-pass') {
        if ($values['class'] -ceq 'false-block') {
            $errors.Add("${entryLabel}: wrong-pass cannot have class false-block.")
        }
        if ($values['severity'] -ceq 'P3') {
            $errors.Add("${entryLabel}: wrong-pass cannot have severity P3.")
        }
    }
    if ($values['direction'] -ceq 'false-block') {
        if ($values.ContainsKey('class') -and $values['class'] -cne 'false-block') {
            $errors.Add("${entryLabel}: false-block must have class false-block.")
        }
        if ($values.ContainsKey('severity') -and $values['severity'] -cne 'P3') {
            $errors.Add("${entryLabel}: false-block must have severity P3.")
        }
    }
    if ($values.ContainsKey('trackingIssue') -and $values['trackingIssue'] -cnotmatch '\A[A-Z]+-\d+\z') {
        $errors.Add(('{0}: trackingIssue "{1}" must match ^[A-Z]+-\d+$.' -f $entryLabel, $values['trackingIssue']))
    }
    $decisionProperty = $entry.PSObject.Properties['decisionRef']
    if ($null -eq $decisionProperty -or -not (Test-NonEmptyString $decisionProperty.Value)) {
        continue
    }
    $decisionRef = $decisionProperty.Value
    try {
        $decisionPath = Resolve-GapDecisionPath $skillRoot $decisionRef
        $decision = Read-GapDecision ([string](Get-Content -LiteralPath $decisionPath -Raw))
    }
    catch {
        $errors.Add("${entryLabel}: cannot read decisionRef '$decisionRef': $($_.Exception.Message)")
        continue
    }

    if (-not $decision.HasTitle) {
        $errors.Add("${entryLabel}: decisionRef '$decisionRef' must start with a level-one Markdown heading.")
    }
    $decisionValues = $decision.Fields['Decision']
    if ($null -eq $decisionValues -or $decisionValues.Count -ne 1 -or
        $decisionValues[0] -cnotin @('ACCEPT', 'ACCEPT_WITH_CONDITIONS', 'REJECT')) {
        $errors.Add("${entryLabel}: decisionRef '$decisionRef' must contain one Decision line in the first header block with ACCEPT, ACCEPT_WITH_CONDITIONS, or REJECT.")
    }
    elseif ($isAccepted -and $decisionValues[0] -ceq 'REJECT') {
        $errors.Add("${entryLabel}: accepted entry cannot reference a REJECT decision.")
    }
    $versionProperty = $entry.PSObject.Properties['version']
    foreach ($field in @('Decider', 'Gap-IDs', 'Applies-To', 'Conditions', 'Evidence')) {
        $fieldValues = $decision.Fields[$field]
        if ($null -eq $fieldValues -or $fieldValues.Count -ne 1 -or -not (Test-NonEmptyString $fieldValues[0])) {
            $errors.Add("${entryLabel}: decisionRef '$decisionRef' must contain one non-empty $field line in the first header block.")
            continue
        }
        if ($field -ceq 'Gap-IDs' -and $values.ContainsKey('id') -and
            ($fieldValues[0] -split '\s*,\s*') -cnotcontains $values['id']) {
            $errors.Add("${entryLabel}: decisionRef '$decisionRef' Gap-IDs must include '$($values['id'])'.")
        }
        if ($field -ceq 'Applies-To') {
            if ($null -eq $versionProperty -or -not (Test-NonEmptyString $versionProperty.Value)) {
                if (-not $isAccepted) {
                    $errors.Add("${entryLabel}: version must be a non-empty string when decisionRef is present.")
                }
            }
            elseif ($fieldValues[0] -cne $versionProperty.Value) {
                $errors.Add("${entryLabel}: decisionRef '$decisionRef' Applies-To must match version '$($versionProperty.Value)'.")
            }
        }
    }
    if (-not $decision.HasNotVerifiedContent) {
        $errors.Add("${entryLabel}: decisionRef '$decisionRef' must contain a ## NOT VERIFIED heading with content in the Markdown body.")
    }
}

if ($errors.Count -gt 0) {
    throw ("Known gap register check failed with $($errors.Count) error(s):`n - " + ($errors -join "`n - "))
}
if ($PassThru) {
    [pscustomobject]@{ result = 'passed'; entriesChecked = $rows.Count; registerPath = $RegisterPath }
}
else {
    "PASS: Known gap register ($($rows.Count) entries)."
}
