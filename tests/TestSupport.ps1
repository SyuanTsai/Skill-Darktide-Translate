# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
function ConvertFrom-TestJsonToken {
    param([AllowNull()][Newtonsoft.Json.Linq.JToken] $Token, [switch] $AsHashtable)
    if ($null -eq $Token -or $Token.Type -in @(
        [Newtonsoft.Json.Linq.JTokenType]::Null,
        [Newtonsoft.Json.Linq.JTokenType]::Undefined
    )) { return $null }
    if ($Token -is [Newtonsoft.Json.Linq.JObject]) {
        $properties = [ordered]@{}
        foreach ($property in $Token.Properties()) {
            $properties[[string]$property.Name] = ConvertFrom-TestJsonToken -Token $property.Value -AsHashtable:$AsHashtable
        }
        if ($AsHashtable) { return $properties }
        return [pscustomobject]$properties
    }
    if ($Token -is [Newtonsoft.Json.Linq.JArray]) {
        $items = [object[]]::new($Token.Count)
        for ($index = 0; $index -lt $Token.Count; $index++) {
            $items[$index] = ConvertFrom-TestJsonToken -Token $Token[$index] -AsHashtable:$AsHashtable
        }
        Write-Output -NoEnumerate $items
        return
    }
    ([Newtonsoft.Json.Linq.JValue]$Token).Value
}

function New-TestReparsePoint {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][string] $Target
    )

    $itemType = if ([OperatingSystem]::IsWindows()) { 'Junction' } else { 'SymbolicLink' }
    New-Item -ItemType $itemType -Path $Path -Target $Target
}

function New-TestHardLink {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][string] $Target
    )

    New-Item -ItemType HardLink -Path $Path -Target $Target
}

function Test-StrictContinuousIntegration {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    # Strict string match only: an unset, empty, or other value (for example '1') is treated as local.
    $env:GITHUB_ACTIONS -ceq 'true' -or $env:CI -ceq 'true'
}

function New-TestRepositoryScratchRoot {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string] $RepositoryRoot)

    # Repo-local scratch space for fixtures that must not live under $env:TEMP (TestDrive is under
    # $env:TEMP on Windows, where some hosts silently drop writes through junctions).
    $scratchParent = Join-Path ([IO.Path]::GetFullPath($RepositoryRoot)) '.test-tmp'
    $scratchRoot = Join-Path $scratchParent ([guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $scratchRoot -Force | Out-Null
    $scratchRoot
}

function New-VerifiedTestJunction {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][string] $Target
    )

    $linkFull = [IO.Path]::GetFullPath($Path)
    $targetFull = [IO.Path]::GetFullPath($Target)
    $precondition = "Test precondition failed: junction could not be created under $(Split-Path -Parent $linkFull) (link '$linkFull' -> '$targetFull')"
    try { $null = New-TestReparsePoint -Path $linkFull -Target $targetFull -ErrorAction Stop }
    catch { throw "${precondition}: $($_.Exception.Message)" }

    $item = Get-Item -LiteralPath $linkFull -Force -ErrorAction SilentlyContinue
    $expectedLinkType = if ([OperatingSystem]::IsWindows()) { 'Junction' } else { 'SymbolicLink' }
    if ($null -eq $item -or [string]$item.LinkType -cne $expectedLinkType) {
        throw "${precondition}: expected a $expectedLinkType, found '$(if ($null -eq $item) { 'nothing' } else { [string]$item.LinkType })'."
    }
    $separators = [char[]]@([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    $comparison = if ([OperatingSystem]::IsWindows()) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    $actualTarget = [IO.Path]::GetFullPath([string]$item.LinkTarget).TrimEnd($separators)
    if (-not $actualTarget.Equals($targetFull.TrimEnd($separators), $comparison)) {
        throw "${precondition}: it points at '$actualTarget'."
    }

    # A link that exists but does not carry writes to its target does not provide the fixture either. Some Windows
    # hosts accept file writes through a junction under $env:TEMP yet silently drop directory creation, so probe both.
    $probeLeaf = '.junction-probe-' + [guid]::NewGuid().ToString('N')
    $probeDirectoryThroughLink = Join-Path $linkFull $probeLeaf
    $probeDirectoryAtTarget = Join-Path $targetFull $probeLeaf
    $probeFileLeaf = 'probe.txt'
    try {
        try {
            [void][IO.Directory]::CreateDirectory($probeDirectoryThroughLink)
            [IO.File]::WriteAllText((Join-Path $probeDirectoryThroughLink $probeFileLeaf), $probeLeaf)
        }
        catch { throw "${precondition}: writing through it failed: $($_.Exception.Message)" }
        $probeFileAtTarget = Join-Path $probeDirectoryAtTarget $probeFileLeaf
        if (-not ([IO.File]::Exists($probeFileAtTarget) -and [IO.File]::ReadAllText($probeFileAtTarget) -ceq $probeLeaf)) {
            throw "${precondition}: a directory and file written through it did not reach the target."
        }
    }
    finally {
        if ([IO.File]::Exists((Join-Path $probeDirectoryAtTarget $probeFileLeaf))) { [IO.File]::Delete((Join-Path $probeDirectoryAtTarget $probeFileLeaf)) }
        if ([IO.Directory]::Exists($probeDirectoryAtTarget)) { [IO.Directory]::Delete($probeDirectoryAtTarget, $false) }
    }
    $item
}

function Remove-TestJunction {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string] $Path)

    $linkFull = [IO.Path]::GetFullPath($Path)
    $item = Get-Item -LiteralPath $linkFull -Force -ErrorAction SilentlyContinue
    # Nothing to unlink when the fixture never became a link; the scratch-root removal handles plain directories.
    if ($null -eq $item -or [string]::IsNullOrWhiteSpace([string]$item.LinkType)) { return }
    # Remove only the link entry itself; never recurse through it into the target.
    if ([OperatingSystem]::IsWindows()) { [IO.Directory]::Delete($linkFull, $false) }
    else { [IO.File]::Delete($linkFull) }
    if ($null -ne (Get-Item -LiteralPath $linkFull -Force -ErrorAction SilentlyContinue)) {
        throw "Junction '$linkFull' still exists after removal."
    }
}

