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

function Test-NonEmptyString {
    param($Value)

    return $Value -is [string] -and -not [string]::IsNullOrWhiteSpace($Value)
}

$repositoryPath = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$skillRoot = Join-Path $repositoryPath 'skills/auto-update-darktide-mod'
if (-not $RegisterPath) {
    $RegisterPath = Join-Path $skillRoot 'references/known-gap-register.json'
}
elseif (-not [IO.Path]::IsPathFullyQualified($RegisterPath)) {
    $RegisterPath = Join-Path $repositoryPath $RegisterPath
}

try {
    $register = ConvertFrom-Json -InputObject (Get-Content -LiteralPath $RegisterPath -Raw) -NoEnumerate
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
$requiredStrings = @(
    'id', 'title', 'origin', 'direction', 'class', 'severity', 'status', 'introducedIn', 'version', 'scope',
    'failClosedBoundary', 'limitDisclosure', 'trackingIssue', 'decisionRef', 'reviewCondition', 'sample', 'expected'
)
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

    $defenses = $entry.PSObject.Properties['independentDefenses']
    if ($null -eq $defenses -or $defenses.Value -isnot [array] -or $defenses.Value.Count -eq 0) {
        $errors.Add("${entryLabel}: independentDefenses must be a non-empty array of non-empty strings.")
    }
    else {
        foreach ($defense in $defenses.Value) {
            if (-not (Test-NonEmptyString $defense)) {
                $errors.Add("${entryLabel}: independentDefenses must be a non-empty array of non-empty strings.")
                break
            }
        }
    }

    if ($values['severity'] -ceq 'P1' -and $values['status'] -ceq 'accepted') {
        $errors.Add("${entryLabel}: P1 cannot have status accepted.")
    }
    if ($values.ContainsKey('trackingIssue') -and $values['trackingIssue'] -cnotmatch '\A[A-Z]+-\d+\z') {
        $errors.Add(('{0}: trackingIssue "{1}" must match ^[A-Z]+-\d+$.' -f $entryLabel, $values['trackingIssue']))
    }
    if (-not $values.ContainsKey('decisionRef')) {
        continue
    }
    $decisionRef = $values['decisionRef']
    if ([IO.Path]::IsPathRooted($decisionRef)) {
        $errors.Add("${entryLabel}: decisionRef '$decisionRef' must be relative to the Skill root.")
        continue
    }
    try {
        $decisionPath = Join-Path $skillRoot $decisionRef
        if (-not (Test-Path -LiteralPath $decisionPath -PathType Leaf)) {
            $errors.Add("${entryLabel}: decisionRef '$decisionRef' does not point to an existing file.")
            continue
        }
        $decisionText = [string](Get-Content -LiteralPath $decisionPath -Raw)
    }
    catch {
        $errors.Add("${entryLabel}: cannot read decisionRef '$decisionRef': $($_.Exception.Message)")
        continue
    }

    $decisions = [regex]::Matches($decisionText, '(?m)^(?i:decision):[ \t]*(?<value>[^\r\n]*?)[ \t]*\r?$')
    if ($decisions.Count -ne 1 -or
        $decisions[0].Groups['value'].Value -cnotin @('ACCEPT', 'ACCEPT_WITH_CONDITIONS', 'REJECT')) {
        $errors.Add("${entryLabel}: decisionRef '$decisionRef' must contain one Decision line with ACCEPT, ACCEPT_WITH_CONDITIONS, or REJECT.")
    }
    if ($decisionText -cnotmatch '(?m)^##[ \t]+NOT VERIFIED[ \t]*\r?$') {
        $errors.Add("${entryLabel}: decisionRef '$decisionRef' must contain a ## NOT VERIFIED heading.")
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
