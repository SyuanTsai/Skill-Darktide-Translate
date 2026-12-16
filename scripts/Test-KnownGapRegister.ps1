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
    $dispositionLines = [Collections.Generic.List[string]]::new()
    $inDispositions = $false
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
            if ($inDispositions -and $line.StartsWith('  ')) {
                $dispositionLines.Add($line.Trim())
            }
            elseif ($line -cmatch '^(?<Field>[A-Za-z][A-Za-z0-9_-]*):[ \t]*(?<Value>.*?)[ \t]*$') {
                $headerStarted = $true
                $field = $Matches['Field']
                $inDispositions = $field -ceq 'Dispositions'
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
            $visibleText = $line -creplace '<!--.*?-->', ''
            $commentStart = $visibleText.IndexOf('<!--', [StringComparison]::Ordinal)
            if ($commentStart -ge 0) {
                $inComment = $true
                $visibleText = $visibleText.Substring(0, $commentStart)
            }
            $visibleText = $visibleText.Trim()
            if ($visibleText -and
                $visibleText -cnotmatch '^(?:[-+*>]|\d{1,9}[.)]|(?:-[ \t]*){3,}|(?:\*[ \t]*){3,}|(?:_[ \t]*){3,})$') {
                $hasNotVerifiedContent = $true
            }
        }
    }

    [pscustomobject]@{
        Fields = $fields
        DispositionLines = $dispositionLines
        HasTitle = $titleSeen
        HasNotVerifiedContent = $hasNotVerifiedContent
    }
}

function Test-GapDispositions {
    param($Decision, [string] $Id, [string] $Status, [string] $Severity, $OpenVersions)

    $header = $Decision.Fields['Dispositions']
    if ($null -eq $header -or $header.Count -ne 1 -or $header[0] -cne '' -or $Decision.DispositionLines.Count -eq 0) {
        'must contain one Dispositions: block with at least one indented disposition in the first header block.'
        return
    }

    $gapIds = $Decision.Fields['Gap-IDs']
    $appliesTo = $Decision.Fields['Applies-To']
    if ($null -eq $gapIds -or $gapIds.Count -ne 1 -or $null -eq $appliesTo -or $appliesTo.Count -ne 1) {
        return
    }
    $listedIds = $gapIds[0] -split '\s*,\s*'
    $states = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
    foreach ($line in $Decision.DispositionLines) {
        if ($line -cnotmatch '^(?<Id>[^\s:,]+):[ \t]+(?<State>accepted|open|tracked-only)[ \t]+@[ \t]+(?<Version>\S.*)$') {
            "has an invalid Dispositions row '$line'. Expected <id>: accepted|open|tracked-only @ <Applies-To>."
            continue
        }
        $dispositionId = $Matches['Id']
        $state = $Matches['State']
        if (-not $states.TryAdd($dispositionId, $state)) {
            "must contain exactly one disposition for '$dispositionId'."
        }
        if ($listedIds -cnotcontains $dispositionId) {
            "has a disposition for '$dispositionId' outside Gap-IDs."
        }
        if ($Matches['Version'] -cne $appliesTo[0]) {
            "disposition for '$dispositionId' must match Applies-To '$($appliesTo[0])'."
        }
        if ($state -cne 'open' -and $OpenVersions.ContainsKey($dispositionId) -and
            (-not $OpenVersions[$dispositionId] -or $OpenVersions[$dispositionId] -ceq $appliesTo[0])) {
            "disposition for '$dispositionId' must be open when the entry is open."
        }
    }
    foreach ($listedId in $listedIds) {
        if (-not $states.ContainsKey($listedId)) {
            "must contain a disposition for Gap-IDs entry '$listedId'."
        }
    }
    if (-not $states.ContainsKey($Id)) { return }

    $state = $states[$Id]
    if ($Status -cne 'accepted' -or ($state -ceq 'tracked-only' -and $Severity -ceq 'P3')) { return }

    if ($state -cne 'accepted') {
        "disposition for '$Id' must be accepted, or tracked-only for P3, when the entry is accepted."
        return
    }

    $acceptanceRequirements = [ordered]@{
        'Decider-Independence' = @('heterogeneous', 'user')
        'Conditions-Status' = @('completed')
        'Evidence-Verified' = @('yes')
    }
    foreach ($field in $acceptanceRequirements.Keys) {
        $fieldValues = $Decision.Fields[$field]
        if ($null -ne $fieldValues -and $fieldValues.Count -eq 1 -and
            $acceptanceRequirements[$field] -cnotcontains $fieldValues[0]) {
            "$field must be $($acceptanceRequirements[$field] -join ' or ') for an accepted disposition; keep the entry open."
        }
    }
}