function Remove-TestRepositoryScratchRoot {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string] $Path)

    $rootFull = [IO.Path]::GetFullPath($Path)
    if (-not (Test-Path -LiteralPath $rootFull)) { return }
    if ((Split-Path -Leaf (Split-Path -Parent $rootFull)) -cne '.test-tmp') {
        throw "Refusing to remove '$rootFull': it is not a .test-tmp scratch root."
    }
    $links = @(Get-ChildItem -LiteralPath $rootFull -Recurse -Force | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_.LinkType) })
    if ($links.Count -gt 0) {
        throw "Refusing to recursively remove '$rootFull' while it still contains links: $($links.FullName -join ', ')"
    }
    Remove-Item -LiteralPath $rootFull -Recurse -Force
    $parent = Split-Path -Parent $rootFull
    if (@(Get-ChildItem -LiteralPath $parent -Force).Count -eq 0) { Remove-Item -LiteralPath $parent -Force }
}

function Resolve-TestPhysicalPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string] $Path)

    # Resolves every existing link component, for example macOS /var -> /private/var,
    # so fixtures under a symlinked temporary root are passed as physical paths.
    $fullPath = [IO.Path]::GetFullPath($Path)
    $current = [IO.Path]::GetPathRoot($fullPath)
    foreach ($segment in @($fullPath.Substring($current.Length).Split([IO.Path]::DirectorySeparatorChar, [StringSplitOptions]::RemoveEmptyEntries))) {
        $candidate = Join-Path $current $segment
        $target = if (Test-Path -LiteralPath $candidate) { [IO.Directory]::ResolveLinkTarget($candidate, $true) } else { $null }
        $current = if ($null -eq $target) { $candidate } else { [IO.Path]::GetFullPath($target.FullName) }
    }
    return $current
}

function Get-TestPowerShellExecutablePath {
    [CmdletBinding()]
    param()

    $executableName = if ([OperatingSystem]::IsWindows()) { 'pwsh.exe' } else { 'pwsh' }
    $executablePath = Join-Path $PSHOME $executableName
    if (-not (Test-Path -LiteralPath $executablePath -PathType Leaf)) {
        throw "The running PowerShell executable is missing: $executablePath"
    }
    return $executablePath
}

function New-TestPowerShellScriptCommand {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][string] $ScriptPath
    )

    # Returns a directly executable native command that forwards its arguments
    # to ScriptPath: a .cmd file on Windows and a mode 0755 sh script elsewhere.
    $powerShellPath = Get-TestPowerShellExecutablePath
    if ([OperatingSystem]::IsWindows()) {
        $commandPath = "$Path.cmd"
        $commandText = '@echo off' + "`r`n" +
            '"' + $powerShellPath + '" -NoLogo -NoProfile -NonInteractive -File "' + $ScriptPath + '" %*' + "`r`n" +
            'exit /b %ERRORLEVEL%' + "`r`n"
        [IO.File]::WriteAllText($commandPath, $commandText, [Text.ASCIIEncoding]::new())
        return $commandPath
    }

    $commandPath = "$Path.sh"
    $quote = { param([string] $Value) "'" + $Value.Replace("'", "'\''") + "'" }
    $commandText = '#!/bin/sh' + "`n" +
        'exec ' + (& $quote $powerShellPath) + ' -NoLogo -NoProfile -NonInteractive -File ' + (& $quote $ScriptPath) + ' "$@"' + "`n"
    [IO.File]::WriteAllText($commandPath, $commandText, [Text.UTF8Encoding]::new($false))
    [IO.File]::SetUnixFileMode($commandPath, [IO.UnixFileMode]'UserRead, UserWrite, UserExecute, GroupRead, GroupExecute, OtherRead, OtherExecute')
    return $commandPath
}

function ConvertFrom-TestJson {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline)]
        [AllowEmptyString()]
        [string] $InputObject,
        [switch] $AsHashtable
    )
    process {
        $parameters = @{ InputObject = $InputObject }
        if ($AsHashtable) { $parameters.AsHashtable = $true }
        $nativeCommand = Get-Command -Name 'Microsoft.PowerShell.Utility\ConvertFrom-Json'
        if ($nativeCommand.Parameters.ContainsKey('DateKind')) {
            $parameters.DateKind = 'String'
            Microsoft.PowerShell.Utility\ConvertFrom-Json @parameters
            return
        }
        $settings = [Newtonsoft.Json.JsonSerializerSettings]::new()
        $settings.DateParseHandling = [Newtonsoft.Json.DateParseHandling]::None
        $token = [Newtonsoft.Json.JsonConvert]::DeserializeObject($InputObject, $settings)
        ConvertFrom-TestJsonToken -Token $token -AsHashtable:$AsHashtable
    }
}

function Get-TestRepositoryLayout {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $RepositoryRoot
    )

    $root = [IO.Path]::GetFullPath($RepositoryRoot)
    $legacyCatalogPath = Join-Path $root 'catalog/skills-catalog.json'
    $legacySkillRoot = Join-Path $root '.agents/skills/auto-update-darktide-mod'
    $sourcePath = Join-Path $root 'catalog/source.json'
    $profilePath = Join-Path $root 'catalog/profiles.json'
    $skillRoot = Join-Path $root 'skills/auto-update-darktide-mod'
    $authorityPinPath = Join-Path $root 'config/authority-pin.json'
    $consumerGatePath = Join-Path $root 'config/consumer-gate.json'

    $hasLegacyCatalog = Test-Path -LiteralPath $legacyCatalogPath -PathType Leaf
    $hasLegacySkill = Test-Path -LiteralPath $legacySkillRoot -PathType Container
    $hasSource = Test-Path -LiteralPath $sourcePath -PathType Leaf
    $hasProfile = Test-Path -LiteralPath $profilePath -PathType Leaf
    $hasSkill = Test-Path -LiteralPath $skillRoot -PathType Container
    $hasAuthorityPin = Test-Path -LiteralPath $authorityPinPath -PathType Leaf
    $hasConsumerGate = Test-Path -LiteralPath $consumerGatePath -PathType Leaf
    $hasLegacyMarker = $hasLegacyCatalog -or $hasLegacySkill
    $hasSourceOwnedMarker = $hasSource -or $hasProfile -or $hasSkill
    $hasConsumerMarker = $hasAuthorityPin -or $hasConsumerGate

    if ($hasLegacyMarker -and ($hasSourceOwnedMarker -or $hasConsumerMarker)) {
        throw 'Repository layout is mixed; legacy and source-owned structures cannot coexist.'
    }
    if ($hasLegacyCatalog -and $hasLegacySkill -and -not $hasSourceOwnedMarker -and -not $hasConsumerMarker) {
        return [pscustomobject][ordered]@{
            Name = 'legacy'
            SkillsRootRelative = '.agents/skills'
            SkillPath = '.agents/skills/auto-update-darktide-mod'
            SkillsRoot = Join-Path $root '.agents/skills'
            SkillRoot = $legacySkillRoot
            ScriptRoot = Join-Path $legacySkillRoot 'scripts'
            CatalogPath = 'catalog/skills-catalog.json'
            ProfilePath = 'catalog/skills-catalog.json'
            SourcePath = $null
            AdapterPath = $null
            AuthorityPinPath = $null
            ConsumerGatePath = $null
            QualityWorkflowPath = $null
        }
    }
    if ($hasSource -and $hasProfile -and $hasSkill -and -not $hasLegacyMarker -and
        $hasAuthorityPin -eq $hasConsumerGate) {
        $layoutName = if ($hasAuthorityPin) { 'consumer' } else { 'standard-v1' }
        return [pscustomobject][ordered]@{
            Name = $layoutName
            SkillsRootRelative = 'skills'
            SkillPath = 'skills/auto-update-darktide-mod'
            SkillsRoot = Join-Path $root 'skills'
            SkillRoot = $skillRoot
            ScriptRoot = Join-Path $skillRoot 'scripts'
            CatalogPath = 'catalog/profiles.json'
            ProfilePath = 'catalog/profiles.json'
            SourcePath = 'catalog/source.json'
            AuthorityPinPath = if ($hasAuthorityPin) { 'config/authority-pin.json' } else { $null }
            ConsumerGatePath = if ($hasConsumerGate) { 'config/consumer-gate.json' } else { $null }
            QualityWorkflowPath = $null
        }
    }

    throw 'Repository layout is incomplete or unauthorized; only a complete legacy, pre-conversion, or consumer structure is accepted.'
}