function Test-SilentAcceptanceEvidence {
    param([pscustomobject] $Entry)

    $samples = $Entry.PSObject.Properties['failureSamples']
    $sampleIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    if ($null -eq $samples -or $samples.Value -isnot [array] -or $samples.Value.Count -eq 0) {
        'failureSamples must be a non-empty array of unique non-empty strings.'
    }
    else {
        foreach ($sample in $samples.Value) {
            if (-not (Test-NonEmptyString $sample) -or -not $sampleIds.Add($sample)) {
                'failureSamples must be a non-empty array of unique non-empty strings.'
                break
            }
        }
    }

    $evidence = $Entry.PSObject.Properties['defenseEvidence']
    if ($null -eq $evidence -or $evidence.Value -isnot [array] -or $evidence.Value.Count -eq 0) {
        'defenseEvidence must be a non-empty array of sample evidence objects.'
        return
    }

    $coveredSamples = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    for ($index = 0; $index -lt $evidence.Value.Count; $index++) {
        $record = $evidence.Value[$index]
        $label = "defenseEvidence[$index]"
        if ($record -isnot [pscustomobject]) {
            "$label must be a JSON object."
            continue
        }
        $valid = $true
        foreach ($field in @('sample', 'execution', 'result', 'scope')) {
            $property = $record.PSObject.Properties[$field]
            if ($null -eq $property -or -not (Test-NonEmptyString $property.Value)) {
                "$label.$field must be a non-empty string."
                $valid = $false
            }
        }
        if (-not $valid) { continue }
        if ($record.result -cne 'blocked') {
            "$label.result must be 'blocked' for sample '$($record.sample)'."
            continue
        }
        if (-not $sampleIds.Contains($record.sample)) {
            "$label.sample '$($record.sample)' must match a failureSamples value."
            continue
        }
        [void]$coveredSamples.Add($record.sample)
    }
    foreach ($sample in $sampleIds) {
        if (-not $coveredSamples.Contains($sample)) {
            "defenseEvidence must document blocking for failure sample '$sample'."
        }
    }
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
$openVersions = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
foreach ($row in $rows) {
    if ($row -isnot [pscustomobject]) { continue }
    $openId = $row.PSObject.Properties['id']
    $openStatus = $row.PSObject.Properties['status']
    if ($null -ne $openId -and (Test-NonEmptyString $openId.Value) -and
        $null -ne $openStatus -and $openStatus.Value -is [string] -and $openStatus.Value -ceq 'open') {
        $openVersion = $row.PSObject.Properties['version']
        $version = if ($null -ne $openVersion -and (Test-NonEmptyString $openVersion.Value)) { $openVersion.Value }
        $openVersions[$openId.Value] = $version
    }
}
$basicFields = @('id', 'title', 'direction', 'class', 'severity', 'status', 'trackingIssue', 'reviewCondition')
# Every entry field must be known; an unknown field fails instead of being silently ignored.
$knownEntryFields = @(
    'id', 'title', 'family', 'origin', 'direction', 'class', 'continuesAfterWarning', 'trigger', 'defenseStatus',
    'severity', 'status', 'currentState', 'introducedIn', 'version', 'scope', 'withinPromisedScope',
    'defenseEvidenceAppliesTo', 'rationale', 'failClosedBoundary', 'independentDefenses', 'limitDisclosure',
    'trackingIssue', 'reviewCondition', 'sample', 'expected', 'decisionRef', 'fixedIn', 'verification',
    'guardPrecondition', 'prDisclosure', 'receiptDisclosure', 'receiptNotApplicableReason', 'failureSamples',
    'defenseEvidence'
)
$acceptanceFields = @('version', 'introducedIn', 'scope', 'failClosedBoundary', 'limitDisclosure', 'decisionRef', 'sample', 'expected')
$allowedValues = @{
    direction = @('wrong-pass', 'false-block')
    class = @('silent', 'reported', 'false-block', 'unverified-defense')
    severity = @('P1', 'P2', 'P3')
    status = @('accepted', 'open', 'fixed', 'withdrawn')
    trigger = @('ordinary', 'rare-or-adversarial', 'unverified')
    defenseStatus = @('verified-blocking', 'missing-or-unverified')
}
$decisionAllowedValues = @{
    'Decider-Independence' = @('heterogeneous', 'same-source', 'unverified', 'user')
    'Conditions-Status' = @('completed', 'pending')
    'Evidence-Verified' = @('yes', 'no')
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

    foreach ($fieldName in @($entry.PSObject.Properties.Name)) {
        if ($knownEntryFields -cnotcontains $fieldName) {
            $errors.Add("${entryLabel}: unknown field '$fieldName'.")
        }
    }

    $statusProperty = $entry.PSObject.Properties['status']
    # currentState records in-progress work on an open entry only; it must go when the entry leaves open.
    $currentStateProperty = $entry.PSObject.Properties['currentState']
    if ($null -ne $currentStateProperty) {
        if (-not (Test-NonEmptyString $currentStateProperty.Value)) {
            $errors.Add("${entryLabel}: currentState must be a non-empty string.")
        }
        if ($null -eq $statusProperty -or $statusProperty.Value -isnot [string] -or $statusProperty.Value -cne 'open') {
            $errors.Add("${entryLabel}: currentState is allowed only on open entries.")
        }
    }
    $isAccepted = $null -ne $statusProperty -and $statusProperty.Value -is [string] -and
        $statusProperty.Value -ceq 'accepted'
    $isFixed = $null -ne $statusProperty -and $statusProperty.Value -is [string] -and
        $statusProperty.Value -ceq 'fixed'
    $classProperty = $entry.PSObject.Properties['class']
    $isReported = $null -ne $classProperty -and $classProperty.Value -is [string] -and
        $classProperty.Value -ceq 'reported'
    if ($null -ne $classProperty -and $classProperty.Value -is [string] -and $classProperty.Value -ceq 'unverified-defense') {
        $warningProperty = $entry.PSObject.Properties['continuesAfterWarning']
        if ($null -eq $warningProperty -or $warningProperty.Value -isnot [bool]) {
            $errors.Add("${entryLabel}: continuesAfterWarning must be a boolean for unverified-defense.")
        }
        else {
            $isReported = $warningProperty.Value
        }
    }
    $severityProperty = $entry.PSObject.Properties['severity']
    $isAcceptedP2 = $isAccepted -and $null -ne $severityProperty -and $severityProperty.Value -is [string] -and
        $severityProperty.Value -ceq 'P2'
    $isAcceptedSilentP2 = $isAcceptedP2 -and $null -ne $classProperty -and $classProperty.Value -is [string] -and
        $classProperty.Value -ceq 'silent'
    $requiredStrings = $basicFields
    if ($isAccepted) { $requiredStrings += $acceptanceFields }
    if ($isFixed) { $requiredStrings += @('fixedIn', 'verification') }
    if ($isReported -or $isAcceptedSilentP2) { $requiredStrings += 'trigger' }
    if ($isReported -or $isAcceptedP2) { $requiredStrings += 'defenseStatus' }
    if ($isAcceptedP2) { $requiredStrings += 'defenseEvidenceAppliesTo' }
    if ($isAcceptedSilentP2) { $requiredStrings += 'prDisclosure' }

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
    if ($isAcceptedP2) {
        if ($values.ContainsKey('defenseStatus') -and $values['defenseStatus'] -cne 'verified-blocking') {
            $errors.Add("${entryLabel}: an accepted P2 requires defenseStatus 'verified-blocking'; keep the entry open without a verified independent defense.")
        }
        if ($values.ContainsKey('defenseEvidenceAppliesTo') -and
            $values['defenseEvidenceAppliesTo'] -cnotin @($values['version'], $values['sample'])) {
            $errors.Add("${entryLabel}: defenseEvidenceAppliesTo must exactly match the entry's version or sample for an accepted P2.")
        }
    }
    if ($isAcceptedSilentP2) {
        $promisedScope = $entry.PSObject.Properties['withinPromisedScope']
        if ($null -eq $promisedScope -or $promisedScope.Value -isnot [bool]) {
            $errors.Add("${entryLabel}: withinPromisedScope must be a boolean for an accepted silent P2.")
        }
        elseif ($promisedScope.Value) {
            $errors.Add("${entryLabel}: a silent wrong-pass within the promised scope is P1 and cannot be accepted.")
        }
        if ($values['trigger'] -ceq 'ordinary') {
            $errors.Add("${entryLabel}: a silent wrong-pass with an ordinary trigger is P1 and cannot be accepted.")
        }
        $receipt = $entry.PSObject.Properties['receiptDisclosure']
        $receiptReason = $entry.PSObject.Properties['receiptNotApplicableReason']
        if (($null -ne $receipt -and -not (Test-NonEmptyString $receipt.Value)) -or
            ($null -ne $receiptReason -and -not (Test-NonEmptyString $receiptReason.Value)) -or
            (($null -eq $receipt) -eq ($null -eq $receiptReason))) {
            $errors.Add("${entryLabel}: provide exactly one non-empty receiptDisclosure or receiptNotApplicableReason.")
        }
        foreach ($evidenceError in (Test-SilentAcceptanceEvidence $entry)) {
            $errors.Add("${entryLabel}: $evidenceError")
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
        if ($isReported -and $values['trigger'] -ceq 'ordinary' -and
            $values['defenseStatus'] -ceq 'missing-or-unverified' -and $values['severity'] -cne 'P1') {
            $errors.Add("${entryLabel}: a reported wrong-pass with an ordinary trigger and missing or unverified defense must have severity P1.")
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
    foreach ($field in @('Decider', 'Decider-Independence', 'Gap-IDs', 'Applies-To', 'Conditions', 'Conditions-Status',
            'Evidence', 'Evidence-Location', 'Evidence-Verified')) {
        $fieldValues = $decision.Fields[$field]
        if ($null -eq $fieldValues -or $fieldValues.Count -ne 1 -or -not (Test-NonEmptyString $fieldValues[0])) {
            $errors.Add("${entryLabel}: decisionRef '$decisionRef' must contain one non-empty $field line in the first header block.")
            continue
        }
        if ($decisionAllowedValues.ContainsKey($field) -and $decisionAllowedValues[$field] -cnotcontains $fieldValues[0]) {
            $errors.Add("${entryLabel}: decisionRef '$decisionRef' $field must be one of: $($decisionAllowedValues[$field] -join ', ').")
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
    foreach ($dispositionError in (Test-GapDispositions $decision $values['id'] $values['status'] $values['severity'] $openVersions)) {
        $errors.Add("${entryLabel}: decisionRef '$decisionRef' $dispositionError")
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