function Get-TestSkillRepositoryPath {
    param(
        [Parameter(Mandatory)][string] $SkillRoot
    )

    $provenancePath = Join-Path $SkillRoot 'references/source-provenance.json'
    if (Test-Path -LiteralPath $provenancePath -PathType Leaf) {
        try {
            $provenance = Get-Content -LiteralPath $provenancePath -Raw | ConvertFrom-Json
            $candidate = [string]$provenance.skillRepositoryPath
            if ($candidate -in @('.agents/skills/auto-update-darktide-mod', 'skills/auto-update-darktide-mod')) {
                return $candidate
            }
        }
        catch {
            # Fall back to the bounded physical-path inference below.
        }
    }

    $skillRootFull = [IO.Path]::GetFullPath($SkillRoot)
    $skillsRoot = Split-Path -Parent $skillRootFull
    $skillsParent = Split-Path -Parent $skillsRoot
    if ((Split-Path -Leaf $skillsParent) -ceq '.agents') {
        return '.agents/skills/auto-update-darktide-mod'
    }
    return 'skills/auto-update-darktide-mod'
}

function Add-TestTranslationRules {
    param([Parameter(Mandatory)][string] $RepositoryRoot)

    $paths = @(
        'Darktide Translation Workspace/Rules/zh-tw_localization_base_rules.md'
        'Darktide Translation Workspace/Rules/zh-tw_initial_translation_rules.md'
        'Darktide Translation Workspace/Rules/zh-tw_revision_rules.md'
        'Darktide Translation Workspace/Rules/enhanced_descriptions_zh-tw_special_rules.md'
        'Referneces/Translation.md'
    )
    foreach ($path in $paths) {
        $file = Join-Path $RepositoryRoot $path
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $file) -Force
        [IO.File]::WriteAllText($file, "$path`n")
    }
    & git -C $RepositoryRoot -c core.autocrlf=false add -- @paths
    if ($LASTEXITCODE -ne 0) { throw 'Failed to stage translation rules in the test fixture.' }
}

function New-TestTranslationRepositoryTemplate {
    param([Parameter(Mandatory)][string] $RepositoryRoot)

    $null = [IO.Directory]::CreateDirectory($RepositoryRoot)
    & git -C $RepositoryRoot init --quiet --template=
    if ($LASTEXITCODE -ne 0) { throw 'Cannot initialize the translation repository template.' }
    & git -C $RepositoryRoot config core.autocrlf false
    if ($LASTEXITCODE -ne 0) { throw 'Cannot configure the translation repository template.' }
    & git -C $RepositoryRoot config user.name 'Localization Fixture'
    if ($LASTEXITCODE -ne 0) { throw 'Cannot configure the translation repository template.' }
    & git -C $RepositoryRoot config user.email localization@example.invalid
    if ($LASTEXITCODE -ne 0) { throw 'Cannot configure the translation repository template.' }
    Add-TestTranslationRules -RepositoryRoot $RepositoryRoot
}

function New-TestSkillSourcePin {
    param(
        [Parameter(Mandatory)][string] $SkillRoot,
        [Parameter(Mandatory)][string] $OutputPath,
        [string] $RepositorySkillPath
    )

    $skillPath = if ([string]::IsNullOrWhiteSpace($RepositorySkillPath)) {
        Get-TestSkillRepositoryPath -SkillRoot $SkillRoot
    }
    else {
        $RepositorySkillPath.Replace('\', '/')
    }
    if ($skillPath -notin @('.agents/skills/auto-update-darktide-mod', 'skills/auto-update-darktide-mod')) {
        throw "Unsupported Skill source path for test pin: $skillPath"
    }
    $files = @(
        Get-ChildItem -LiteralPath $SkillRoot -File -Recurse | ForEach-Object {
            $bytes = [IO.File]::ReadAllBytes($_.FullName)
            $header = [Text.Encoding]::ASCII.GetBytes("blob $($bytes.LongLength)`0")
            [ordered]@{
                repositoryPath = $skillPath + '/' + [IO.Path]::GetRelativePath($SkillRoot, $_.FullName).Replace('\', '/')
                mode = '100644'
                blobOid = [Convert]::ToHexString([Security.Cryptography.SHA1]::HashData([byte[]]($header + $bytes))).ToLowerInvariant()
                size = $bytes.LongLength
                sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
            }
        } | Sort-Object { $_.repositoryPath } -CaseSensitive
    )
    $manifestBytes = [Text.UTF8Encoding]::new($false).GetBytes(($files | ConvertTo-Json -Depth 10 -Compress))
    $pin = [ordered]@{
        schemaVersion = 1
        sourceId = 'darktide-translate'
        repository = 'https://github.com/SyuanTsai/Skill-Darktide-Translate.git'
        requestedRef = 'test-fixture'
        resolvedCommit = '1111111111111111111111111111111111111111'
        resolvedVersion = '0.3.0-test.1'
        contentSha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($manifestBytes)).ToLowerInvariant()
        skillPath = $skillPath
        skillFiles = $files
    }
    $parent = Split-Path -Parent ([IO.Path]::GetFullPath($OutputPath))
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $pin | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $OutputPath -NoNewline
    [IO.Path]::GetFullPath($OutputPath)
}

function Set-TestRunSkillSourcePin {
    param(
        [Parameter(Mandatory)][Collections.IDictionary] $State,
        [Parameter(Mandatory)][string] $SourcePinPath
    )

    $pinDirectory = Join-Path ([string]$State.runRoot) 'review-artifacts'
    New-Item -ItemType Directory -Path $pinDirectory -Force | Out-Null
    $runPinPath = [IO.Path]::GetFullPath((Join-Path $pinDirectory 'skill-source-pin.json'))
    $sourcePinFull = [IO.Path]::GetFullPath($SourcePinPath)
    if ($sourcePinFull -cne $runPinPath) {
        [IO.File]::Copy($sourcePinFull, $runPinPath, $true)
    }
    $pin = Get-Content -LiteralPath $runPinPath -Raw | ConvertFrom-TestJson -AsHashtable
    $State.workflowRef = [string]$pin.requestedRef
    $State.workflowCommitOid = [string]$pin.resolvedCommit
    $State.workflowSourceRepository = [string]$pin.repository
    $State.workflowSourceVersion = [string]$pin.resolvedVersion
    $State.workflowSourceContentSha256 = [string]$pin.contentSha256
    $State.workflowSourcePinPath = $runPinPath
    $State.workflowSourcePinSha256 = (Get-FileHash -LiteralPath $runPinPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $runPinPath
}

function New-TestPinnedCompletedStageRun {
    param(
        [Parameter(Mandatory)][string] $SkillRoot,
        [Parameter(Mandatory)][string] $FixtureRoot,
        [Parameter(Mandatory)][string] $SourcePinPath
    )

    $installedParent = Join-Path $FixtureRoot 'installed'
    $installedSkillRoot = Join-Path $installedParent 'auto-update-darktide-mod'
    New-Item -ItemType Directory -Path $installedParent -Force | Out-Null
    Copy-Item -LiteralPath $SkillRoot -Destination $installedSkillRoot -Recurse

    $repository = Join-Path $FixtureRoot 'repository'
    $runId = [guid]::NewGuid().ToString()
    $short = $runId.Replace('-', '').Substring(0, 8)
    $runRoot = Join-Path $repository "AI Auto Update/In Progress/examplemod-$short"
    $artifactsRoot = Join-Path $runRoot 'artifacts'
    $sourceRoot = Join-Path $runRoot 'source'
    $modRelativePath = 'Warhammer 40,000 DARKTIDE/mods/ExampleMod'
    $lockKeyBytes = [Text.Encoding]::UTF8.GetBytes($modRelativePath.ToLowerInvariant())
    $lockKey = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($lockKeyBytes)).ToLowerInvariant()
    $modLockPath = Join-Path $repository "AI Auto Update/In Progress/.locks/mod/$lockKey.lock"
    New-Item -ItemType Directory -Path $artifactsRoot, $sourceRoot, $modLockPath -Force | Out-Null

    $artifactPath = Join-Path $artifactsRoot 'archive-listing.json'
    [IO.File]::WriteAllText($artifactPath, '{"schemaVersion":1}', [Text.UTF8Encoding]::new($false))
    $sourcePath = Join-Path $sourceRoot 'ExampleMod.zip'
    [IO.File]::WriteAllText($sourcePath, 'immutable source evidence', [Text.UTF8Encoding]::new($false))
    $statePath = Join-Path $runRoot 'state.json'
    $state = [ordered]@{
        schemaVersion = 15
        workflowSchemaVersion = 15
        runId = $runId
        statePath = [IO.Path]::GetFullPath($statePath)
        repositoryRoot = [IO.Path]::GetFullPath($repository)
        status = 'source-verified'
        runRoot = [IO.Path]::GetFullPath($runRoot)
        artifactsRoot = [IO.Path]::GetFullPath($artifactsRoot)
        mod = 'ExampleMod'
        repoModDirectory = 'ExampleMod'
        modRelativePath = $modRelativePath
        modLockPath = [IO.Path]::GetFullPath($modLockPath)
        modLockKey = $lockKey
        completedStages = @('verify-source')
        stageTimings = [ordered]@{
            'verify-source' = [ordered]@{
                result = 'passed'
                artifactSha256 = (Get-FileHash -LiteralPath $artifactPath -Algorithm SHA256).Hash.ToLowerInvariant()
            }
        }
    }
    $runPinPath = Set-TestRunSkillSourcePin -State $state -SourcePinPath $SourcePinPath
    [IO.File]::WriteAllText($statePath, ($state | ConvertTo-Json -Depth 20), [Text.UTF8Encoding]::new($false))

    $ownerPath = Join-Path $modLockPath 'owner.json'
    $owner = [ordered]@{
        schemaVersion = 2
        runId = $runId
        canonicalModRelativePath = $modRelativePath
        modLockKey = $lockKey
        plannedStatePath = [IO.Path]::GetFullPath($statePath)
        statePath = [IO.Path]::GetFullPath($statePath)
        reservationToken = [guid]::NewGuid().ToString('N')
        workerToken = $null
        machineName = $null
        workerId = $null
        workerProcessStartTicks = $null
        leaseMode = 'reserved'
        reservationState = 'between-stages'
        heartbeat = [DateTimeOffset]::UtcNow.ToString('o')
    }
    [IO.File]::WriteAllText($ownerPath, ($owner | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))

    [pscustomobject]@{
        SkillRoot = $installedSkillRoot
        RunnerPath = Join-Path $installedSkillRoot 'scripts/mod-update.ps1'
        RepositoryRoot = $repository
        RunRoot = $runRoot
        StatePath = $statePath
        PinPath = $runPinPath
        OwnerPath = $ownerPath
        ArtifactPath = $artifactPath
        SourcePath = $sourcePath
    }
}
