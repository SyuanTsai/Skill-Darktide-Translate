# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
$caseProbeRoot = Join-Path ([IO.Path]::GetTempPath()) ('.mod-update-case-probe-' + [guid]::NewGuid().ToString('N'))
$caseProbePath = Join-Path $caseProbeRoot 'CaseProbe'
$caseVariantProbePath = Join-Path $caseProbeRoot 'caseProbe'
try {
    [void][IO.Directory]::CreateDirectory($caseProbeRoot)
    $caseProbeStream = [IO.File]::Open($caseProbePath, [IO.FileMode]::CreateNew, [IO.FileAccess]::ReadWrite, [IO.FileShare]::ReadWrite)
    try { $caseProbeStream.Flush($true) }
    finally { $caseProbeStream.Dispose() }
    $testVolumeIsCaseInsensitive = [IO.File]::Exists($caseVariantProbePath)
}
finally {
    if ([IO.File]::Exists($caseProbePath)) { [IO.File]::Delete($caseProbePath) }
    if ([IO.Directory]::Exists($caseProbeRoot)) { [IO.Directory]::Delete($caseProbeRoot) }
}

Describe 'Deterministic Darktide MOD update automation' {
    BeforeAll {
        # Explicit fake compiler for consumer-gate localization fixtures.
        $PSDefaultParameterValues = @{ "*:SyntaxCompilerForTest" = { { "valid" } } }
        $repoRoot = Split-Path -Parent $PSScriptRoot
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $layout = Get-TestRepositoryLayout -RepositoryRoot $repoRoot
        $skillRoot = $layout.SkillRoot
        $runnerPath = Join-Path $skillRoot 'scripts/mod-update.ps1'
        $validatorPath = Join-Path $skillRoot 'scripts/Test-ModUpdateCandidate.ps1'
        $script:skillSourcePinPath = New-TestSkillSourcePin -SkillRoot $skillRoot -OutputPath (Join-Path $TestDrive 'skill-source-pin.json')

        # Native-host fixture helpers for cross-platform process cases.
        function Invoke-ChildPowerShellForTest {
            param(
                [Parameter(Mandatory)][string] $ScriptPath,
                [string[]] $ArgumentList = @(),
                [hashtable] $Environment = @{}
            )
            $start = [Diagnostics.ProcessStartInfo]::new()
            $start.FileName = (Get-Process -Id $PID).Path
            $start.UseShellExecute = $false
            $start.RedirectStandardOutput = $true
            $start.RedirectStandardError = $true
            foreach ($argument in @('-NoProfile', '-NonInteractive', '-File', $ScriptPath) + $ArgumentList) {
                [void]$start.ArgumentList.Add($argument)
            }
            foreach ($name in $Environment.Keys) { $start.Environment[[string]$name] = [string]$Environment[$name] }
            $process = [Diagnostics.Process]::new()
            $process.StartInfo = $start
            [void]$process.Start()
            $stdout = $process.StandardOutput.ReadToEndAsync()
            $stderr = $process.StandardError.ReadToEndAsync()
            $process.WaitForExit()
            [pscustomobject]@{ ExitCode = $process.ExitCode; Stdout = $stdout.Result; Stderr = $stderr.Result }
        }

        function New-RunnerFunctionModuleForTest {
            param([Parameter(Mandatory)][string[]] $Names)
            $tokens = $null
            $parseErrors = $null
            $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
            if (@($parseErrors).Count -ne 0) { throw 'The runner does not parse.' }
            $texts = foreach ($name in $Names) {
                $functionAst = $ast.Find({
                    param($node)
                    $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq $name
                }, $true)
                if ($null -eq $functionAst) { throw "Runner function is missing: $name" }
                $functionAst.Extent.Text
            }
            New-Module -ScriptBlock ([scriptblock]::Create($texts -join "`n"))
        }

        function New-TerminalOwnerRecoveryModuleForTest {
            param([Parameter(Mandatory)][Collections.IDictionary] $Owner)
            $finalizerPath = Join-Path (Join-Path $skillRoot 'scripts') 'Finalize-ModUpdateMerge.ps1'
            $tokens = $null
            $parseErrors = $null
            $ast = [Management.Automation.Language.Parser]::ParseFile($finalizerPath, [ref]$tokens, [ref]$parseErrors)
            if (@($parseErrors).Count -ne 0) { throw 'The finalizer does not parse.' }
            $functionAst = $ast.Find({
                param($node)
                $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
                    $node.Name -eq 'Resolve-ModUpdateFinalizationStateFromOwner'
            }, $true)
            if ($null -eq $functionAst) { throw 'The terminal-owner recovery function is missing.' }
            New-Module -ArgumentList $functionAst.Extent.Text, $Owner,
                (Join-Path $skillRoot 'scripts/PathSafety.psm1') -ScriptBlock {
                param($functionSource, $initialOwner, $pathSafety)
                Import-Module $pathSafety -Force
                $script:terminalOwner = $initialOwner
                function Assert-NoReparsePath { param($Path,$Root,$Label) [IO.Path]::GetFullPath($Path) }
                function Get-ModReservationSnapshot {
                    param($ModLockPath,$Repository)
                    [ordered]@{ exists = $true; value = $script:terminalOwner }
                }
                function Assert-ModUpdateFinalEvidence { param($EvidencePath,$RunId,$RepositoryRoot) }
                . ([scriptblock]::Create($functionSource))
            }
        }
    }

    # Scenario: An agent selects the Skill for an archive-backed MOD update or recovery.
    # Purpose: Keep one fixed runner, an independent validator, and only the required progressive-disclosure reference discoverable.
    It 'UnitT100_PublishesTheRunnerValidatorAndAutomationReference' {
        Test-Path -LiteralPath $runnerPath -PathType Leaf | Should -Be $true
        Test-Path -LiteralPath $validatorPath -PathType Leaf | Should -Be $true
        Test-Path -LiteralPath (Join-Path $skillRoot 'references/automation.md') -PathType Leaf | Should -Be $true
        Test-Path -LiteralPath (Join-Path $skillRoot 'references/translation-quality.md') -PathType Leaf | Should -Be $true
        foreach ($script in @('Receive-NexusMainFile.ps1', 'Test-SourceReceipt.ps1', 'Invoke-ModUpdateQueue.ps1', 'SharedCoordinationLock.psm1', 'New-LocalizationWorkset.ps1', 'Apply-LocalizationWorkset.ps1')) {
            Test-Path -LiteralPath (Join-Path (Join-Path $skillRoot 'scripts') $script) -PathType Leaf | Should -Be $true
        }

        $skill = Get-Content -LiteralPath (Join-Path $skillRoot 'SKILL.md') -Raw
        $skill | Should -Match 'scripts/mod-update\.ps1'
        $skill | Should -Match 'scripts/Test-ModUpdateCandidate\.ps1'
        $skill | Should -Match 'references/automation\.md'
        $skill | Should -Match 'references/translation-quality\.md'
    }

    # Scenario: The fixed automation package is loaded into a PowerShell session that relies on built-in automatic variables.
    # Purpose: Prevent local assignments from shadowing PowerShell's pipeline-input and regex-match automatic variables.
    It 'UnitT105_AvoidsAssignmentsToInputAndMatchesAutomaticVariables' {
        $scriptFiles = Get-ChildItem -LiteralPath (Join-Path $skillRoot 'scripts') -File |
            Where-Object { $_.Extension -in @('.ps1', '.psm1') }

        foreach ($scriptFile in $scriptFiles) {
            $scriptContent = Get-Content -LiteralPath $scriptFile.FullName -Raw
            $scriptContent | Should -Not -Match '(?im)^\s*\$(?:input|matches)\s*=' -Because $scriptFile.Name
        }
    }

    # Scenario: A caller supplies a provider item while one of its lexical ancestors is a link.
    # Purpose: Keep the lightweight local helper walking every ancestor to the declared root.
    It 'UnitT106_InspectsEachLexicalAncestorForReparseMetadata' {
        $pathSafetyPath = Join-Path $skillRoot 'scripts/PathSafety.psm1'
        $pathSafety = Get-Content -LiteralPath $pathSafetyPath -Raw
        $pathSafety | Should -Match '(?s)\$current = \$full.*?for \(\$depth = 0; \$depth -lt 2048; \$depth\+\+\).*?FileAttributes\]::ReparsePoint'
        $pathSafety | Should -Match '(?s)\$current\.Equals\(\$root, \$comparison\).*?\{ break \}'
        $pathSafety | Should -Not -Match 'knownSafePhysicalPaths'
    }

    # Scenario: A candidate path contains parent traversal that normalizes outside its declared root.
    # Purpose: Keep the local primitive's authorization boundary to platform-aware lexical containment.
    It 'UnitT368_RejectsParentTraversalOutsideTheContainingRoot' {
        Import-Module (Join-Path $skillRoot 'scripts/PathSafety.psm1') -Force
        $root = Join-Path $TestDrive 'contained-root'
        [void][IO.Directory]::CreateDirectory($root)

        Resolve-PortableContainedPath -Root $root -Path 'inside/file.json' |
            Should -BeExactly ([IO.Path]::GetFullPath((Join-Path $root 'inside/file.json')))
        { Resolve-PortableContainedPath -Root $root -Path '../escape.json' } |
            Should -Throw '*escapes its containing root*'
    }

    # Scenario: The package uses only the local lock, publication, containment, and residue primitives.
    # Purpose: Prevent the deleted authority runtime from returning through a manifest, registry, or platform API call.
    It 'UnitT369_UsesOnlyLocalPortablePrimitives' {
        $pathSafety = Get-Content -LiteralPath (Join-Path $skillRoot 'scripts/PathSafety.psm1') -Raw
        $pathSafety | Should -Match '\[IO\.File\]::Open\('
        $pathSafety | Should -Match '\[IO\.FileShare\]::None'
        $pathSafety | Should -Match '\[IO\.File\]::Move\('
        $pathSafety | Should -Match 'Resolve-PortableContainedPath'
        $pathSafety | Should -Match 'publish-\[0-9a-f\]'
        $deletedRuntimeTokens = @(
            ('Platform' + 'Runtime'), ('Open-' + 'Platform'), ('Assert-' + 'Platform'),
            ('Enter-' + 'Platform'), ('Publish-' + 'Platform'), ('Resolve-' + 'Platform')
        ) -join '|'
        $pathSafety | Should -Not -Match $deletedRuntimeTokens
    }

    # Scenario: A native host compares managed paths that differ only by case on its current volume.
    # Purpose: Keep containment and exclusion aligned with the filesystem instead of inferring semantics from the OS.
    It 'UnitT108U_UsesStrictUnixContainmentAndNativeExclusionComparison' {
        Import-Module (Join-Path $skillRoot 'scripts/PathSafety.psm1') -Force
        $root = Join-Path $TestDrive 'native-case-policy'
        [void][IO.Directory]::CreateDirectory((Join-Path $root 'Mods'))
        $caseVariantDirectory = Join-Path $root 'mods'
        $filesystemIsCaseInsensitive = [IO.Directory]::Exists($caseVariantDirectory)
        $expectedComparison = if ($filesystemIsCaseInsensitive) {
            [StringComparison]::OrdinalIgnoreCase
        }
        else {
            [StringComparison]::Ordinal
        }
        $containment = Get-PortablePathComparison -Root $root
        $containment | Should -Be $expectedComparison
        Get-PortablePathComparison -Root $root -Purpose Containment | Should -Be $expectedComparison
        Get-PortablePathComparison -Root $root -Purpose Exclusion | Should -Be $expectedComparison
        $prefix = (Join-Path $root 'Mods') + [IO.Path]::DirectorySeparatorChar
        (Join-Path $root 'mods/Escape.lua').StartsWith($prefix, $containment) | Should -Be $filesystemIsCaseInsensitive
        (Join-Path $root 'Mods/Inside.lua').StartsWith($prefix, $containment) | Should -BeTrue
    }

    if (-not $testVolumeIsCaseInsensitive) {
        # Scenario: A case-sensitive volume contains two real sibling directories whose names differ only by case.
        # Purpose: Prove case detection uses a unique temporary file instead of mistaking the sibling for an alias.
        It 'InterT407_DoesNotConflateCaseSensitiveSiblingDirectoriesDuringCaseDetection' {
            Import-Module (Join-Path $skillRoot 'scripts/PathSafety.psm1') -Force
            $parent = Join-Path $TestDrive 'case-sensitive-siblings'
            $upper = Join-Path $parent 'CaseRoot'
            $lower = Join-Path $parent 'caseRoot'
            [void][IO.Directory]::CreateDirectory($upper)
            [void][IO.Directory]::CreateDirectory($lower)
            Get-PortablePathComparison -Root $upper | Should -Be ([StringComparison]::Ordinal)
            @(Get-ChildItem -LiteralPath $upper -Force -Filter '.casecheck-*').Count | Should -Be 0
            @(Get-ChildItem -LiteralPath $lower -Force -Filter '.casecheck-*').Count | Should -Be 0
        }
    }

    # Scenario: Any native host checks that a path is outside a protected root.
    # Purpose: Use the protected root's actual filesystem comparison for local containment.
    It 'UnitT360_UsesTheNativePlatformComparisonForExclusionChecks' {
        Import-Module (Join-Path $skillRoot 'scripts/PathSafety.psm1') -Force
        $parent = Join-Path $TestDrive 'exclusion-policy'
        $root = Join-Path $parent 'CaseRoot'
        [void][IO.Directory]::CreateDirectory($root)
        $caseVariantRoot = Join-Path $parent 'caseRoot'
        $filesystemIsCaseInsensitive = [IO.Directory]::Exists($caseVariantRoot)
        $expectedComparison = if ($filesystemIsCaseInsensitive) {
            [StringComparison]::OrdinalIgnoreCase
        }
        else {
            [StringComparison]::Ordinal
        }
        Get-PortablePathComparison -Root $root -Purpose Exclusion | Should -Be $expectedComparison
        { Get-PortablePathComparison -Purpose Exclusion } | Should -Throw '*existing directory entry*'
        { Get-PortablePathComparison } | Should -Throw '*existing directory entry*'
        $expander = Get-Content -LiteralPath (Join-Path $skillRoot 'scripts/Expand-Schema14Reference.ps1') -Raw
        $expander | Should -Match 'Get-PortablePathComparison -Paths @\(\$resolvedSkillRoot, \$resolvedOutputRoot\) -Purpose Exclusion'
        $expander | Should -Not -Match 'exclusion always ignores case'
    }

    # Scenario: A filesystem-aware comparison is requested for the host filesystem root, which may be read-only.
    # Purpose: Determine case semantics from existing entries without creating a probe in an unowned ancestor.
    It 'UnitT408_DoesNotWriteACaseProbeIntoTheFilesystemRoot' {
        Import-Module (Join-Path $skillRoot 'scripts/PathSafety.psm1') -Force
        $filesystemRoot = [IO.Path]::GetPathRoot([IO.Path]::GetFullPath($TestDrive))
        { Get-PortablePathComparison -Paths @($filesystemRoot) } | Should -Not -Throw
        $pathSafety = Get-Content -LiteralPath (Join-Path $skillRoot 'scripts/PathSafety.psm1') -Raw
        $comparisonStart = $pathSafety.IndexOf('function Get-PortablePathComparison')
        $comparisonEnd = $pathSafety.IndexOf('function Resolve-PortableContainedPath', $comparisonStart)
        $comparisonSource = $pathSafety.Substring($comparisonStart, $comparisonEnd - $comparisonStart)
        $comparisonSource | Should -Not -Match 'while \(-not \[IO\.Directory\]::Exists\(\$candidate\)\)'
        $comparisonSource | Should -Match "ParameterSetName -ceq 'ExistingPaths'"
        $comparisonSource | Should -Match 'IO\.Directory\]::GetFileSystemEntries'
    }

    # Scenario: Any native host explicitly supplies its filesystem root through the writable-root parameter set.
    # Purpose: Refuse to create a temporary case probe in an unowned filesystem or drive root.
    It 'UnitT409_DoesNotWriteAWritableCaseProbeIntoTheFilesystemRoot' {
        Import-Module (Join-Path $skillRoot 'scripts/PathSafety.psm1') -Force
        $filesystemRoot = [IO.Path]::GetPathRoot([IO.Path]::GetFullPath($TestDrive))
        $pathSafety = Get-Content -LiteralPath (Join-Path $skillRoot 'scripts/PathSafety.psm1') -Raw
        $comparisonStart = $pathSafety.IndexOf('function Get-PortablePathComparison')
        $comparisonEnd = $pathSafety.IndexOf('function Resolve-PortableContainedPath', $comparisonStart)
        $comparisonSource = $pathSafety.Substring($comparisonStart, $comparisonEnd - $comparisonStart)
        $writableRootStart = $comparisonSource.IndexOf('$probeRoot = [IO.Path]::GetFullPath($Root)')
        $rootGuardStart = $comparisonSource.IndexOf('[IO.Path]::GetPathRoot($probeRoot)', $writableRootStart)
        $writeProbeStart = $comparisonSource.IndexOf('$probeLeaf = ".casecheck-', $writableRootStart)

        $writableRootStart | Should -BeGreaterOrEqual 0
        $rootGuardStart | Should -BeGreaterThan $writableRootStart
        $writeProbeStart | Should -BeGreaterThan $rootGuardStart
        $comparisonSource.Substring($rootGuardStart, $writeProbeStart - $rootGuardStart) |
            Should -Match 'return Get-PortablePathComparison -Paths @\(\$probeRoot\)'

        $before = @([IO.Directory]::GetFileSystemEntries($filesystemRoot, '.casecheck-*'))
        $comparison = Get-PortablePathComparison -Root $filesystemRoot
        $after = @([IO.Directory]::GetFileSystemEntries($filesystemRoot, '.casecheck-*'))

        $comparison | Should -BeIn @([StringComparison]::Ordinal, [StringComparison]::OrdinalIgnoreCase)
        $after.Count | Should -Be $before.Count
        ($after -join "`0") | Should -BeExactly ($before -join "`0")
    }

    # Scenario: the current volume exposes a Git worktree path through a differently-cased prefix.
    # Purpose: The Candidate Gate must request the filesystem-aware exclusion comparer before evaluating the workset path.
    It 'UnitT393_UsesExclusionComparisonForLocalizationWorksetBoundary' {
        $candidate = Get-Content -LiteralPath $validatorPath -Raw
        $candidate | Should -Match 'Get-PortablePathComparison -Paths @\(\$worktreeFull, \$worksetFull\) -Purpose Exclusion'
        Import-Module (Join-Path $skillRoot 'scripts/PathSafety.psm1') -Force
        $worktree = Join-Path $TestDrive 'WorkTree'
        [void][IO.Directory]::CreateDirectory($worktree)
        $caseVariantWorktree = Join-Path $TestDrive 'worktree'
        $filesystemIsCaseInsensitive = [IO.Directory]::Exists($caseVariantWorktree)
        $worktreePrefix = ([IO.Path]::GetFullPath($worktree).TrimEnd(
                [IO.Path]::DirectorySeparatorChar
            ) + [IO.Path]::DirectorySeparatorChar)
        $caseAlias = [IO.Path]::GetFullPath((Join-Path $caseVariantWorktree 'review-artifacts/localization-workset.json'))
        $comparison = Get-PortablePathComparison -Root $worktree -Purpose Exclusion
        $caseAlias.StartsWith($worktreePrefix, $comparison) | Should -Be $filesystemIsCaseInsensitive
    }

    # Scenario: The Candidate state is on a volume whose injected comparer ignores case while its worktree volume is case-sensitive.
    # Purpose: Select the comparer from the verified worktree paths, not from the run-state volume, without requiring two CI volumes.
    It 'UnitT394_UsesTheWorktreeVolumeComparerForInstallRootIdentity' {
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($validatorPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $physicalInstallCommand = $ast.Find({
            param($node)
            if ($node -isnot [Management.Automation.Language.CommandAst] -or
                $node.GetCommandName() -cne 'Add-ValidationCheck') { return $false }
            @($node.CommandElements | Where-Object {
                    $_ -is [Management.Automation.Language.StringConstantExpressionAst] -and
                    $_.Value -ceq 'physical-install-tree'
                }).Count -eq 1
        }, $true)
        $physicalInstallCommand | Should -Not -BeNullOrEmpty
        $actionAst = @($physicalInstallCommand.CommandElements | Where-Object {
                $_ -is [Management.Automation.Language.ScriptBlockExpressionAst]
            })[0]

        $worktree = Join-Path $TestDrive 'CandidateWorktree'
        [void][IO.Directory]::CreateDirectory($worktree)
        $caseVariantWorktree = Join-Path $TestDrive 'candidateWorktree'
        $installRoot = Join-Path $caseVariantWorktree 'mods/ExampleMod'
        $module = New-Module -ArgumentList $actionAst.ScriptBlock.EndBlock.Extent.Text, $worktree, $installRoot -ScriptBlock {
            param($actionSource, $candidateWorktree, $candidateInstallRoot)
            $script:worktree = $candidateWorktree
            $script:state = @{ modRelativePath = 'mods/ExampleMod'; installRoot = $candidateInstallRoot }
            $script:statePathComparison = [StringComparison]::OrdinalIgnoreCase
            $script:observedComparerRoot = $null
            function Assert-NoReparsePath { param($Path,$Root,$Label) [IO.Path]::GetFullPath($Path) }
            function Assert-NoReparseTree { param($Path,$Root,$Label) [IO.Path]::GetFullPath($Path) }
            function Get-PortablePathComparison {
                param([string] $Root, [string] $Purpose = 'Containment')
                $script:observedComparerRoot = $Root
                [StringComparison]::Ordinal
            }
            $script:action = [scriptblock]::Create($actionSource)
        }
        try {
            { & $module { & $script:action } } | Should -Throw '*installRoot differs*'
            $observed = & $module { $script:observedComparerRoot }
            $observed | Should -BeExactly ([IO.Path]::GetFullPath($worktree))
        }
        finally { Remove-Module $module -Force }
    }

    # Scenario: The runner's ancestor walk is executed without the PathSafety module, as the legacy harness extracts it.
    # Purpose: Apply the same trusted-root stop on Unix so a symlinked system ancestor is not mistaken for a managed-path link.
    if (-not $IsWindows) {
        It 'InterT111U_LegacyAncestorWalkStopsAtTheTrustedRoot' {
            Get-Module -Name 'PathSafety' | Remove-Module -Force
            Get-Command -Name 'Test-PortableReparseItem' -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
            $module = New-RunnerFunctionModuleForTest -Names @('Assert-NoReparsePath')
            $real = Join-Path $TestDrive 'legacy-real'
            $alias = Join-Path $TestDrive 'legacy-alias'
            [void][IO.Directory]::CreateDirectory((Join-Path $real 'repo/a'))
            New-TestReparsePoint -Path $alias -Target $real | Out-Null
            New-TestReparsePoint -Path (Join-Path $real 'repo/linked') -Target $real | Out-Null
            $repository = Join-Path $alias 'repo'
            $invoke = { param($path, $root) Assert-NoReparsePath -Path $path -Root $root -Label 'Legacy' }
            (& $module $invoke (Join-Path $repository 'a') $repository) | Should -BeExactly ([IO.Path]::GetFullPath((Join-Path $repository 'a')))
            { & $module $invoke (Join-Path $repository 'linked') $repository } | Should -Throw '*symlink or reparse point*'
        }
    }

    # Scenario: The runner's ancestor walk is executed without the PathSafety module on any host.
    # Purpose: Keep the legacy fallback fail-closed for a link inside the verified root.
    It 'InterT361_LegacyAncestorWalkRejectsALinkInsideTheRoot' {
        Get-Module -Name 'PathSafety' | Remove-Module -Force
        Get-Command -Name 'Test-PortableReparseItem' -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        $module = New-RunnerFunctionModuleForTest -Names @('Assert-NoReparsePath')
        $repository = Join-Path $TestDrive 'legacy-root'
        $target = Join-Path $TestDrive 'legacy-target'
        [void][IO.Directory]::CreateDirectory((Join-Path $repository 'a'))
        [void][IO.Directory]::CreateDirectory($target)
        New-TestReparsePoint -Path (Join-Path $repository 'linked') -Target $target | Out-Null
        $invoke = { param($path, $root) Assert-NoReparsePath -Path $path -Root $root -Label 'Legacy' }
        (& $module $invoke (Join-Path $repository 'a') $repository) | Should -BeExactly ([IO.Path]::GetFullPath((Join-Path $repository 'a')))
        { & $module $invoke (Join-Path $repository 'linked') $repository } | Should -Throw '*symlink or reparse point*'
    }

    # Scenario: Two native-host child processes start together and compete for one FileShare.None lock.
    # Purpose: Prove exactly one process enters the critical section on Windows, Linux, and macOS.
    It 'InterT404_AllowsOnlyOneConcurrentNativeFileLockHolder' -Tag 'MultiProcess' {
        Import-Module (Join-Path $skillRoot 'scripts/PathSafety.psm1') -Force
        $lockRoot = Join-Path $TestDrive 'native-lock-race'
        [void][IO.Directory]::CreateDirectory($lockRoot)
        $startPath = Join-Path $TestDrive 'native-lock-race.start'
        $childPath = Join-Path $TestDrive 'native-lock-race.ps1'
        [IO.File]::WriteAllText($childPath, @'
param([string] $ModulePath, [string] $LockRoot, [string] $StartPath)
$ErrorActionPreference = 'Stop'
Import-Module -Name $ModulePath -Force
[IO.File]::WriteAllText((Join-Path $LockRoot "ready-$PID.gate"), 'ready', [Text.UTF8Encoding]::new($false))
while (-not [IO.File]::Exists($StartPath)) { [Threading.Thread]::Sleep(10) }
try {
    $lock = Enter-PortableFileLock -Root $LockRoot -Leaf 'race.guard' -TimeoutMilliseconds 250
    try { [Threading.Thread]::Sleep(800); [Console]::Out.Write('ACQUIRED') }
    finally { $lock.Dispose() }
}
catch [TimeoutException] { [Console]::Out.Write('TIMEOUT') }
'@, [Text.UTF8Encoding]::new($false))
        $processes = [Collections.Generic.List[Diagnostics.Process]]::new()
        try {
            foreach ($index in 1..2) {
                $start = [Diagnostics.ProcessStartInfo]::new()
                $start.FileName = (Get-Process -Id $PID).Path
                $start.UseShellExecute = $false
                $start.RedirectStandardOutput = $true
                $start.RedirectStandardError = $true
                foreach ($argument in @('-NoLogo', '-NoProfile', '-NonInteractive', '-File', $childPath,
                        '-ModulePath', (Join-Path $skillRoot 'scripts/PathSafety.psm1'), '-LockRoot', $lockRoot,
                        '-StartPath', $startPath)) { $start.ArgumentList.Add($argument) }
                $process = [Diagnostics.Process]::new()
                $process.StartInfo = $start
                $process.Start() | Should -BeTrue
                $processes.Add($process)
            }
            $readyWatch = [Diagnostics.Stopwatch]::StartNew()
            while ([IO.Directory]::GetFiles($lockRoot, 'ready-*.gate').Count -ne 2) {
                if ($readyWatch.ElapsedMilliseconds -ge 30000) { throw 'Native lock children did not become ready within 30 seconds.' }
                [Threading.Thread]::Sleep(20)
            }
            [IO.File]::WriteAllText($startPath, 'start')
            $results = foreach ($process in $processes) {
                $stdout = $process.StandardOutput.ReadToEndAsync()
                $stderr = $process.StandardError.ReadToEndAsync()
                $process.WaitForExit(10000) | Should -BeTrue
                $process.ExitCode | Should -Be 0 -Because $stderr.Result
                $stdout.Result
            }
            @($results | Where-Object { $_ -eq 'ACQUIRED' }).Count | Should -Be 1
            @($results | Where-Object { $_ -eq 'TIMEOUT' }).Count | Should -Be 1
        }
        finally {
            foreach ($process in $processes) {
                if (-not $process.HasExited) { $process.Kill($true); $process.WaitForExit() }
                $process.Dispose()
            }
        }
    }

    # Scenario: A target is created without replacement, rejected on a second no-replace move, then overwritten.
    # Purpose: Exercise both File.Move publication modes and verify no normal-operation temporary residue remains.
    It 'InterT405_PublishesWithOverwriteAndNoOverwriteMoves' {
        Import-Module (Join-Path $skillRoot 'scripts/PathSafety.psm1') -Force
        $root = Join-Path $TestDrive 'native-publication'
        [void][IO.Directory]::CreateDirectory($root)
        $missing = Get-PortableLeaseFileState -ParentPath $root -Leaf 'owner.lock' -AllowMissing
        $firstBytes = [Text.UTF8Encoding]::new($false).GetBytes('first')
        $secondBytes = [Text.UTF8Encoding]::new($false).GetBytes('second')

        $null = Publish-PortableLeaseFile -ParentPath $root -Leaf 'owner.lock' -Bytes $firstBytes -ExpectedState $missing -NoReplace
        { Publish-PortableLeaseFile -ParentPath $root -Leaf 'owner.lock' -Bytes $secondBytes -ExpectedState $missing -NoReplace } |
            Should -Throw '*target already exists*'
        $first = Get-PortableLeaseFileState -ParentPath $root -Leaf 'owner.lock'
        $null = Publish-PortableLeaseFile -ParentPath $root -Leaf 'owner.lock' -Bytes $secondBytes -ExpectedState $first

        [Text.UTF8Encoding]::new($false, $true).GetString([IO.File]::ReadAllBytes((Join-Path $root 'owner.lock'))) |
            Should -BeExactly 'second'
        @(Get-ChildItem -LiteralPath $root -Filter '*.tmp' -Force).Count | Should -Be 0
    }

    # Scenario: An owner is absent while a recognizable publication temporary remains after a crash.
    # Purpose: Report only this Skill's fixed temporary naming as BLOCKED residue.
    It 'InterT406_DetectsOnlyRecognizableCrashPublicationResidue' {
        Import-Module (Join-Path $skillRoot 'scripts/PathSafety.psm1') -Force
        $root = Join-Path $TestDrive 'native-residue'
        [void][IO.Directory]::CreateDirectory($root)
        $residueLeaf = '.owner.lock.publish-' + [guid]::NewGuid().ToString('N') + '.tmp'
        [IO.File]::WriteAllText((Join-Path $root $residueLeaf), 'staged owner')
        [IO.File]::WriteAllText((Join-Path $root '.other-tool.tmp'), 'unrelated')

        $residue = Get-PortableTransactionResidue -LockRoot $root -OwnerLeaf 'owner.lock'
        $residue.hasResidue | Should -BeTrue
        @($residue.entries) | Should -BeExactly @($residueLeaf)
    }

    # Scenario: A child process is terminated after an owned directory is renamed but before its quarantine is deleted.
    # Purpose: Make the quarantine name restart-stable and require the real helper to finish it on the next invocation.
    It 'InterT408_ResumesDeterministicDirectoryQuarantineAfterProcessTermination' -Tag 'MultiProcess' {
        $runnerTokens = $null
        $runnerErrors = $null
        $runnerAst = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$runnerTokens, [ref]$runnerErrors)
        @($runnerErrors).Count | Should -Be 0
        $functionNames = @('Remove-DirectoryTreeWithHeartbeat')
        $runnerFunctions = @($runnerAst.FindAll({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -in $functionNames
        }, $true))
        $runnerFunctions.Count | Should -Be $functionNames.Count
        $removalSource = $runnerFunctions[0].Extent.Text

        $finalizerPath = Join-Path (Join-Path $skillRoot 'scripts') 'Finalize-ModUpdateMerge.ps1'
        $finalizerTokens = $null
        $finalizerErrors = $null
        $finalizerAst = [Management.Automation.Language.Parser]::ParseFile($finalizerPath, [ref]$finalizerTokens, [ref]$finalizerErrors)
        @($finalizerErrors).Count | Should -Be 0
        $ownedDirectorySource = $finalizerAst.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
                $node.Name -eq 'Remove-ModUpdateOwnedDirectory'
        }, $true).Extent.Text

        $root = Join-Path $TestDrive 'deterministic-removal-root'
        $owned = Join-Path $root 'run-owned'
        [void][IO.Directory]::CreateDirectory($owned)
        [IO.File]::WriteAllText((Join-Path $owned 'payload.txt'), 'payload')
        $quarantine = $owned + '.codex-removal'
        $ready = Join-Path $TestDrive 'directory-quarantined.ready'
        $childPath = Join-Path $TestDrive 'directory-removal-child.ps1'
        [IO.File]::WriteAllText($childPath, @'
param([string] $RemovalSourceBase64, [string] $OwnedPath, [string] $RootPath, [string] $ReadyPath)
$ErrorActionPreference = 'Stop'
function Update-ActiveReservationHeartbeat { param([switch] $Force) }
function Update-ActiveSharedCoordinationHeartbeat { param([switch] $Force) }
function Assert-NoReparseTree { param($Path,$Root,$Label) [IO.Path]::GetFullPath($Path) }
function Assert-NoReparsePath { param($Path,$Root,$Label) [IO.Path]::GetFullPath($Path) }
$source = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($RemovalSourceBase64))
$move = '[IO.Directory]::Move($removalRoot, $quarantine)'
$pause = $move + [Environment]::NewLine +
    '[IO.File]::WriteAllText($ReadyPath, ''ready'')' + [Environment]::NewLine +
    'while ($true) { [Threading.Thread]::Sleep(50) }'
$source = $source.Replace($move, $pause)
. ([scriptblock]::Create($source))
Remove-DirectoryTreeWithHeartbeat -Path $OwnedPath -Root $RootPath
'@, [Text.UTF8Encoding]::new($false))
        $sourceBase64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($removalSource))
        $start = [Diagnostics.ProcessStartInfo]::new()
        $start.FileName = (Get-Process -Id $PID).Path
        $start.UseShellExecute = $false
        foreach ($argument in @('-NoLogo', '-NoProfile', '-NonInteractive', '-File', $childPath,
                '-RemovalSourceBase64', $sourceBase64, '-OwnedPath', $owned, '-RootPath', $root,
                '-ReadyPath', $ready)) { $start.ArgumentList.Add($argument) }
        $process = [Diagnostics.Process]::new()
        $process.StartInfo = $start
        try {
            $process.Start() | Should -BeTrue
            $watch = [Diagnostics.Stopwatch]::StartNew()
            while (-not [IO.File]::Exists($ready)) {
                if ($process.HasExited) { throw "Directory-removal child exited before quarantine: $($process.ExitCode)" }
                if ($watch.ElapsedMilliseconds -ge 30000) { throw 'Directory-removal child did not reach quarantine within 30 seconds.' }
                [Threading.Thread]::Sleep(20)
            }
            $process.Kill($true)
            $process.WaitForExit()
            [IO.Directory]::Exists($owned) | Should -BeFalse
            [IO.Directory]::Exists($quarantine) | Should -BeTrue

            $module = New-Module -ArgumentList $removalSource, $ownedDirectorySource -ScriptBlock {
                param($removeSource, $ownedSource)
                function Update-ActiveReservationHeartbeat { param([switch] $Force) }
                function Update-ActiveSharedCoordinationHeartbeat { param([switch] $Force) }
                function Assert-NoReparseTree { param($Path,$Root,$Label) [IO.Path]::GetFullPath($Path) }
                function Assert-NoReparsePath { param($Path,$Root,$Label) [IO.Path]::GetFullPath($Path) }
                . ([scriptblock]::Create($removeSource))
                . ([scriptblock]::Create($ownedSource))
            }
            try {
                & $module {
                    param($ownedPath, $rootPath)
                    Remove-ModUpdateOwnedDirectory -Path $ownedPath -Root $rootPath -Label 'Recovered run root'
                } $owned $root
            }
            finally { Remove-Module $module -Force }
            [IO.Directory]::Exists($owned) | Should -BeFalse
            [IO.Directory]::Exists($quarantine) | Should -BeFalse
        }
        finally {
            if (-not $process.HasExited) { $process.Kill($true); $process.WaitForExit() }
            $process.Dispose()
        }
    }

    # Scenario: Production install is terminated after renaming an existing MOD to its deterministic quarantine.
    # Purpose: A retry of the same incomplete install stage must remove the quarantine before installing the staged tree.
    It 'InterT409_ResumesInstallAfterTerminationAtTheQuarantineRename' -Tag 'MultiProcess' {
        $runnerTokens = $null
        $runnerErrors = $null
        $runnerAst = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$runnerTokens, [ref]$runnerErrors)
        @($runnerErrors).Count | Should -Be 0
        $sources = @{}
        foreach ($name in @('Remove-DirectoryTreeWithHeartbeat', 'Invoke-Install')) {
            $functionAst = $runnerAst.Find({
                param($node)
                $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq $name
            }, $true)
            $functionAst | Should -Not -BeNullOrEmpty
            $sources[$name] = $functionAst.Extent.Text
        }

        $runRoot = Join-Path $TestDrive 'install-retry-run'
        $source = Join-Path $runRoot 'extracted/ExampleMod'
        $worktree = Join-Path $TestDrive 'install-retry-worktree'
        $target = Join-Path $worktree 'Warhammer 40,000 DARKTIDE/mods/ExampleMod'
        $quarantine = $target + '.codex-removal'
        $artifacts = Join-Path $runRoot 'artifacts'
        [void][IO.Directory]::CreateDirectory($source)
        [void][IO.Directory]::CreateDirectory($target)
        [void][IO.Directory]::CreateDirectory($artifacts)
        [IO.File]::WriteAllText((Join-Path $source 'new.txt'), 'new payload')
        [IO.File]::WriteAllText((Join-Path $target 'old.txt'), 'old payload')

        $ready = Join-Path $TestDrive 'install-quarantined.ready'
        $childPath = Join-Path $TestDrive 'install-retry-child.ps1'
        [IO.File]::WriteAllText($childPath, @'
param(
    [string] $RemovalSourceBase64,
    [string] $InstallSourceBase64,
    [string] $RunRoot,
    [string] $Worktree,
    [string] $ArtifactsRoot,
    [string] $ReadyPath
)
$ErrorActionPreference = 'Stop'
function Get-VerifiedExtractionEvidence { } # This process fixture isolates quarantine recovery.
function Update-ActiveReservationHeartbeat { param([switch] $Force) }
function Update-ActiveSharedCoordinationHeartbeat { param([switch] $Force) }
function Get-CompletedStageResult { param($State,$Name) $null }
function Start-Stage { param($Name) @{ name = $Name } }
function Assert-LockOwner { param($State) }
function Assert-NoReparsePath { param($Path,$Root,$Label,[switch]$AllowMissing) [IO.Path]::GetFullPath($Path) }
function Assert-NoReparseTree { param($Path,$Root,$Label) [IO.Path]::GetFullPath($Path) }
function Assert-ContainedPath { param($Candidate,$Root,$Label) [IO.Path]::GetFullPath($Candidate) }
function Get-PortablePathComparison { param($Root,$Purpose) [StringComparison]::OrdinalIgnoreCase }
function Copy-DirectoryBytes { throw 'Install copy must not begin before the terminated cleanup resumes.' }
function New-Manifest { throw 'Manifest creation must not begin before the terminated cleanup resumes.' }
function New-GitNormalizationManifest { throw 'Normalization must not begin before the terminated cleanup resumes.' }
function Complete-Stage { throw 'Completion must not begin before the terminated cleanup resumes.' }
$removalSource = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($RemovalSourceBase64))
$move = '[IO.Directory]::Move($removalRoot, $quarantine)'
$pause = $move + [Environment]::NewLine +
    '[IO.File]::WriteAllText($ReadyPath, ''ready'')' + [Environment]::NewLine +
    'while ($true) { [Threading.Thread]::Sleep(50) }'
. ([scriptblock]::Create($removalSource.Replace($move, $pause)))
. ([scriptblock]::Create([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($InstallSourceBase64))))
$state = [ordered]@{
    extractionRoot = Join-Path $RunRoot 'extracted'
    repoModDirectory = 'ExampleMod'
    runRoot = $RunRoot
    worktreePath = $Worktree
    artifactsRoot = $ArtifactsRoot
}
Invoke-Install -State $state
'@, [Text.UTF8Encoding]::new($false))
        $removalBase64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($sources['Remove-DirectoryTreeWithHeartbeat']))
        $installBase64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($sources['Invoke-Install']))
        $start = [Diagnostics.ProcessStartInfo]::new()
        $start.FileName = (Get-Process -Id $PID).Path
        $start.UseShellExecute = $false
        foreach ($argument in @('-NoLogo', '-NoProfile', '-NonInteractive', '-File', $childPath,
                '-RemovalSourceBase64', $removalBase64, '-InstallSourceBase64', $installBase64,
                '-RunRoot', $runRoot, '-Worktree', $worktree, '-ArtifactsRoot', $artifacts,
                '-ReadyPath', $ready)) { [void]$start.ArgumentList.Add($argument) }
        $process = [Diagnostics.Process]::new()
        $process.StartInfo = $start
        try {
            $process.Start() | Should -BeTrue
            $watch = [Diagnostics.Stopwatch]::StartNew()
            while (-not [IO.File]::Exists($ready)) {
                if ($process.HasExited) { throw "Install child exited before quarantine: $($process.ExitCode)" }
                if ($watch.ElapsedMilliseconds -ge 30000) { throw 'Install child did not reach quarantine within 30 seconds.' }
                [Threading.Thread]::Sleep(20)
            }
            $process.Kill($true)
            $process.WaitForExit()
            [IO.Directory]::Exists($target) | Should -BeFalse
            [IO.Directory]::Exists($quarantine) | Should -BeTrue

            $module = New-Module -ArgumentList $sources['Remove-DirectoryTreeWithHeartbeat'], $sources['Invoke-Install'] -ScriptBlock {
                param($removalSource, $installSource)
                $script:completedStages = 0
                function Get-VerifiedExtractionEvidence { param($State,$Heartbeat) } # This process fixture isolates quarantine recovery.
                function Update-ActiveReservationHeartbeat { param([switch] $Force) }
                function Update-ActiveSharedCoordinationHeartbeat { param([switch] $Force) }
                function Get-CompletedStageResult { param($State,$Name) $null }
                function Start-Stage { param($Name) @{ name = $Name } }
                function Assert-LockOwner { param($State) }
                function Assert-NoReparsePath { param($Path,$Root,$Label,[switch]$AllowMissing) [IO.Path]::GetFullPath($Path) }
                function Assert-NoReparseTree { param($Path,$Root,$Label) [IO.Path]::GetFullPath($Path) }
                function Assert-ContainedPath { param($Candidate,$Root,$Label) [IO.Path]::GetFullPath($Candidate) }
                function Get-PortablePathComparison { param($Root,$Purpose) [StringComparison]::OrdinalIgnoreCase }
                function Copy-DirectoryBytes {
                    param($Source,$Destination)
                    [void][IO.Directory]::CreateDirectory($Destination)
                    [IO.File]::WriteAllText((Join-Path $Destination 'new.txt'), [IO.File]::ReadAllText((Join-Path $Source 'new.txt')))
                }
                function New-Manifest { param($Root,$OutputPath,$Kind) @{ sha256 = ('a' * 64); kind = $Kind } }
                function New-GitNormalizationManifest { param($State) @{ sha256 = ('b' * 64) } }
                function Complete-Stage { param($State,$Context,$ArtifactSha256,$Data) $script:completedStages++ }
                . ([scriptblock]::Create($removalSource))
                . ([scriptblock]::Create($installSource))
            }
            try {
                $state = [ordered]@{
                    extractionRoot = Join-Path $runRoot 'extracted'
                    repoModDirectory = 'ExampleMod'
                    runRoot = $runRoot
                    worktreePath = $worktree
                    artifactsRoot = $artifacts
                }
                & $module { param($retryState) Invoke-Install -State $retryState } $state
                (& $module { $script:completedStages }) | Should -Be 1
            }
            finally { Remove-Module $module -Force }

            [IO.Directory]::Exists($quarantine) | Should -BeFalse
            [IO.Directory]::Exists($target) | Should -BeTrue
            [IO.File]::ReadAllText((Join-Path $target 'new.txt')) | Should -BeExactly 'new payload'
            [IO.File]::Exists((Join-Path $target 'old.txt')) | Should -BeFalse
        }
        finally {
            if (-not $process.HasExited) { $process.Kill($true); $process.WaitForExit() }
            $process.Dispose()
        }
    }

    # Scenario: A live owner's process start time is read again later on each platform.
    # Purpose: Keep Windows creation-time identity exact while Linux/macOS wall-clock-derived drift never makes a live owner look inactive.
    It 'UnitT366_ToleratesUnixProcessStartDriftButKeepsWindowsExact' {
        Import-Module (Join-Path $skillRoot 'scripts/SharedCoordinationLock.psm1') -Force
        $ticks = (Get-Process -Id $PID).StartTime.ToUniversalTime().Ticks
        Test-CoordinationProcessStartMatch -ActualTicks $ticks -ExpectedTicks $ticks | Should -BeTrue
        Test-CoordinationProcessStartMatch -ActualTicks $ticks -ExpectedTicks 0 | Should -BeFalse
        if ($IsWindows) {
            Test-CoordinationProcessStartMatch -ActualTicks $ticks -ExpectedTicks ($ticks + 1) | Should -BeFalse
        }
        else {
            Test-CoordinationProcessStartMatch -ActualTicks $ticks -ExpectedTicks ($ticks + [TimeSpan]::FromSeconds(5).Ticks) | Should -BeTrue
            Test-CoordinationProcessStartMatch -ActualTicks $ticks -ExpectedTicks ($ticks - [TimeSpan]::FromSeconds(5).Ticks) | Should -BeTrue
            Test-CoordinationProcessStartMatch -ActualTicks $ticks -ExpectedTicks ($ticks + [TimeSpan]::FromSeconds(11).Ticks) | Should -BeFalse
        }
        $runner = Get-Content -LiteralPath $runnerPath -Raw
        $runner | Should -Not -Match 'StartTime\.ToUniversalTime\(\)\.Ticks -eq'
        ([regex]::Matches($runner, 'Test-CoordinationProcessStartMatch -ActualTicks')).Count | Should -Be 2
    }

    # Scenario: A localization plan names files whose MOD-directory prefix differs only by case.
    # Purpose: Scope MOD-directory containment with the platform comparer so Linux never accepts a case-variant directory.
    It 'UnitT367_ScopesModDirectoryContainmentWithThePlatformComparer' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw
        $runner | Should -Not -Match "StartsWith\(\`$State\.modRelativePath \+ '/', \[StringComparison\]::OrdinalIgnoreCase\)"
        $runner | Should -Match '\$modContainmentComparison = Get-PortablePathComparison -Paths @\('
        ([regex]::Matches($runner, "StartsWith\(\`$State\.modRelativePath \+ '/', \`$modContainmentComparison\)")).Count | Should -Be 2
        $runner | Should -Match '(?s)Enter-PortableFileLock @guardParameters'
        $runner | Should -Not -Match '\$guardStream = \[IO\.File\]::Open\('
    }

    # Scenario: A caller invokes a single stage or resumes the same run.
    # Purpose: Preserve the fixed command surface, structured JSON, timing, state, and idempotency contracts.
    It 'UnitT110_DeclaresTheFixedResumableStageContract' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw
        foreach ($stage in @('acquire-source', 'claim', 'verify-source', 'extract', 'install', 'localization', 'build-commits', 'validate', 'publish', 'review-snapshot', 'finalize-merge', 'run')) {
            $runner | Should -Match ([regex]::Escape("'$stage'"))
        }

        $runner | Should -Match 'state\.json'
        $runner | Should -Match 'stageTimings'
        $runner | Should -Match 'activeMilliseconds'
        $runner | Should -Match 'waitingMilliseconds'
        $runner | Should -Match 'artifactSha256'
        $runner | Should -Match 'ConvertTo-Json'
    }

    # Scenario: A merged MOD PR is ready for standard cleanup or contains a head that changed after Review.
    # Purpose: Provide one state-driven finalization implementation instead of generating MOD/date/SHA-specific scripts.
    It 'UnitT111_PublishesAReusableMergeFinalizationStage' {
        $finalizerPath = Join-Path (Join-Path $skillRoot 'scripts') 'Finalize-ModUpdateMerge.ps1'
        Test-Path -LiteralPath $finalizerPath -PathType Leaf | Should -BeTrue

        $runner = Get-Content -LiteralPath $runnerPath -Raw
        $finalizer = Get-Content -LiteralPath $finalizerPath -Raw
        $runner | Should -Match "'finalize-merge'"
        $runner | Should -Match 'Finalize-ModUpdateMerge\.ps1'
        $runner | Should -Match 'Invoke-ModUpdateMergeFinalization -State \$State'
        $finalizer | Should -Match 'function Get-MergeFinalizationDisposition'
        $finalizer | Should -Match 'function Invoke-ModUpdateMergeFinalization'
        $finalizer | Should -Match 'post-merge-reconciliation\.json'
        $finalizer | Should -Match 'merge-fingerprint\.json'
        $finalizer | Should -Not -Match 'Reconcile-Recolor-Skitarius|20260901|5000fa4f|26a1a93e'
    }

    # Scenario: GitHub reports an open, closed, reviewed-head merge, or post-Review changed-head PR.
    # Purpose: Derive the safe action only from the observed PR tuple and immutable reviewed F.
    It 'UnitT112_ClassifiesMergeFinalizationWithoutRunSpecificConstants' {
        $finalizerPath = Join-Path (Join-Path $skillRoot 'scripts') 'Finalize-ModUpdateMerge.ps1'
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($finalizerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $functionAst = $ast.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
                $node.Name -eq 'Get-MergeFinalizationDisposition'
        }, $true)
        $functionAst | Should -Not -BeNullOrEmpty
        $module = New-Module -ScriptBlock ([scriptblock]::Create($functionAst.Extent.Text))
        try {
            (& $module { Get-MergeFinalizationDisposition -PullRequestState 'OPEN' -ReviewedOid ('a' * 40) -ObservedHeadOid ('a' * 40) }) |
                Should -Be 'awaiting-merge'
            (& $module { Get-MergeFinalizationDisposition -PullRequestState 'OPEN' -ReviewedOid ('a' * 40) -ObservedHeadOid ('b' * 40) }) |
                Should -Be 'open-head-changed-after-review'
            (& $module { Get-MergeFinalizationDisposition -PullRequestState 'CLOSED' -ReviewedOid ('a' * 40) -ObservedHeadOid ('a' * 40) }) |
                Should -Be 'closed-without-merge'
            (& $module { Get-MergeFinalizationDisposition -PullRequestState 'MERGED' -ReviewedOid ('a' * 40) -ObservedHeadOid ('a' * 40) }) |
                Should -Be 'finalize-reviewed-head'
            (& $module { Get-MergeFinalizationDisposition -PullRequestState 'MERGED' -ReviewedOid ('a' * 40) -ObservedHeadOid ('b' * 40) }) |
                Should -Be 'reconcile-changed-head'
        }
        finally { Remove-Module $module -Force }
    }

    # Scenario: A translation unit has an existing human-edited zh-tw value or needs new Taiwanese Traditional Chinese wording.
    # Purpose: Make natural functional meaning, old-translation preservation, and English-first authority explicit across Schema 14 and 15.
    It 'UnitT113_DefinesTheHumanTranslationQualityContract' {
        $skill = Get-Content -LiteralPath (Join-Path $skillRoot 'SKILL.md') -Raw
        $automation = Get-Content -LiteralPath (Join-Path $skillRoot 'references/automation.md') -Raw
        $schema15 = Get-Content -LiteralPath (Join-Path $skillRoot 'references/schema-15.md') -Raw
        $translationQuality = Get-Content -LiteralPath (Join-Path $skillRoot 'references/translation-quality.md') -Raw
        $packageBinding = Get-Content -LiteralPath (Join-Path $skillRoot 'references/package-binding.md') -Raw
        $combined = @($skill, $automation, $schema15, $translationQuality) -join "`n"

        $combined | Should -Match 'English source and in-game context are the primary meaning authority'
        $combined | Should -Match 'zh-cn.*clarification reference.*not a wording template'
        $combined | Should -Match 'existing.*zh-tw.*curated human translation asset'
        $combined | Should -Match 'functional meaning.*not word-for-word coverage'
        $combined | Should -Match 'omitted nonessential modifier alone does not make a translation unusable'
        $combined | Should -Match 'byte-for-byte'
        $combined | Should -Match 'garbled|Simplified Chinese|wrong number|wrong unit|placeholder|markup|reversed|materially wrong mechanic'
        $translationQuality | Should -Match 'A one-to-one English-to-Chinese detail checklist is supporting evidence, not the acceptance definition'
        $packageBinding | Should -Match 'translation-quality\.md.*controls semantic translation authority'
    }

    # Scenario: A legacy-compatible state lacks optional fields when a changed merged head invalidates its old Gate and Review.
    # Purpose: Add missing state properties safely and retain only the stages that remain truthful.
    It 'UnitT114_ReconcilesAChangedMergedHeadWithoutAssumingOptionalPropertiesExist' {
        $finalizerPath = Join-Path (Join-Path $skillRoot 'scripts') 'Finalize-ModUpdateMerge.ps1'
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($finalizerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $functions = $ast.FindAll({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst]
        }, $true)
        $source = @($functions | Where-Object Name -in @('Set-MergeStateValue', 'Set-ModUpdateChangedHeadState') |
            ForEach-Object { $_.Extent.Text }) -join "`n"
        $module = New-Module -ScriptBlock ([scriptblock]::Create($source))
        try {
            $state = [ordered]@{
                status = 'awaiting-user-merge'
                reviewedOid = 'a' * 40
                localReview = [ordered]@{ result = 'passed' }
                reviewSnapshot = [ordered]@{ sha256 = '1' * 64 }
                completedStages = @('claim', 'validate', 'publish', 'review-snapshot')
                candidateGate = [ordered]@{ status = 'passed' }
            }
            $pullRequest = [ordered]@{
                headRefOid = 'b' * 40
                mergeCommit = [ordered]@{ oid = 'c' * 40 }
                mergedAt = '2026-09-01T00:00:00.0000000+00:00'
            }
            $updated = & $module {
                param($value, $pr)
                Set-ModUpdateChangedHeadState -State $value -PullRequest $pr -OriginMainOid ('d' * 40) `
                    -FingerprintSha256 ('e' * 64) -ReconciliationPath 'C:\evidence\post-merge-reconciliation.json' `
                    -ReconciliationSha256 ('f' * 64)
            } $state $pullRequest

            $updated.status | Should -Be 'waiting-user'
            $updated.waitingReason.code | Should -Be 'merged_head_changed_after_review'
            $updated.headOid | Should -Be ('b' * 40)
            $updated.reviewedOid | Should -BeNullOrEmpty
            $updated.localReview | Should -BeNullOrEmpty
            $updated.reviewSnapshot | Should -BeNullOrEmpty
            $updated.lastError | Should -BeNullOrEmpty
            $updated.Contains('lastError') | Should -BeTrue
            $updated.completedStages | Should -Be @('claim')
            $updated.candidateGate.status | Should -Be 'not-run'
        }
        finally { Remove-Module $module -Force }
    }

    # Scenario: A reviewed-head merge reaches terminal archival and exact resource cleanup.
    # Purpose: Preserve recoverable evidence, then remove the exact claim and run directories before release.
    It 'UnitT116_UsesOwnerCheckedPreservationForReviewedHeadFinalization' {
        $finalizerPath = Join-Path (Join-Path $skillRoot 'scripts') 'Finalize-ModUpdateMerge.ps1'
        $finalizer = Get-Content -LiteralPath $finalizerPath -Raw

        $finalizer | Should -Match 'AI Auto Update/Finished'
        $finalizer | Should -Match 'archive-manifest\.json'
        $finalizer | Should -Match 'Assert-ModUpdateFinalEvidence'
        $finalizer | Should -Match '@\(''worktree'', ''remove'', ''--'', \$worktree\)'
        $finalizer | Should -Match '@\(''update-ref'', ''-d'', \$localRef, \$reviewedOid\)'
        $finalizer | Should -Match 'Read-ActiveReservationOwner'
        $finalizer | Should -Match 'Suspend-ModReservationWorker -State \$State'
        $finalizer | Should -Match 'Invoke-ModUpdateTerminalCleanup'
        $finalizer | Should -Match 'Remove-ModUpdateOwnedDirectory'
        $finalizer | Should -Match 'claimDirectoryRemoved'
        $finalizer | Should -Match 'runRootRemoved'
        $finalizer | Should -Not -Match '\.mod-update-finalized\.json'
        $finalizer | Should -Not -Match '@\(''branch'', ''-D'''
        $finalizer | Should -Not -Match 'Remove-Item\s+-Recurse'
    }

    # Scenario: A new Schema 14 or 15 run relies on the translation-quality precedence refinement.
    # Purpose: Bind that normative reference to immutable run evidence and revalidate it at the independent Candidate Gate.
    It 'UnitT117_BindsTranslationQualityToTheRunAndCandidateGate' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw
        $validator = Get-Content -LiteralPath $validatorPath -Raw

        $runner | Should -Match "role = 'translation-quality'"
        $runner | Should -Match 'references/translation-quality\.md'
        $runner | Should -Match 'Translation quality path/blob/SHA-256'
        $validator | Should -Match "'translation-quality'"
        $validator | Should -Match "@\('workflow', 'review-baseline', 'package-binding', 'translation-quality', 'skill'"
        $validator | Should -Match 'Translation quality path/blob/SHA-256'
    }

    # Scenario: Git for Windows renders registered worktrees with forward slashes while state uses native full paths.
    # Purpose: Recognize the exact registered worktree without weakening the owner/path comparison.
    It 'UnitT118_MatchesTheExactWorktreeAcrossGitAndWindowsPathForms' {
        $finalizerPath = Join-Path (Join-Path $skillRoot 'scripts') 'Finalize-ModUpdateMerge.ps1'
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($finalizerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $functionAst = $ast.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
                $node.Name -eq 'Test-ModUpdateWorktreeRegistered'
        }, $true)
        $functionAst | Should -Not -BeNullOrEmpty
        $pathSafetyPath = Join-Path $skillRoot 'scripts/PathSafety.psm1'
        $module = New-Module -ArgumentList $pathSafetyPath, $functionAst.Extent.Text -ScriptBlock {
            param($modulePath, $functionSource)
            Import-Module -Name $modulePath -Force -ErrorAction Stop
            . ([scriptblock]::Create($functionSource))
        }
        try {
            $nativePath = Join-Path $TestDrive 'Darktide Update'
            [void][IO.Directory]::CreateDirectory($nativePath)
            $porcelainPath = $nativePath.Replace([char]92, [char]47)
            $porcelain = "worktree $porcelainPath`nHEAD $('a' * 40)`nbranch refs/heads/Update/example"
            (& $module { param($text, $path) Test-ModUpdateWorktreeRegistered -Porcelain $text -ExpectedPath $path } $porcelain $nativePath) |
                Should -BeTrue
            (& $module { param($text) Test-ModUpdateWorktreeRegistered -Porcelain $text -ExpectedPath 'F:\Runs\Other' } $porcelain) |
                Should -BeFalse
        }
        finally { Remove-Module $module -Force }
    }

    # Scenario: A PR was closed without merge and is later reopened or merged under the same retained run.
    # Purpose: Keep that explicit recovery state observable while rejecting unrelated waiting-user states.
    It 'UnitT119_AllowsOnlyTheRecordedClosedPrStateToResumeFinalization' {
        $finalizerPath = Join-Path (Join-Path $skillRoot 'scripts') 'Finalize-ModUpdateMerge.ps1'
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($finalizerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $functionAst = $ast.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
                $node.Name -eq 'Test-ModUpdateFinalizationStateStatus'
        }, $true)
        $functionAst | Should -Not -BeNullOrEmpty
        $module = New-Module -ScriptBlock ([scriptblock]::Create($functionAst.Extent.Text))
        try {
            (& $module { Test-ModUpdateFinalizationStateStatus -Status 'awaiting-user-merge' -CompletedStages @() -WaitingReason $null }) | Should -BeTrue
            (& $module { Test-ModUpdateFinalizationStateStatus -Status 'merged' -CompletedStages @('finalize-merge') -WaitingReason $null }) | Should -BeTrue
            (& $module { Test-ModUpdateFinalizationStateStatus -Status 'waiting-user' -CompletedStages @() -WaitingReason @{ code = 'pull_request_closed_without_merge' } }) | Should -BeTrue
            (& $module { Test-ModUpdateFinalizationStateStatus -Status 'waiting-user' -CompletedStages @() -WaitingReason @{ code = 'merge_topology_requires_reconciliation' } }) | Should -BeTrue
            (& $module { Test-ModUpdateFinalizationStateStatus -Status 'waiting-user' -CompletedStages @() -WaitingReason @{ code = 'open_head_changed_after_review' } }) | Should -BeTrue
            (& $module { Test-ModUpdateFinalizationStateStatus -Status 'waiting-user' -CompletedStages @() -WaitingReason @{ code = 'unrelated' } }) | Should -BeFalse
        }
        finally { Remove-Module $module -Force }
    }

    # Scenario: Cleanup verifies the exact remote tip before deleting the merged run branch.
    # Purpose: Make the remote delete atomic and keep archive and fingerprint hashes distinctly named.
    It 'UnitT120_DeletesTheRemoteBranchWithAnExactReviewedHeadLease' {
        $finalizer = Get-Content -LiteralPath (Join-Path (Join-Path $skillRoot 'scripts') 'Finalize-ModUpdateMerge.ps1') -Raw

        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseInput($finalizer, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $finalizationFunctions = @($ast.EndBlock.Statements | Where-Object {
            $_ -is [Management.Automation.Language.FunctionDefinitionAst] -and
                $_.Name -ceq 'Invoke-ModUpdateReviewedHeadFinalization'
        })
        $finalizationFunctions.Count | Should -Be 1
        $leaseAssignments = @($finalizationFunctions[0].Body.FindAll({
            param($node)
            $node -is [Management.Automation.Language.AssignmentStatementAst] -and
                $node.Left -is [Management.Automation.Language.VariableExpressionAst] -and
                $node.Left.VariablePath.UserPath -ceq 'remoteLease'
        }, $true))
        $leaseAssignments.Count | Should -Be 1
        $deleteCalls = @($finalizationFunctions[0].Body.FindAll({
            param($node)
            $node -is [Management.Automation.Language.CommandAst] -and
                $node.GetCommandName() -ceq 'Invoke-Git' -and
                $null -ne $node.Find({
                    param($argumentNode)
                    $argumentNode -is [Management.Automation.Language.VariableExpressionAst] -and
                        $argumentNode.VariablePath.UserPath -ceq 'remoteLease'
                }, $true)
        }, $true))
        $deleteCalls.Count | Should -Be 1
        $argumentParameters = @($deleteCalls[0].CommandElements | Where-Object {
            $_ -is [Management.Automation.Language.CommandParameterAst] -and $_.ParameterName -ceq 'Arguments'
        })
        $argumentParameters.Count | Should -Be 1
        $argumentIndex = $deleteCalls[0].CommandElements.IndexOf($argumentParameters[0]) + 1
        $argumentsAst = $deleteCalls[0].CommandElements[$argumentIndex]
        ($argumentsAst -is [Management.Automation.Language.ArrayExpressionAst]) | Should -BeTrue
        foreach ($operand in @($leaseAssignments[0].Right, $argumentsAst)) {
            @($operand.FindAll({
                param($node)
                $node -is [Management.Automation.Language.CommandAst] -or
                    $node -is [Management.Automation.Language.AssignmentStatementAst] -or
                    $node -is [Management.Automation.Language.InvokeMemberExpressionAst]
            }, $true)).Count | Should -Be 0
            foreach ($variable in @($operand.FindAll({
                param($node)
                $node -is [Management.Automation.Language.VariableExpressionAst]
            }, $true))) {
                $variable.VariablePath.UserPath | Should -BeIn @('remoteRef', 'reviewedOid', 'remoteLease', 'State')
            }
            foreach ($member in @($operand.FindAll({
                param($node)
                $node -is [Management.Automation.Language.MemberExpressionAst]
            }, $true))) {
                $member.Static | Should -BeFalse
                $member.Expression.Extent.Text | Should -BeExactly '$State'
                $member.Member.Extent.Text | Should -BeExactly 'remote'
            }
            foreach ($cast in @($operand.FindAll({
                param($node)
                $node -is [Management.Automation.Language.ConvertExpressionAst]
            }, $true))) {
                $cast.Type.TypeName.FullName | Should -BeExactly 'string'
            }
        }
        $remoteRef = 'refs/heads/Update/lease-boundary'
        $reviewedOid = '0123456789abcdef0123456789abcdef01234567'
        $State = [ordered]@{ remote = 'lease-test-remote' }
        $remoteLease = & ([scriptblock]::Create($leaseAssignments[0].Right.Extent.Text))
        $deleteArguments = @(& ([scriptblock]::Create($argumentsAst.Extent.Text)))
        $deleteArguments.Count | Should -Be 4
        foreach ($argument in $deleteArguments) { ($argument -is [string]) | Should -BeTrue }
        $deleteArguments[0] | Should -BeExactly 'push'
        $deleteArguments[1] | Should -BeExactly 'lease-test-remote'
        $deleteArguments[2] | Should -BeExactly '--force-with-lease=refs/heads/Update/lease-boundary:0123456789abcdef0123456789abcdef01234567'
        $deleteArguments[3] | Should -BeExactly ':refs/heads/Update/lease-boundary'
        @($deleteArguments | Where-Object { $_.StartsWith('--force-with-lease=', [StringComparison]::Ordinal) }).Count | Should -Be 1
        $finalizer | Should -Match 'fingerprintArtifactSha256 = \[string\]\$State\.mergeFingerprintSha256'
        $finalizer | Should -Match 'fingerprintBlobSha256 = \[string\]\$Fingerprint\.fingerprintBlobSha256'
        $finalizer | Should -Match 'archiveSha256 = \[string\]\$State\.archive\.sha256'
        $finalizer | Should -Not -Match 'fingerprintSha256 = \[string\]\$State\.archive\.sha256'
    }

    # Scenario: State records a Windows-form formal fingerprint path or an unsafe parent traversal.
    # Purpose: Normalize the valid repository-relative path while rejecting traversal before Git object lookup.
    It 'UnitT121_NormalizesAndContainsTheFormalFingerprintPath' {
        $finalizerPath = Join-Path (Join-Path $skillRoot 'scripts') 'Finalize-ModUpdateMerge.ps1'
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($finalizerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $functionAst = $ast.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
                $node.Name -eq 'Get-ModUpdateFingerprintPath'
        }, $true)
        $functionAst | Should -Not -BeNullOrEmpty
        $module = New-Module -ScriptBlock ([scriptblock]::Create($functionAst.Extent.Text))
        try {
            (& $module { Get-ModUpdateFingerprintPath -State @{ metadataPaths = @('.hash\example.hash') } }) |
                Should -Be '.hash/example.hash'
            { & $module { Get-ModUpdateFingerprintPath -State @{ metadataPaths = @('.hash/../other.hash') } } } |
                Should -Throw
        }
        finally { Remove-Module $module -Force }
    }

    # Scenario: Finalization constructs fetch destinations and deletion refspecs from identities recorded in state.
    # Purpose: Prove the remote exists and every constructed local/remote ref is a valid exact Git ref first.
    It 'UnitT122_ValidatesRecordedGitIdentitiesBeforeFinalization' {
        $finalizer = Get-Content -LiteralPath (Join-Path (Join-Path $skillRoot 'scripts') 'Finalize-ModUpdateMerge.ps1') -Raw

        $finalizer | Should -Match "@\('remote'\)"
        $finalizer | Should -Match '@\(''check-ref-format'', \$refName\)'
        $finalizer | Should -Match 'Recorded Git remote does not exist'
        $finalizer | Should -Match 'Recorded Git ref is invalid'
    }

    # Scenario: GitHub reports a squash or rebase merge whose reviewed head is not an ancestor of the merge commit.
    # Purpose: Retain evidence and the reservation for reconciliation instead of misclassifying the reviewed F or failing the run.
    It 'UnitT123_RetainsUnsupportedMergeTopologyWithFingerprintEvidence' {
        $finalizer = Get-Content -LiteralPath (Join-Path (Join-Path $skillRoot 'scripts') 'Finalize-ModUpdateMerge.ps1') -Raw

        $finalizer | Should -Match 'merge-topology-reconciliation\.json'
        $finalizer | Should -Match 'merge_topology_requires_reconciliation'
        $finalizer | Should -Match 'Invoke-ModUpdateMergeTopologyReconciliation'
        $finalizer | Should -Match '(?s)Get-ModUpdateFingerprintRecord.*?\$headInMerge.*?Invoke-ModUpdateMergeTopologyReconciliation'
    }

    # Scenario: Mutable state supplies both the run-owned source archive path and the eventual Finished filename.
    # Purpose: Derive both locations from the canonical run root and one safe filename before any move or delete.
    It 'UnitT124_ContainsSourceAndFinishedArchiveLocations' {
        $finalizer = Get-Content -LiteralPath (Join-Path (Join-Path $skillRoot 'scripts') 'Finalize-ModUpdateMerge.ps1') -Raw

        $finalizer | Should -Match 'function Get-ModUpdateArchiveLocations'
        $finalizer | Should -Match '\[IO\.Path\]::GetFileName\(\$filename\) -cne \$filename'
        $finalizer | Should -Match 'Join-Path \(Join-Path \(\[string\]\$State\.runRoot\) ''source''\) \$filename'
        $finalizer | Should -Match "Assert-ContainedPath.*?'Finished archive'"
        $finalizer | Should -Match 'Run-owned archive path differs from its canonical location'
    }

    # Scenario: Evidence is archived before source, branch, worktree, claim, and reservation cleanup finishes.
    # Purpose: Keep persisted timestamps and dispositions truthful at every interruption boundary.
    It 'UnitT125_DescribesArchivedEvidenceWithoutPrematureCleanupClaims' {
        $finalizer = Get-Content -LiteralPath (Join-Path (Join-Path $skillRoot 'scripts') 'Finalize-ModUpdateMerge.ps1') -Raw

        $finalizer | Should -Match "disposition = 'merge-verified-cleanup-pending'"
        $finalizer | Should -Match "disposition = 'merge-evidence-archived'"
        $finalizer | Should -Match 'archivedAt = Get-UtcTimestamp'
        $finalizer | Should -Not -Match "(?s)state-final\.json.*?disposition = 'merged-and-finalized'"
        $finalizer | Should -Match "status = 'merged-and-finalized'"
    }

    # Scenario: An open PR receives a commit after immutable F was reviewed.
    # Purpose: Retain F and its evidence, expose the changed head, and require a fresh Review before merge finalization.
    It 'UnitT126_WaitsWhenAnOpenPrHeadChangesAfterReview' {
        $finalizer = Get-Content -LiteralPath (Join-Path (Join-Path $skillRoot 'scripts') 'Finalize-ModUpdateMerge.ps1') -Raw

        $finalizer | Should -Match 'open-head-changed-after-review'
        $finalizer | Should -Match 'open_head_changed_after_review'
        $finalizer | Should -Match 'Set-MergeStateValue -State \$State -Name ''observedPrHeadOid'''
        $finalizer | Should -Match 'The open pull request head differs from reviewed F'
    }

    # Scenario: The process faults after any persisted terminal-cleanup boundary and reruns the same state.
    # Purpose: Keep the reservation held as cleanup-pending until writer release and both preservation markers are durable.
    It 'UnitT127_RecoversCleanupBoundary_<FaultPoint>_BeforeReleasingTheReservation' -ForEach @(
        @{ FaultPoint = 'cleanup-pending-persisted' },
        @{ FaultPoint = 'writer-lock-released' },
        @{ FaultPoint = 'claim-directory-removed' },
        @{ FaultPoint = 'run-root-removed' },
        @{ FaultPoint = 'before-reservation-release' }
    ) {
        $finalizerPath = Join-Path (Join-Path $skillRoot 'scripts') 'Finalize-ModUpdateMerge.ps1'
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($finalizerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $functions = @($ast.FindAll({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
                $node.Name -in @('Invoke-ModUpdateCleanupFaultInjection', 'Invoke-ModUpdateTerminalCleanup')
        }, $true))
        $functions.Count | Should -Be 2
        $productionSource = $functions.Extent.Text -join "`n"
        $module = New-Module -ArgumentList $productionSource -ScriptBlock {
            param($source)
            $script:owner = [ordered]@{ state = 'held'; reservationState = 'reserved'; cleanup = $null }
            $script:writerLease = [pscustomobject]@{ value = 'writer' }
            $script:events = [Collections.Generic.List[string]]::new()
            function Suspend-ModReservationWorker { param($State) $script:events.Add('worker-suspended') }
            function Start-ModReservationCleanup {
                param($State, $EvidencePath, $ClaimDirectory, $RunRoot, $FinalizationResult)
                if ($null -eq $script:owner.cleanup) {
                    $script:owner.reservationState = 'cleanup-pending'
                    $script:owner.cleanup = [ordered]@{
                        evidencePath = $EvidencePath; claimDirectory = $ClaimDirectory; runRoot = $RunRoot
                        finalizationResultSha256 = ('a' * 64)
                        finalizationResult = $FinalizationResult
                        writerLockReleased = $false; claimDirectoryRemoved = $false; runRootRemoved = $false
                    }
                }
                $script:owner
            }
            function Get-ModReservationCleanupState { param($State) $script:owner }
            function Exit-RunWriterLock { param($Lease) $script:events.Add('writer-released') }
            function Set-ModReservationCleanupStep {
                param($State, $Step)
                $script:owner.cleanup[$Step] = $true
                $script:events.Add("step:$Step")
                $script:owner
            }
            function Remove-ModUpdateOwnedDirectory {
                param($Path, $Root, $Label)
                $script:events.Add("removed:$Label")
            }
            function Release-ModReservation {
                param($State, $FinalizationResult)
                foreach ($step in @('writerLockReleased', 'claimDirectoryRemoved', 'runRootRemoved')) {
                    if (-not [bool]$script:owner.cleanup[$step]) { throw "release before $step" }
                }
                $script:owner.cleanup.finalizationResult = $FinalizationResult
                $script:owner.state = 'released'
                $script:owner.reservationState = 'released'
                $script:events.Add('reservation-released')
            }
            . ([scriptblock]::Create($source))
        }
        try {
            & $module {
                param($point)
                $script:ModUpdateCleanupFaultInjectionHook = {
                    param($observed)
                    if ($observed -ceq $point) { throw "fault:$observed" }
                }.GetNewClosure()
                { Invoke-ModUpdateTerminalCleanup -State @{ runId = 'cleanup-run' } -EvidencePath 'evidence' `
                        -ClaimDirectory 'claim' -ClaimRoot 'claims' -RunRoot 'run' -InProgressRoot 'in-progress' `
                        -FinalizationResult @{ result = 'passed' } } |
                    Should -Throw "*fault:$point*"
                $script:owner.state | Should -BeExactly 'held'
                $script:owner.reservationState | Should -BeExactly 'cleanup-pending'
                $script:owner.cleanup.finalizationResult.result | Should -BeExactly 'passed'

                $script:ModUpdateCleanupFaultInjectionHook = $null
                # Process recovery reacquires a new writer lease even when the
                # prior invocation persisted writerLockReleased.
                $script:writerLease = [pscustomobject]@{ value = 'recovered-writer' }
                Invoke-ModUpdateTerminalCleanup -State @{ runId = 'cleanup-run' } -EvidencePath 'evidence' `
                    -ClaimDirectory 'claim' -ClaimRoot 'claims' -RunRoot 'run' -InProgressRoot 'in-progress' `
                    -FinalizationResult @{ result = 'passed' }
                $script:owner.state | Should -BeExactly 'released'
                $script:owner.cleanup.writerLockReleased | Should -BeTrue
                $script:owner.cleanup.claimDirectoryRemoved | Should -BeTrue
                $script:owner.cleanup.runRootRemoved | Should -BeTrue
                $script:owner.cleanup.finalizationResult.result | Should -BeExactly 'passed'
                @($script:events | Where-Object { $_ -ceq 'reservation-released' }).Count | Should -Be 1
                @($script:events | Where-Object { $_ -ceq 'writer-released' }).Count | Should -BeGreaterOrEqual 1
            } $FaultPoint
        }
        finally { Remove-Module $module -Force }
    }

    # Scenario: The persisted reservation owner advances through cleanup-pending and each durable cleanup step.
    # Purpose: Prove the real state-transition functions reject early release, preserve the tuple, and release only after all steps.
    It 'UnitT128_RequiresEveryPersistedCleanupStepBeforeReservationRelease' {
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $required = @(
            'Get-ModFinalizationResultSha256', 'Invoke-ModReservationFaultInjection', 'Release-ModReservation',
            'Assert-ModReservationCleanupOwner', 'Start-ModReservationCleanup',
            'Get-ModReservationCleanupState', 'Set-ModReservationCleanupStep'
        )
        $functions = @($ast.FindAll({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -in $required
        }, $true))
        $functions.Count | Should -Be $required.Count
        $source = $functions.Extent.Text -join "`n"
        $owner = [ordered]@{
            schemaVersion = 3; state = 'held'; reservationState = 'merged'; runId = 'cleanup-state-run'
            modLockKey = 'cleanup-key'; leaseMode = 'reserved'; workerToken = $null
            reservationToken = [guid]::NewGuid().ToString('N'); heartbeat = [DateTimeOffset]::UtcNow.ToString('o')
        }
        $module = New-Module -ArgumentList $source, $owner -ScriptBlock {
            param($functionSource, $initialOwner)
            $script:owner = $initialOwner
            function Get-UtcTimestamp { [DateTimeOffset]::UtcNow.ToString('o') }
            function Read-ModReservationOwner { param($ModLockPath,$Repository) $script:owner }
            function Write-ModReservationOwner {
                param($ModLockPath, $Repository, $Value, $ExpectedReservationToken, $ExpectedWorkerToken)
                if ([string]$script:owner.reservationToken -cne [string]$ExpectedReservationToken -or
                    [string]$script:owner.workerToken -cne [string]$ExpectedWorkerToken) {
                    throw 'test CAS tuple changed'
                }
                $script:owner = $Value
            }
            function Get-ModReservationReleaseReceipt {
                param($State, $OwnerToken, [switch]$Publish)
                if ([string]$OwnerToken -cne [string]$script:owner.reservationToken) { throw 'test foreign terminal receipt' }
                [ordered]@{ path = 'terminal-receipt.json'; sha256 = ('a' * 64) }
            }
            . ([scriptblock]::Create($functionSource))
        }
        try {
            $state = [ordered]@{
                runId = 'cleanup-state-run'; modLockKey = 'cleanup-key'; modLockPath = (Join-Path $TestDrive 'owner.lock')
                repositoryRoot = $TestDrive; reservationToken = [string]$owner.reservationToken
            }
            $evidence = Join-Path $TestDrive 'finished/evidence'
            $claim = Join-Path $TestDrive 'claims/run'
            $runRoot = Join-Path $TestDrive 'in-progress/run'
            & $module {
                param($value, $evidencePath, $claimPath, $runPath)
                $heldJson = $script:owner | ConvertTo-Json -Depth 20 -Compress
                $missingToken = [ordered]@{}; foreach ($entry in $value.GetEnumerator()) { $missingToken[$entry.Key] = $entry.Value }
                $missingToken.Remove('reservationToken')
                { Release-ModReservation -State $missingToken -FinalizationResult @{ result = 'passed' } } | Should -Throw '*requires the caller reservation token*'
                $foreignHeld = [ordered]@{}; foreach ($entry in $value.GetEnumerator()) { $foreignHeld[$entry.Key] = $entry.Value }
                $foreignHeld.reservationToken = 'f' * 32
                { Release-ModReservation -State $foreignHeld -FinalizationResult @{ result = 'passed' } } | Should -Throw '*owner token changed*'
                ($script:owner | ConvertTo-Json -Depth 20 -Compress) | Should -BeExactly $heldJson

                $started = Start-ModReservationCleanup -State $value -EvidencePath $evidencePath `
                    -ClaimDirectory $claimPath -RunRoot $runPath -FinalizationResult @{ result = 'passed' }
                $started.state | Should -BeExactly 'held'
                $started.reservationState | Should -BeExactly 'cleanup-pending'
                $started.cleanup.finalizationResult.result | Should -BeExactly 'passed'
                $started.cleanup.finalizationResultSha256 | Should -Match '^[0-9a-f]{64}$'
                { Release-ModReservation -State $value -FinalizationResult @{ result = 'passed' } } | Should -Throw '*complete every persisted boundary*'

                $script:owner.reservationState = 'between-stages'
                (Start-ModReservationCleanup -State $value -EvidencePath $evidencePath `
                    -ClaimDirectory $claimPath -RunRoot $runPath -FinalizationResult @{ result = 'passed' }).reservationState | Should -BeExactly 'cleanup-pending'
                { Start-ModReservationCleanup -State $value -EvidencePath ($evidencePath + '-changed') `
                        -ClaimDirectory $claimPath -RunRoot $runPath -FinalizationResult @{ result = 'passed' } } | Should -Throw '*cleanup tuple changed*'

                foreach ($step in @('writerLockReleased', 'claimDirectoryRemoved', 'runRootRemoved')) {
                    $updated = Set-ModReservationCleanupStep -State $value -Step $step
                    $updated.cleanup[$step] | Should -BeTrue
                }
                Release-ModReservation -State $value -FinalizationResult @{ result = 'passed' }
                $script:owner.state | Should -BeExactly 'released'
                $script:owner.reservationState | Should -BeExactly 'released'
                $script:owner.releasedByOwnerToken | Should -BeExactly ([string]$value.reservationToken)
                $script:owner.cleanup.finalizationResult.result | Should -BeExactly 'passed'
                $releasedJson = $script:owner | ConvertTo-Json -Depth 20 -Compress
                { Release-ModReservation -State $value -FinalizationResult @{ result = 'passed' } } | Should -Not -Throw
                ($script:owner | ConvertTo-Json -Depth 20 -Compress) | Should -BeExactly $releasedJson
                $foreign = [ordered]@{}; foreach ($entry in $value.GetEnumerator()) { $foreign[$entry.Key] = $entry.Value }
                $foreign.reservationToken = 'f' * 32
                { Release-ModReservation -State $foreign -FinalizationResult @{ result = 'passed' } } | Should -Throw '*owner token changed*'
            } $state $evidence $claim $runRoot
        }
        finally { Remove-Module $module -Force }
    }

    # Scenario: Finalization removes exact run-owned directories and deletion may fail before a cleanup step advances.
    # Purpose: Exercise idempotent absence, owner-checked deletion, and release ordering without preserving marker files.
    It 'UnitT129_PublishesAndValidatesRealPreservedDirectoryMarkersBeforeRelease' {
        $finalizerPath = Join-Path (Join-Path $skillRoot 'scripts') 'Finalize-ModUpdateMerge.ps1'
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($finalizerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $required = @('Remove-ModUpdateOwnedDirectory', 'Invoke-ModUpdateCleanupFaultInjection', 'Invoke-ModUpdateTerminalCleanup')
        $functions = @($ast.FindAll({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -in $required
        }, $true))
        $functions.Count | Should -Be $required.Count
        $source = $functions.Extent.Text -join "`n"
        $pathSafetyPath = Join-Path (Join-Path $skillRoot 'scripts') 'PathSafety.psm1'
        $module = New-Module -ArgumentList $source, $pathSafetyPath -ScriptBlock {
            param($functionSource, $pathSafety)
            Import-Module $pathSafety -Force
            function Assert-NoReparsePath { param($Path,$Root,$Label) [IO.Path]::GetFullPath($Path) }
            function Remove-DirectoryTreeWithHeartbeat {
                param($Path,$Root)
                if ([IO.Directory]::Exists($Path)) { [IO.Directory]::Delete($Path, $true) }
            }
            . ([scriptblock]::Create($functionSource))
        }
        try {
            $root = Join-Path $TestDrive 'cleanup-root'
            $directory = Join-Path $root 'run'
            New-Item -ItemType Directory -Path $directory -Force | Out-Null
            & $module {
                param($directoryPath, $rootPath)
                Remove-ModUpdateOwnedDirectory -Path $directoryPath -Root $rootPath -Label 'Finalized run root'
                Test-Path -LiteralPath $directoryPath | Should -BeFalse
                { Remove-ModUpdateOwnedDirectory -Path $directoryPath -Root $rootPath -Label 'Finalized run root' } |
                    Should -Not -Throw
            } $directory $root

            & $module {
                param($rootPath)
                $script:owner = [ordered]@{
                    cleanup = [ordered]@{ writerLockReleased = $false; claimDirectoryRemoved = $false; runRootRemoved = $false }
                }
                $script:writerLease = @{ token = 'writer' }
                $script:releaseCount = 0
                function Remove-ModUpdateOwnedDirectory { throw 'injected directory removal failure' }
                function Suspend-ModReservationWorker { param($State) }
                function Start-ModReservationCleanup { param($State,$EvidencePath,$ClaimDirectory,$RunRoot,$FinalizationResult) $script:owner }
                function Exit-RunWriterLock { param($Lease) }
                function Set-ModReservationCleanupStep { param($State,$Step) $script:owner.cleanup[$Step] = $true; $script:owner }
                function Release-ModReservation { param($State,$FinalizationResult) $script:releaseCount++ }
                $claim = Join-Path $rootPath 'claim-failure'
                $run = Join-Path $rootPath 'run-failure'
                New-Item -ItemType Directory -Path $claim -Force | Out-Null
                New-Item -ItemType Directory -Path $run -Force | Out-Null
                { Invoke-ModUpdateTerminalCleanup -State @{ runId = 'failure-run' } -EvidencePath 'evidence' `
                        -ClaimDirectory $claim -ClaimRoot $rootPath -RunRoot $run -InProgressRoot $rootPath `
                        -FinalizationResult @{ result = 'passed' } } | Should -Throw '*removal failure*'
                $script:owner.cleanup.claimDirectoryRemoved | Should -BeFalse
                $script:owner.cleanup.runRootRemoved | Should -BeFalse
                $script:releaseCount | Should -Be 0
            } $root
        }
        finally { Remove-Module $module -Force }
    }

    # Scenario: Final evidence is already in its deterministic archive while later finalization steps are incomplete.
    # Purpose: Execute the real evidence validator through the retry call and bind its mandatory repository root.
    It 'UnitT129A_ValidatesExistingFinalEvidenceWithItsRepositoryRootOnRetry' {
        $finalizerPath = Join-Path (Join-Path $skillRoot 'scripts') 'Finalize-ModUpdateMerge.ps1'
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($finalizerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $validator = $ast.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
                $node.Name -eq 'Assert-ModUpdateFinalEvidence'
        }, $true)
        $retryCall = $ast.Find({
            param($node)
            $node -is [Management.Automation.Language.CommandAst] -and
                $node.GetCommandName() -eq 'Assert-ModUpdateFinalEvidence' -and
                $node.Extent.StartLineNumber -gt 650 -and $node.Extent.StartLineNumber -lt 720
        }, $true)
        $validator | Should -Not -BeNullOrEmpty
        $retryCall | Should -Not -BeNullOrEmpty

        $repository = Join-Path $TestDrive 'existing-final-evidence-repository'
        $evidenceFinal = Join-Path $repository 'AI Auto Update/Finished/.evidence/retry-run'
        [void][IO.Directory]::CreateDirectory($evidenceFinal)
        [IO.File]::WriteAllText((Join-Path $evidenceFinal 'state-final.json'),
            (@{ schemaVersion = 1; runId = 'retry-run'; disposition = 'merge-evidence-archived' } |
                ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $evidenceFinal 'archive-manifest.json'),
            (@{ schemaVersion = 1; runId = 'retry-run'; files = @() } |
                ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false))
        $module = New-Module -ArgumentList $validator.Extent.Text, $retryCall.Extent.Text,
            (Join-Path $skillRoot 'scripts/PathSafety.psm1') -ScriptBlock {
            param($validatorSource, $retrySource, $pathSafety)
            Import-Module $pathSafety -Force
            function Assert-NoReparseTree { param($Path,$Root,$Label) [IO.Path]::GetFullPath($Path) }
            function Assert-MergeFileTuple { param($Path,$Size,$Sha256) }
            function Assert-ContainedPath { param($Candidate,$Root,$Label) $Candidate }
            . ([scriptblock]::Create($validatorSource))
            $script:retrySource = $retrySource
        }
        try {
            & $module {
                param($evidencePath, $runIdentifier, $repositoryPath)
                $evidenceFinal = $evidencePath
                $runId = $runIdentifier
                $repository = $repositoryPath
                { & ([scriptblock]::Create($script:retrySource)) } | Should -Not -Throw
            } $evidenceFinal 'retry-run' $repository
        }
        finally { Remove-Module $module -Force }
    }

    # Scenario: Terminal-owner recovery receives differently-cased aliases on a case-insensitive native filesystem.
    # Purpose: Accept aliases that the filesystem identifies as the same repository, state, run, and lock paths.
    if ($testVolumeIsCaseInsensitive) {
        It 'InterT129B_RecoversTerminalOwnerThroughCaseInsensitivePathAliases' {
            $parent = Join-Path $TestDrive 'terminal-owner-alias'
            $repository = Join-Path $parent 'CaseRepository'
            $repositoryAlias = Join-Path $parent 'caserepository'
            $runRoot = Join-Path $repository 'AI Auto Update/In Progress/CaseRun'
            $statePath = Join-Path $runRoot 'state.json'
            $stateAlias = Join-Path $repositoryAlias 'ai auto update/in progress/caserun/STATE.JSON'
            $lockRoot = Join-Path $repository 'AI Auto Update/In Progress/.locks/mod'
            [void][IO.Directory]::CreateDirectory($lockRoot)
            $lockPath = Join-Path $lockRoot (('a' * 64) + '.lock')
            [IO.File]::WriteAllText($lockPath, '{}')
            $evidence = Join-Path $repository 'AI Auto Update/Finished/.evidence/alias-run'
            $supporting = Join-Path $evidence 'supporting'
            [void][IO.Directory]::CreateDirectory($supporting)
            $owner = [ordered]@{
                runId = 'alias-run'; reservationToken = 'b' * 32; statePath = $statePath
                cleanup = [ordered]@{ runRoot = $runRoot; evidencePath = $evidence }
            }
            $archived = [ordered]@{
                runId = 'alias-run'; reservationToken = 'b' * 32; repositoryRoot = $repository
                statePath = $statePath; runRoot = $runRoot; modLockPath = $lockPath
            }
            [IO.File]::WriteAllText((Join-Path $supporting 'state-merged.json'),
                ($archived | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
            $module = New-TerminalOwnerRecoveryModuleForTest -Owner $owner
            try {
                $recovered = & $module {
                    param($repo, $state)
                    Resolve-ModUpdateFinalizationStateFromOwner -Repository $repo -MissingStatePath $state
                } $repositoryAlias $stateAlias
                $recovered.runId | Should -BeExactly 'alias-run'
            }
            finally { Remove-Module $module -Force }
        }
    }

    # Scenario: Terminal-owner recovery sees case-only sibling repositories on a case-sensitive native filesystem.
    # Purpose: Keep distinct sibling state and run paths from resolving to the wrong terminal owner.
    if (-not $testVolumeIsCaseInsensitive) {
        It 'InterT129C_DoesNotRecoverTerminalOwnerFromACaseSensitiveSibling' {
            $parent = Join-Path $TestDrive 'terminal-owner-siblings'
            $repository = Join-Path $parent 'CaseRepository'
            $sibling = Join-Path $parent 'caseRepository'
            $runRoot = Join-Path $repository 'AI Auto Update/In Progress/CaseRun'
            $siblingRunRoot = Join-Path $sibling 'AI Auto Update/In Progress/CaseRun'
            $statePath = Join-Path $runRoot 'state.json'
            $siblingStatePath = Join-Path $siblingRunRoot 'state.json'
            $lockRoot = Join-Path $repository 'AI Auto Update/In Progress/.locks/mod'
            [void][IO.Directory]::CreateDirectory($lockRoot)
            [void][IO.Directory]::CreateDirectory($siblingRunRoot)
            $lockPath = Join-Path $lockRoot (('a' * 64) + '.lock')
            [IO.File]::WriteAllText($lockPath, '{}')
            $owner = [ordered]@{
                runId = 'sibling-run'; reservationToken = 'b' * 32; statePath = $siblingStatePath
                cleanup = [ordered]@{ runRoot = $siblingRunRoot; evidencePath = (Join-Path $sibling 'evidence') }
            }
            $module = New-TerminalOwnerRecoveryModuleForTest -Owner $owner
            try {
                { & $module {
                        param($repo, $state)
                        Resolve-ModUpdateFinalizationStateFromOwner -Repository $repo -MissingStatePath $state
                    } $repository $statePath } | Should -Throw '*exactly one terminal reservation owner*'
            }
            finally { Remove-Module $module -Force }
        }
    }

    Context 'Released finalization through the formal command entry' {
        BeforeAll {
            $originalReleasedPath = $env:PATH
            $releasedRepository = Join-Path $TestDrive 'released-finalization-entry'
            $releasedModRoot = Join-Path $releasedRepository 'Warhammer 40,000 DARKTIDE/mods/ExampleMod'
            $releasedQueueRoot = Join-Path $releasedRepository 'AI Auto Update'
            New-Item -ItemType Directory -Path $releasedModRoot, $releasedQueueRoot -Force | Out-Null
            [IO.File]::WriteAllText((Join-Path $releasedModRoot 'baseline.txt'), "baseline`n", [Text.UTF8Encoding]::new($false))
            & git -C $releasedRepository init --quiet --initial-branch=main
            & git -C $releasedRepository config user.name 'Fixture User'
            & git -C $releasedRepository config user.email 'fixture@example.invalid'
            & git -C $releasedRepository add --all
            & git -C $releasedRepository commit --quiet -m 'released finalization fixture'
            $LASTEXITCODE | Should -Be 0
            $releasedRemote = Join-Path $TestDrive 'released-finalization-remote.git'
            & git init --bare --quiet $releasedRemote
            & git -C $releasedRemote config maintenance.auto false
            if ($LASTEXITCODE -ne 0) { throw 'Failed to disable maintenance.auto for the released finalization remote fixture.' }
            & git -C $releasedRemote config gc.autoDetach false
            if ($LASTEXITCODE -ne 0) { throw 'Failed to disable gc.autoDetach for the released finalization remote fixture.' }
            & git -C $releasedRemote config receive.autogc false
            if ($LASTEXITCODE -ne 0) { throw 'Failed to disable receive.autogc for the released finalization remote fixture.' }
            & git -C $releasedRepository remote add origin $releasedRemote
            & git -C $releasedRepository push --quiet --set-upstream origin main
            $LASTEXITCODE | Should -Be 0

            $releasedArchivePath = Join-Path $releasedQueueRoot 'ExampleMod.zip'
            $archiveStream = [IO.File]::Open($releasedArchivePath, [IO.FileMode]::CreateNew)
            $archive = [IO.Compression.ZipArchive]::new($archiveStream, [IO.Compression.ZipArchiveMode]::Create, $false)
            try {
                $entry = $archive.CreateEntry('ExampleMod/baseline.txt')
                $entryStream = $entry.Open()
                try {
                    [byte[]]$entryBytes = [Text.UTF8Encoding]::new($false).GetBytes("updated`n")
                    $entryStream.Write($entryBytes, 0, $entryBytes.Length)
                }
                finally { $entryStream.Dispose() }
            }
            finally { $archive.Dispose(); $archiveStream.Dispose() }
            $releasedRequestPath = Join-Path $TestDrive 'released-finalization-source-request.json'
            [ordered]@{
                schemaVersion = 2; gameDomain = 'warhammer40kdarktide'; modId = 131; mainFileId = 131
                version = '1.0.0'; fileName = 'ExampleMod.zip'; pageUrl = 'https://www.nexusmods.com/warhammer40kdarktide/mods/131'
                pageVersion = '1.0.0'; pageUpdatedAt = '2026-01-02T00:00:00.0000000+00:00'; mainFileUploadedAtUtc = '2026-01-01T00:00:00.0000000+00:00'
            } | ConvertTo-Json | Set-Content -LiteralPath $releasedRequestPath -NoNewline
            $claim = & $runnerPath claim -RepositoryRoot $releasedRepository -ArchivePath $releasedArchivePath `
                -ModDirectory 'ExampleMod' -SourceRequestPath $releasedRequestPath `
                -SkillSourcePinPath $script:skillSourcePinPath -BaseRef HEAD -WorktreeParent $TestDrive -PassThru
            $claim.result | Should -BeExactly 'passed'
            $releasedStatePath = [string]$claim.statePath
            $releasedState = Get-Content -LiteralPath $releasedStatePath -Raw | ConvertFrom-TestJson -AsHashtable
            $fingerprintRelative = '.hash/examplemod.hash'
            $fingerprintPath = Join-Path ([string]$releasedState.worktreePath) $fingerprintRelative
            New-Item -ItemType Directory -Path (Split-Path -Parent $fingerprintPath) -Force | Out-Null
            @(
                "filename=$($releasedState.archive.filename)"
                "size_bytes=$($releasedState.archive.size)"
                "sha256=$($releasedState.archive.sha256)"
            ) -join "`n" | Set-Content -LiteralPath $fingerprintPath -NoNewline
            & git -C $releasedState.worktreePath add -- $fingerprintRelative
            & git -C $releasedState.worktreePath commit --quiet -m 'fixture reviewed F'
            $reviewedOid = (& git -C $releasedState.worktreePath rev-parse HEAD).Trim()
            $reviewedTree = (& git -C $releasedState.worktreePath rev-parse 'HEAD^{tree}').Trim()
            & git -C $releasedState.worktreePath push --quiet --set-upstream origin ([string]$releasedState.branch)
            & git -C $releasedRepository merge --quiet --no-ff ([string]$releasedState.branch) -m 'fixture merge'
            $mergeCommitOid = (& git -C $releasedRepository rev-parse HEAD).Trim()
            & git -C $releasedRepository push --quiet origin main
            & git --git-dir=$releasedRemote update-ref refs/pull/131/head $reviewedOid
            $LASTEXITCODE | Should -Be 0

            $releasedState.status = 'awaiting-user-merge'
            $releasedState.published = $true
            $releasedState.completedStages = @($releasedState.completedStages + @('validate', 'publish', 'review-snapshot') | Sort-Object -Unique)
            $releasedState.prUrl = 'https://example.invalid/pr/131'
            $releasedState.prNumber = 131
            $releasedState.reviewedOid = $reviewedOid
            $releasedState.evidenceChain.fOid = $reviewedOid
            $releasedState.evidenceChain.fTreeOid = $reviewedTree
            $releasedState.candidateGate = [ordered]@{ status = 'passed'; fOid = $reviewedOid }
            $releasedState.localReview = [ordered]@{ result = 'passed' }
            $releasedState.metadataPaths = @('README.md', $fingerprintRelative)
            [IO.File]::WriteAllText($releasedStatePath, ($releasedState | ConvertTo-Json -Depth 40), [Text.UTF8Encoding]::new($false))

            $fakeBin = Join-Path $TestDrive 'released-finalization-bin'
            New-Item -ItemType Directory -Path $fakeBin | Out-Null
            if ($IsWindows) {
                $fakeGhPath = Join-Path $fakeBin 'gh.exe'
                $fakeGhSourcePath = Join-Path $fakeBin 'FakeGh.cs'
                [IO.File]::WriteAllText($fakeGhSourcePath, @'
using System;
public static class S8ReleasedFinalizationFakeGh {
    public static int Main(string[] args) {
        Console.Out.Write(Environment.GetEnvironmentVariable("S8_TEST_GH_JSON"));
        return 0;
    }
}
'@, [Text.UTF8Encoding]::new($false))
                $frameworkRoot = Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319'
                if (-not [IO.File]::Exists((Join-Path $frameworkRoot 'csc.exe'))) {
                    $frameworkRoot = Join-Path $env:WINDIR 'Microsoft.NET/Framework/v4.0.30319'
                }
                & (Join-Path $frameworkRoot 'csc.exe') /nologo /target:exe "/out:$fakeGhPath" $fakeGhSourcePath
                $LASTEXITCODE | Should -Be 0
            }
            else {
                $fakeGhPath = Join-Path $fakeBin 'gh'
                [IO.File]::WriteAllText($fakeGhPath, @'
#!/bin/sh
printf '%s' "$S8_TEST_GH_JSON"
'@, [Text.UTF8Encoding]::new($false))
                & chmod 700 $fakeGhPath
            }
            $env:PATH = $fakeBin + [IO.Path]::PathSeparator + $env:PATH
            $env:S8_TEST_GH_JSON = ([ordered]@{
                    number = 131; url = [string]$releasedState.prUrl; state = 'MERGED'; isDraft = $false
                    mergedAt = '2026-11-15T00:00:00.0000000+00:00'; mergeCommit = [ordered]@{ oid = $mergeCommitOid }
                    headRefName = [string]$releasedState.branch; headRefOid = $reviewedOid; baseRefName = 'main'
                } | ConvertTo-Json -Depth 10 -Compress)
            $evidenceRoot = Join-Path (Join-Path $releasedRepository 'AI Auto Update/Finished/.evidence') ([string]$releasedState.runId)
        }

        AfterAll {
            $env:PATH = $originalReleasedPath
            Remove-Item Env:S8_TEST_GH_JSON -ErrorAction SilentlyContinue
        }

        # Scenario: normal formal finalization publishes terminal evidence and releases its owner, but the caller is interrupted before receiving the result.
        # Purpose: prove a second formal-entry call validates real owner, receipt, and final evidence and returns the identical result.
        It 'UnitT131_RecoversReleasedFinalizationBeforeTheFormalEntryAcquiresAWorker' {
            $captured = [ref]$null
            { & $runnerPath finalize-merge -RepositoryRoot $releasedRepository -StatePath $releasedStatePath -PassThru |
                    ForEach-Object {
                        $captured.Value = $_ | ConvertTo-Json -Depth 40 -Compress
                        throw 'injected interruption before formal-entry result delivery'
                    } } | Should -Throw '*injected interruption before formal-entry result delivery*'
            $retry = & $runnerPath finalize-merge -RepositoryRoot $releasedRepository -StatePath $releasedStatePath -PassThru
            ($retry | ConvertTo-Json -Depth 40 -Compress) | Should -BeExactly $captured.Value
            $releasedOwner = Get-Content -LiteralPath $releasedState.modLockPath -Raw | ConvertFrom-TestJson -AsHashtable
            $releasedOwner.state | Should -BeExactly 'released'
            Test-Path -LiteralPath $releasedOwner.releaseReceiptPath -PathType Leaf | Should -BeTrue
            Test-Path -LiteralPath (Join-Path $evidenceRoot 'archive-manifest.json') -PathType Leaf | Should -BeTrue
            Test-Path -LiteralPath ([string]$releasedState.runRoot) | Should -BeFalse
            Test-Path -LiteralPath (Split-Path -Parent ([string]$releasedState.claimPath)) | Should -BeFalse
            Test-Path -LiteralPath $releasedStatePath | Should -BeFalse
        }

        # Scenario: terminal release receipt bytes no longer match the immutable receipt contract.
        # Purpose: prove the formal finalization entry fails closed, then remains idempotent after exact byte restoration.
        It 'InterT134_RejectsTamperedTerminalReceiptAtReleasedFinalizationEntry' {
            $released = & $runnerPath finalize-merge -RepositoryRoot $releasedRepository -StatePath $releasedStatePath -PassThru
            $released.result | Should -BeExactly 'passed'
            $releasedOwner = Get-Content -LiteralPath $releasedState.modLockPath -Raw | ConvertFrom-TestJson -AsHashtable
            $receiptPath = [string]$releasedOwner.releaseReceiptPath
            [byte[]]$receiptBytes = [IO.File]::ReadAllBytes($receiptPath)
            try {
                [byte[]]$tamperedReceiptBytes = [byte[]]::new($receiptBytes.Length + 1)
                [Array]::Copy($receiptBytes, $tamperedReceiptBytes, $receiptBytes.Length)
                $tamperedReceiptBytes[$tamperedReceiptBytes.Length - 1] = 0x20
                [IO.File]::WriteAllBytes($receiptPath, $tamperedReceiptBytes)
                { & $runnerPath finalize-merge -RepositoryRoot $releasedRepository -StatePath $releasedStatePath -PassThru } |
                    Should -Throw '*terminal receipt belongs to another owner token or tuple*'
            }
            finally { [IO.File]::WriteAllBytes($receiptPath, $receiptBytes) }

            $restored = & $runnerPath finalize-merge -RepositoryRoot $releasedRepository -StatePath $releasedStatePath -PassThru
            ($restored | ConvertTo-Json -Depth 40 -Compress) | Should -BeExactly ($released | ConvertTo-Json -Depth 40 -Compress)
        }

        # Scenario: the persisted released owner names a different cleanup run after terminal release.
        # Purpose: prove the formal finalization entry validates the persisted owner tuple before returning its result.
        It 'InterT135_RejectsTamperedReleasedOwnerTupleAtFinalizationEntry' {
            $released = & $runnerPath finalize-merge -RepositoryRoot $releasedRepository -StatePath $releasedStatePath -PassThru
            $released.result | Should -BeExactly 'passed'
            $ownerPath = [string]$releasedState.modLockPath
            [byte[]]$ownerBytes = [IO.File]::ReadAllBytes($ownerPath)
            try {
                $tamperedOwner = Get-Content -LiteralPath $ownerPath -Raw | ConvertFrom-TestJson -AsHashtable
                $tamperedOwner.cleanup.runId = 'tampered-run'
                [IO.File]::WriteAllText($ownerPath, ($tamperedOwner | ConvertTo-Json -Depth 40), [Text.UTF8Encoding]::new($false))
                { & $runnerPath finalize-merge -RepositoryRoot $releasedRepository -StatePath $releasedStatePath -PassThru } |
                    Should -Throw '*evidence path differs from its deterministic archive path*'
            }
            finally { [IO.File]::WriteAllBytes($ownerPath, $ownerBytes) }

            $restored = & $runnerPath finalize-merge -RepositoryRoot $releasedRepository -StatePath $releasedStatePath -PassThru
            ($restored | ConvertTo-Json -Depth 40 -Compress) | Should -BeExactly ($released | ConvertTo-Json -Depth 40 -Compress)
        }

        # Scenario: an artifact archived under final evidence no longer matches its manifest tuple.
        # Purpose: prove the formal finalization entry revalidates final evidence before returning a released result.
        It 'InterT136_RejectsTamperedFinalEvidenceArtifactAtFinalizationEntry' {
            $released = & $runnerPath finalize-merge -RepositoryRoot $releasedRepository -StatePath $releasedStatePath -PassThru
            $released.result | Should -BeExactly 'passed'
            $artifactPath = Join-Path $evidenceRoot 'artifacts/merge-finalization.json'
            [byte[]]$artifactBytes = [IO.File]::ReadAllBytes($artifactPath)
            try {
                [byte[]]$tamperedArtifactBytes = [byte[]]::new($artifactBytes.Length + 1)
                [Array]::Copy($artifactBytes, $tamperedArtifactBytes, $artifactBytes.Length)
                $tamperedArtifactBytes[$tamperedArtifactBytes.Length - 1] = 0x20
                [IO.File]::WriteAllBytes($artifactPath, $tamperedArtifactBytes)
                { & $runnerPath finalize-merge -RepositoryRoot $releasedRepository -StatePath $releasedStatePath -PassThru } |
                    Should -Throw '*Immutable file tuple mismatch:*merge-finalization.json*'
            }
            finally { [IO.File]::WriteAllBytes($artifactPath, $artifactBytes) }

            $restored = & $runnerPath finalize-merge -RepositoryRoot $releasedRepository -StatePath $releasedStatePath -PassThru
            ($restored | ConvertTo-Json -Depth 40 -Compress) | Should -BeExactly ($released | ConvertTo-Json -Depth 40 -Compress)
        }

        # Scenario: the released reservation is presented with a different caller token.
        # Purpose: keep released recovery owner-bound at the same formal command entry.
        It 'InterT132_RejectsForeignReservationTokenAtReleasedFinalizationEntry' {
            $released = & $runnerPath finalize-merge -RepositoryRoot $releasedRepository -StatePath $releasedStatePath -PassThru
            $released.result | Should -BeExactly 'passed'
            $archivedStatePath = Join-Path $evidenceRoot 'supporting/state-merged.json'
            $foreign = Get-Content -LiteralPath $archivedStatePath -Raw | ConvertFrom-TestJson -AsHashtable
            $foreign.reservationToken = 'f' * 32
            $foreign.workflowSourcePinPath = Join-Path $evidenceRoot 'review-artifacts/skill-source-pin.json'
            $foreign['_resolvedFromTerminalOwner'] = $true
            $foreign['_terminalEvidencePath'] = $evidenceRoot
            New-Item -ItemType Directory -Path ([string]$releasedState.runRoot) -Force | Out-Null
            [IO.File]::WriteAllText($releasedStatePath, ($foreign | ConvertTo-Json -Depth 40), [Text.UTF8Encoding]::new($false))
            try {
                { & $runnerPath finalize-merge -RepositoryRoot $releasedRepository -StatePath $releasedStatePath -PassThru } |
                    Should -Throw '*another owner token*'
            }
            finally {
                if (Test-Path -LiteralPath ([string]$releasedState.runRoot)) {
                    [IO.Directory]::Delete([string]$releasedState.runRoot, $true)
                }
            }
        }

        # Scenario: a non-finalization stage is invoked after the reservation has reached its terminal released state.
        # Purpose: prove released-owner tolerance is exclusive to formal finalization recovery.
        It 'InterT133_RejectsReleasedReservationAtNonFinalizationStageEntry' {
            $released = & $runnerPath finalize-merge -RepositoryRoot $releasedRepository -StatePath $releasedStatePath -PassThru
            $released.result | Should -BeExactly 'passed'
            { & $runnerPath verify-source -RepositoryRoot $releasedRepository -StatePath $releasedStatePath -PassThru } |
                Should -Throw '*State file does not exist*'
        }
    }

    # Scenario: A stage spends controlled monotonic-clock intervals on source stability, coordination, and active work.
    # Purpose: Keep audited wall time equal to active plus classified waits without mixing stability and lock contention.
    It 'UnitT115_SeparatesActiveStabilityAndCoordinationTiming' {
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $allFunctions = $ast.FindAll({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst]
        }, $true)
        $functionTexts = foreach ($name in @(
            'Get-UtcTimestamp', 'Start-Stage', 'Add-StageWait', 'Get-StageTimingBreakdown', 'Enter-SharedCoordinationLock'
        )) {
            $functionAst = @($allFunctions | Where-Object Name -eq $name)[0]
            $functionAst | Should -Not -BeNullOrEmpty
            $functionAst.Extent.Text
        }
        $coordinationStub = @'
function Update-ActiveReservationHeartbeat {}
function Write-PortableObservation { param($Event, $Detail) }
function Start-SharedCoordinationAcquisitionAttempt {
    param($RepositoryRoot, $ResourceKey, $RunId, $ReceiptRoot)
    [ordered]@{ path = 'attempt.json'; attemptToken = ('1' * 32); resourceKey = $ResourceKey; runId = $RunId }
}
function Complete-SharedCoordinationAcquisitionAttempt { param($Attempt) }
function Enter-SharedCoordinationLease {
    param($RepositoryRoot, $ResourceKey, $RunId, $AttemptToken, $ReceiptRoot, $WaitHeartbeatAction, $TimeoutSeconds)
    [ordered]@{ waitingMilliseconds = [int64]25 }
}
'@
        $module = New-Module -ScriptBlock ([scriptblock]::Create((@($coordinationStub) + $functionTexts -join "`n")))
        try {
            $clockValue = [Runtime.CompilerServices.StrongBox[long]]::new(1000)
            $clock = { [int64]$clockValue.Value }.GetNewClosure()
            $context = & $module { param($clock) Start-Stage -Name 'claim' -MonotonicClock $clock } $clock
            $clockValue.Value = [int64]1100
            & $module { param($context) Add-StageWait -Context $context -Reason 'stability-observation' -Milliseconds 75 } $context
            $clockValue.Value = [int64]1150
            $lease = & $module {
                Enter-SharedCoordinationLock -Repository 'C:\timing-test' -ResourceKey 'source-acquisition' -ActualRunId 'timing-test'
            }
            $lease.waitingMilliseconds | Should -Be 25
            $clockValue.Value = [int64]1200
            $timing = & $module { param($context) Get-StageTimingBreakdown -Context $context } $context

            $timing.wallClockMilliseconds | Should -Be 200
            $timing.activeMilliseconds | Should -Be 100
            $timing.waitingMilliseconds | Should -Be 100
            $timing.stabilityObservationMilliseconds | Should -Be 75
            $timing.coordinationWaitMilliseconds | Should -Be 25
            ([int64]$timing.activeMilliseconds + [int64]$timing.waitingMilliseconds) |
                Should -Be ([int64]$timing.wallClockMilliseconds)
        }
        finally {
            Remove-Module $module -Force
        }
    }

    # Scenario: the production wrapper loses the primitive's return after the held owner was published.
    # Purpose: Its persisted pending attempt token must make retry byte-idempotent, while a later independent call gets a fresh token and contends.
    It 'InterT394_PersistsProductionAttemptTokenAcrossPublishedBeforeReturnRetry' {
        $coordinationPath = Join-Path $skillRoot 'scripts/SharedCoordinationLock.psm1'
        $pathSafetyPath = Join-Path $skillRoot 'scripts/PathSafety.psm1'
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $wrapper = $ast.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq 'Enter-SharedCoordinationLock'
        }, $true)
        $module = New-Module -ArgumentList $wrapper.Extent.Text, $coordinationPath -ScriptBlock {
            param($source, $coordinationModulePath)
            Import-Module $coordinationModulePath -Force
            $script:activeStageContext = $null
            $script:activeSharedCoordinationLease = $null
            function Update-ActiveReservationHeartbeat {}
            function Add-StageWait { param($Context,$Reason,$Milliseconds) }
            . ([scriptblock]::Create($source))
        }
        $coordinationModuleObject = & $module { Get-Module SharedCoordinationLock | Select-Object -First 1 }
        $repository = Join-Path $TestDrive 'production-attempt-token-retry'
        $receiptRoot = Join-Path $repository 'attempt-receipts'
        New-Item -ItemType Directory -Path $repository -Force | Out-Null
        $lease = $null
        try {
            & $coordinationModuleObject {
                $script:CoordinationFaultInjectionHook = {
                    param($point)
                    if ($point -ceq 'acquire-published-before-evidence-verification') { throw 'injected production acquire interruption' }
                }
            }
            { & $module {
                    param($repositoryPath,$receiptPath)
                    Enter-SharedCoordinationLock -Repository $repositoryPath -ResourceKey 'git-coordination' `
                        -ActualRunId 'production-retry' -ReceiptRoot $receiptPath -TimeoutSeconds 2
                } $repository $receiptRoot } | Should -Throw '*injected production acquire interruption*'
            $ownerPath = Join-Path $repository 'AI Auto Update/In Progress/.locks/git-coordination.lock'
            [byte[]]$ownerBytes = [IO.File]::ReadAllBytes($ownerPath)
            & $coordinationModuleObject { $script:CoordinationFaultInjectionHook = $null }
            $lease = & $module {
                param($repositoryPath,$receiptPath)
                Enter-SharedCoordinationLock -Repository $repositoryPath -ResourceKey 'git-coordination' `
                    -ActualRunId 'production-retry' -ReceiptRoot $receiptPath -TimeoutSeconds 2
            } $repository $receiptRoot
            [Convert]::ToHexString([IO.File]::ReadAllBytes($ownerPath)) |
                Should -BeExactly ([Convert]::ToHexString($ownerBytes))
            { & $module {
                    param($repositoryPath,$receiptPath)
                    Enter-SharedCoordinationLock -Repository $repositoryPath -ResourceKey 'git-coordination' `
                        -ActualRunId 'production-retry' -ReceiptRoot $receiptPath -TimeoutSeconds 1
                } $repository $receiptRoot } | Should -Throw '*Timed out*'
        }
        finally {
            & $coordinationModuleObject { $script:CoordinationFaultInjectionHook = $null }
            if ($lease) {
                $null = & $coordinationModuleObject {
                    param($value)
                    Exit-SharedCoordinationLease -Lease $value
                } $lease
            }
            Remove-Module $module -Force
            Import-Module $pathSafetyPath -Force
        }
    }

    # Scenario: A supplied ZIP contains line-ending variants, whitespace-sensitive Lua, or a hostile path.
    # Purpose: Require archive containment checks and byte-preserving extraction without trim, formatter, or cross-line replacement behavior.
    It 'UnitT120_ImplementsContainedBytePreservingArchiveExtraction' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw

        $archive = Get-Content -LiteralPath (Join-Path $skillRoot 'scripts/DesktopArchive.ps1') -Raw
        $runner | Should -Match 'Open-DesktopArchive'
        $runner | Should -Match 'GetFullPath'
        $runner | Should -Match 'StartsWith'
        ($archive -match 'ZipArchive') | Should -BeTrue
        ($archive -match 'ExternalAttributes') | Should -BeTrue
        ($archive -match 'CreateNew') | Should -BeTrue
        ($archive -match 'ExpectedSha256') | Should -BeTrue
        $runner | Should -Match 'function Get-FileSha256'
        $runner | Should -Match 'Copy-StreamWithHeartbeat'
        $runner | Should -Match 'Source archive must be a regular file, not a reparse point'
        $runner | Should -Match 'Claimed archive must be a regular file, not a reparse point'
        ($archive -match '\$Reader\.archive\.Entries\[\$i\]\.Open\(\)') | Should -BeTrue
        $runner | Should -Not -Match '\$input\s*='
        $runner | Should -Not -Match '(?i)Invoke-Expression|\biex\b'
        ($runner + $archive) | Should -Not -Match '(?i)(Get-Content|ReadAllText|ReadAllBytes)[^\r\n]*Trim(?:End)?\(|-replace\s+[''\"]\\s'
    }

    # Scenario: Direct localization fields or dynamic lookups need approved Traditional Chinese maintenance.
    # Purpose: Keep semantic selection outside the script and permit only explicit byte-span replacements over an immutable indexed base.
    It 'UnitT130_AppliesOnlyApprovedLocalizationByteSpans' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw
        $validator = Get-Content -LiteralPath $validatorPath -Raw

        $runner | Should -Match 'replacementBase64'
        $runner | Should -Match 'startByte'
        $runner | Should -Match 'oldSha256'
        $runner | Should -Match 'indexedSha256'
        $runner | Should -Match 'Get-LuaLocalizationDocument -Bytes \$mergedBytes'
        $validator | Should -Match 'approvedSpans'
        $validator | Should -Match 'outside approved localization spans'
        $validator | Should -Match 'Get-LuaLocalizationDocument -Bytes \$merged'
        $validator | Should -Not -Match 'ModUpdate\.Automation\.psm1'
    }

    # Scenario: An approved Schema 14 insertion places zh-tw after a Lua table field whose separator is missing.
    # Purpose: Reject a merged localization artifact that would otherwise be recorded as passed despite invalid table syntax.
    It 'UnitT132_RejectsMissingSeparatorBeforeLocalizationField' {
        $scannerPath = Join-Path (Join-Path $skillRoot 'scripts') 'LuaLocalizationScanner.psm1'
        Import-Module $scannerPath -Force
        $invalid = @'
local loc = {
    mechsword = {
        en = Localize("loc_weapon_family_powersword_p3_m1")
        ["zh-tw"] = Localize("loc_weapon_family_powersword_p3_m1"),
    },
}
return loc
'@
        $valid = $invalid.Replace('p3_m1")' + "`n" + '        ["zh-tw"]', 'p3_m1"),' + "`n" + '        ["zh-tw"]')

        { Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($invalid)) -SourceId 'invalid-separator' } |
            Should -Throw '*separator*'
        $document = Get-LuaLocalizationDocument -Bytes ([Text.Encoding]::UTF8.GetBytes($valid)) -SourceId 'valid-separator'
        @($document.units).Count | Should -Be 1
        $document.units[0].zhTwExpression.raw | Should -Be 'Localize("loc_weapon_family_powersword_p3_m1")'
    }

    # Scenario: A Schema 14 MOD has no active localization and the caller omits a localization plan.
    # Purpose: Keep the default none-mode path array-shaped under StrictMode so an empty removed-path set can complete normally.
    It 'UnitT135_CompletesSchema14LocalizationWithoutAPlan' {
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $functionAst = $ast.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Invoke-Localization'
        }, $true)
        $functionAst | Should -Not -BeNullOrEmpty
        $stubs = @'
Set-StrictMode -Version Latest
$script:LocalizationPlanPath = $null
function Get-CompletedStageResult { param($State, $Name) $null }
function Start-Stage { param($Name) [ordered]@{ name = $Name } }
function Assert-LockOwner { param($State) }
function Assert-NoReparseTree { param($Path, $Root, $Label) $Path }
function Assert-NoReparsePath { param($Path, $Root, $Label) $Path }
function Read-FileBytesWithHeartbeat { param($Path) [IO.File]::ReadAllBytes($Path) }
function Write-AtomicJson { param($Path, $Value) }
function Get-FileSha256 { param($Path) 'a' * 64 }
function Get-Sha256Bytes { param($Bytes) 'b' * 64 }
function Complete-Stage {
    param($State, $Context, $ArtifactSha256, $Data)
    [pscustomobject]@{ result = 'passed'; status = $State.status; data = $Data }
}
'@
        Import-Module (Join-Path $skillRoot 'scripts/PathSafety.psm1') -Force
        $module = New-Module -ScriptBlock ([scriptblock]::Create($stubs + "`n" + $functionAst.Extent.Text))
        try {
            $installRoot = Join-Path $TestDrive 'schema14-none-install'
            New-Item -ItemType Directory -Path $installRoot -Force | Out-Null
            $state = [ordered]@{
                schemaVersion = 14
                installRoot = $installRoot
                rawInstallManifest = [ordered]@{ sha256 = 'c' * 64 }
                metadataPaths = @('README.md', '.hash/example.hash')
                artifactsRoot = Join-Path $TestDrive 'schema14-none-artifacts'
                modRelativePath = 'Warhammer 40,000 DARKTIDE/mods/ExampleMod'
                worktreePath = $TestDrive
                evidenceChain = [ordered]@{ c0Oid = '1' * 40 }
            }

            $result = & $module { param($value) Invoke-Localization -State $value } $state

            $result.result | Should -Be 'passed'
            $result.data.mode | Should -Be 'none'
            $result.data.fileCount | Should -Be 0
            $state.status | Should -Be 'localized'
            @($state.localizationRemovedPaths).Count | Should -Be 0
            @($state.evidenceTargetPaths).Count | Should -Be 0
        }
        finally {
            Remove-Module $module -Force
        }
    }

    # Scenario: A Schema 14 MOD descriptor mentions mod_localization only inside Lua comments and quoted strings.
    # Purpose: Preserve no-plan mode=none compatibility when executable descriptor fields do not register localization.
    It 'UnitT136_IgnoresNonCodeSchema14LocalizationMentions' {
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $functionAst = $ast.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Invoke-Localization'
        }, $true)
        $functionAst | Should -Not -BeNullOrEmpty
        $stubs = @'
Set-StrictMode -Version Latest
$script:LocalizationPlanPath = $null
function Get-CompletedStageResult { param($State, $Name) $null }
function Start-Stage { param($Name) [ordered]@{ name = $Name } }
function Assert-LockOwner { param($State) }
function Assert-NoReparseTree { param($Path, $Root, $Label) $Path }
function Assert-NoReparsePath { param($Path, $Root, $Label) $Path }
function Read-FileBytesWithHeartbeat { param($Path) [IO.File]::ReadAllBytes($Path) }
function Write-AtomicJson { param($Path, $Value) }
function Get-FileSha256 { param($Path) 'a' * 64 }
function Get-Sha256Bytes { param($Bytes) 'b' * 64 }
function Complete-Stage {
    param($State, $Context, $ArtifactSha256, $Data)
    [pscustomobject]@{ result = 'passed'; status = $State.status; stage = 'localization'; data = $Data }
}
function Suspend-Stage {
    param($State, $Context, $Result, $ArtifactSha256, $OutputStage, $Data)
    [pscustomobject]@{ result = $Result; status = $State.status; stage = $OutputStage; data = $Data }
}
'@
        Import-Module (Join-Path (Join-Path $skillRoot 'scripts') 'LuaLocalizationScanner.psm1') -Force
        Import-Module (Join-Path $skillRoot 'scripts/PathSafety.psm1') -Force
        $module = New-Module -ScriptBlock ([scriptblock]::Create($stubs + "`n" + $functionAst.Extent.Text))
        try {
            $installRoot = Join-Path $TestDrive 'schema14-non-code-localization'
            New-Item -ItemType Directory -Path $installRoot -Force | Out-Null
            [IO.File]::WriteAllText(
                (Join-Path $installRoot 'ExampleMod.mod'),
                "-- mod_localization = `"comment-only`"`nlocal note = `"mod_localization = 'string-only'`"`nreturn { enabled = true }",
                [Text.UTF8Encoding]::new($false)
            )
            $state = [ordered]@{
                schemaVersion = 14
                installRoot = $installRoot
                worktreePath = $TestDrive
                rawInstallManifest = [ordered]@{ sha256 = 'c' * 64 }
                metadataPaths = @('README.md', '.hash/example.hash')
                artifactsRoot = Join-Path $TestDrive 'schema14-non-code-artifacts'
                modRelativePath = 'Warhammer 40,000 DARKTIDE/mods/ExampleMod'
                evidenceChain = [ordered]@{ c0Oid = '1' * 40 }
            }

            $result = & $module { param($value) Invoke-Localization -State $value } $state

            $result.result | Should -Be 'passed'
            $result.data.mode | Should -Be 'none'
            $state.status | Should -Be 'localized'
        }
        finally {
            Remove-Module $module -Force
        }
    }

    # Scenario: A Schema 14 MOD descriptor registers mod_localization, first suspends without a plan, then resumes with an explicit mode=none plan.
    # Purpose: Detect equivalent Lua table fields and clear the resolved localization-plan waiting reason after the same state resumes successfully.
    It 'UnitT137_SuspendsAndResumesSchema14LocalizationWithAnExplicitPlan' {
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $functionAst = $ast.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Invoke-Localization'
        }, $true)
        $functionAst | Should -Not -BeNullOrEmpty
        $stubs = @'
Set-StrictMode -Version Latest
$script:LocalizationPlanPath = $null
function Get-CompletedStageResult { param($State, $Name) $null }
function Start-Stage { param($Name) [ordered]@{ name = $Name } }
function Assert-LockOwner { param($State) }
function Assert-NoReparseTree { param($Path, $Root, $Label) $Path }
function Assert-NoReparsePath { param($Path, $Root, $Label) $Path }
function Read-FileBytesWithHeartbeat { param($Path) [IO.File]::ReadAllBytes($Path) }
function Write-AtomicJson { param($Path, $Value) }
function Get-FileSha256 { param($Path) 'a' * 64 }
function Get-Sha256Bytes { param($Bytes) 'b' * 64 }
function Complete-Stage {
    param($State, $Context, $ArtifactSha256, $Data)
    [pscustomobject]@{ result = 'passed'; status = $State.status; stage = 'localization'; data = $Data }
}
function Suspend-Stage {
    param($State, $Context, $Result, $ArtifactSha256, $OutputStage, $Data)
    [pscustomobject]@{ result = $Result; status = $State.status; stage = $OutputStage; data = $Data }
}
'@
        Import-Module (Join-Path (Join-Path $skillRoot 'scripts') 'LuaLocalizationScanner.psm1') -Force
        Import-Module (Join-Path $skillRoot 'scripts/PathSafety.psm1') -Force
        $module = New-Module -ScriptBlock ([scriptblock]::Create($stubs + "`n" + $functionAst.Extent.Text))
        try {
            $planPath = Join-Path $TestDrive 'schema14-explicit-none-plan.json'
            [ordered]@{ schemaVersion = 1; mode = 'none'; files = @(); removedPaths = @() } |
                ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $planPath -NoNewline
            $descriptors = @(
                'return { run = function() new_mod("ExampleMod", { mod_localization = "ExampleMod/ExampleMod_localization" }) end }',
                "return { run = function() new_mod(`"ExampleMod`", { mod_localization`n=`n`"ExampleMod/ExampleMod_localization`" }) end }",
                'return { run = function() new_mod("ExampleMod", { ["mod_localization"] = "ExampleMod/ExampleMod_localization" }) end }'
            )
            for ($index = 0; $index -lt $descriptors.Count; $index++) {
                $installRoot = Join-Path $TestDrive "schema14-registered-localization-$index"
                New-Item -ItemType Directory -Path $installRoot -Force | Out-Null
                [IO.File]::WriteAllText(
                    (Join-Path $installRoot 'ExampleMod.mod'),
                    $descriptors[$index],
                    [Text.UTF8Encoding]::new($false)
                )
                $state = [ordered]@{
                    schemaVersion = 14
                    installRoot = $installRoot
                    worktreePath = $TestDrive
                    rawInstallManifest = [ordered]@{ sha256 = 'c' * 64 }
                    metadataPaths = @('README.md', '.hash/example.hash')
                    artifactsRoot = Join-Path $TestDrive "schema14-registered-artifacts-$index"
                    modRelativePath = 'Warhammer 40,000 DARKTIDE/mods/ExampleMod'
                    evidenceChain = [ordered]@{ c0Oid = '1' * 40 }
                }

                & $module { $script:LocalizationPlanPath = $null }
                $result = & $module { param($value) Invoke-Localization -State $value } $state

                $result.result | Should -Be 'waiting-input'
                $result.stage | Should -Be 'localization-plan'
                $result.data.code | Should -Be 'localization_plan_required'
                @($result.data.registeredModFiles) | Should -Be @('ExampleMod.mod')
                $state.status | Should -Be 'waiting-input'
                $state.waitingReason.code | Should -Be 'localization_plan_required'
                $state.Contains('localizationMode') | Should -BeFalse

                & $module { param($path) $script:LocalizationPlanPath = $path } $planPath
                $resumed = & $module { param($value) Invoke-Localization -State $value } $state

                $resumed.result | Should -Be 'passed'
                $state.status | Should -Be 'localized'
                $state.waitingReason | Should -BeNullOrEmpty
            }
        }
        finally {
            Remove-Module $module -Force
        }
    }

    # Scenario: Evidence is built for localization and non-localization runs, including a repair after publication.
    # Purpose: Preserve C0/C1/C2/C3/F identities, parent-tree invariants, normal Git index rules, and append-only history.
    It 'UnitT140_EnforcesLayeredGitEvidenceAndAppendOnlyPublication' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw
        $validator = Get-Content -LiteralPath $validatorPath -Raw

        foreach ($checkpoint in @('c0Oid', 'c1Oid', 'c2Oid', 'c3Oid', 'fOid')) {
            $runner | Should -Match $checkpoint
            $validator | Should -Match $checkpoint
        }
        $runner | Should -Match 'core\.autocrlf=true'
        $runner | Should -Match 'function Assert-AppendOnlyPushArguments'
        $runner | Should -Match '\$pushArguments\s*=\s*@\('
        $runner | Should -Match '\$pushArguments\s*=\s*@\(''push'',\s*''--set-upstream'',\s*\$State\.remote,\s*\$State\.branch\)'
        $runner | Should -Match 'Assert-AppendOnlyPushArguments -Arguments \$pushArguments'
        $runner | Should -Match 'Invoke-Git[^\r\n]+-Arguments \$pushArguments'
        $runner | Should -Not -Match '\$forbiddenPushOptions\.Count'
        $runner | Should -Match 'append-only'
        $validator | Should -Match 'parent tree'
        $validator | Should -Match 'diff --check'

        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $guardAst = $ast.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Assert-AppendOnlyPushArguments'
        }, $true)
        $guardAst | Should -Not -BeNullOrEmpty
        $guardModule = New-Module -ScriptBlock ([scriptblock]::Create($guardAst.Extent.Text))
        try {
            { & $guardModule { Assert-AppendOnlyPushArguments -Arguments @('push', '--set-upstream', 'origin', 'codex/test') -Remote 'origin' -Branch 'codex/test' } } | Should -Not -Throw
            { & $guardModule { Assert-AppendOnlyPushArguments -Arguments @('push', '--force', 'origin', 'codex/test') -Remote 'origin' -Branch 'codex/test' } } | Should -Throw
            { & $guardModule { Assert-AppendOnlyPushArguments -Arguments @('push', '--set-upstream', '--force', 'codex/test') -Remote '--force' -Branch 'codex/test' } } | Should -Throw
        }
        finally {
            Remove-Module $guardModule -Force
        }
    }

    # Scenario: The installed MOD tree is swapped for a junction after localization but before C1/C2/C3 or Candidate validation.
    # Purpose: Recheck the complete physical MOD tree at both boundaries so Git staging, merged localization writes, and Gate reads cannot escape the worktree.
    It 'UnitT145_RechecksThePhysicalInstallTreeBeforeCommitsAndCandidateReads' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw
        $validator = Get-Content -LiteralPath $validatorPath -Raw

        $runner | Should -Match 'function Assert-NoReparseTree'
        $runner | Should -Match '(?s)function Invoke-BuildCommits.*?Assert-NoReparseTree -Path \(\[string\]\$State\.installRoot\) -Root \$worktree -Label ''Installed MOD tree before evidence commits''.*?Write-ByteFile -Path \$destination'
        $runner | Should -Match '(?s)\$destination = Assert-ContainedPath.*?Assert-NoReparsePath -Path \$destination -Root \$worktree -Label ''Merged localization target''.*?Write-ByteFile -Path \$destination'
        $validator | Should -Match 'function Assert-NoReparseTree'
        $validator | Should -Match "Add-ValidationCheck -Name 'physical-install-tree'"
        $validator | Should -Match 'Assert-NoReparsePath -Path \$targetPath -Root \$worktree -Label ''Worktree localization target'''
    }

    # Scenario: The installed MOD root or its immutable workset staging is swapped for a junction before localization generation.
    # Purpose: Reject physical tree indirection before copying or enumerating localization input so outside-worktree bytes cannot become authorized upstream evidence.
    It 'UnitT146_RechecksPhysicalTreesBeforeLocalizationWorksetGeneration' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw

        $runner | Should -Match '(?s)function Invoke-LocalizationWorkset.*?Assert-NoReparseTree -Path \(\[string\]\$State\.installRoot\) -Root \(\[string\]\$State\.worktreePath\) -Label ''Installed MOD tree before localization workset staging''.*?Copy-DirectoryBytes -Source \(\[string\]\$State\.installRoot\) -Destination \$stagingModRoot'
        $runner | Should -Match '(?s)Copy-DirectoryBytes -Source \(\[string\]\$State\.installRoot\) -Destination \$stagingModRoot.*?Assert-NoReparseTree -Path \$stagingModRoot -Root \(\[string\]\$State\.runRoot\) -Label ''Localization workset staging tree''.*?& \$generator'
    }

    # Scenario: A staged Another Scoreboard tree yields a workset whose enemy registry file is rewritten beside the main localization file.
    # Purpose: The runner accepts only the allow-listed registry key before AI review or Apply, then re-binds it to its Apply receipt before C2/C3.
    It 'UnitT832R7_PublishesOnlyTheAllowListedRegistryAfterApply' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw

        $runner | Should -Match '(?s)function Invoke-LocalizationWorkset.*?\$generation = & \$generator @generationParameters.*?\$workset = Get-Content -LiteralPath \$worksetPath -Raw \| ConvertFrom-Json -AsHashtable\r?\n[^\r\n]*\r?\n\s*\$publishedRegistry = Get-LocalizationWorksetPublishedRegistry -State \$State -Workset \$workset -StagingModRoot \$stagingModRoot\r?\n\s*\$pending = '
        $runner | Should -Match '(?s)\$applied = & \$applier .*?\$publishedRegistry = Get-LocalizationWorksetPublishedRegistry -State \$State -Workset \$workset -StagingModRoot \$stagingModRoot -RequireApplyReceipt'
        $runner | Should -Match '(?s)Applied enemy registry output differs from its apply receipt.*?New-LocalizationWorksetFileRecord @mainRecordParameters'
        $runner | Should -Not -Match 'enemy_registry_publication_unsupported'
    }

    # Scenario: Someone adds a second MOD or file to the published localization registry allow-list.
    # Purpose: The allow-list is a named constant in both the runner and the independent Gate; growing it must fail CI until a Jira issue adds counter-examples.
    It 'UnitT868_PinsThePublishedRegistryAllowListToExactlyOneEntry' {
        $entries = foreach ($path in @($runnerPath, $validatorPath)) {
            $tokens = $null
            $parseErrors = $null
            $ast = [Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$parseErrors)
            @($parseErrors).Count | Should -Be 0
            $definitions = @($ast.FindAll({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq 'Get-PublishedLocalizationRegistryAllowList' }, $true))
            $definitions.Count | Should -Be 1 -Because $path
            $definitions[0].Extent.Text | Should -Match 'Jira issue plus counter-example tests'
            $module = New-Module -ScriptBlock ([scriptblock]::Create($definitions[0].Extent.Text))
            $list = @(& $module { Get-PublishedLocalizationRegistryAllowList })
            $list.Count | Should -Be 1 -Because "$path must allow exactly one published registry"
            ($list[0] | ConvertTo-Json -Compress)
        }
        $entries[0] | Should -BeExactly $entries[1]
        $entries[0] | Should -BeExactly '{"worksetKey":"enemyRegistry","modDirectory":"AnotherScoreboard","relativeToMod":"scripts/mods/AnotherScoreboard/AnotherScoreboard_enemies.lua"}'
        (Get-Content -LiteralPath $runnerPath -Raw) | Should -Match '\$allowList = @\(Get-PublishedLocalizationRegistryAllowList\)'
        (Get-Content -LiteralPath $validatorPath -Raw) | Should -Match '\$allowList = @\(Get-PublishedLocalizationRegistryAllowList\)'
    }

    # Scenario: A conditional assignment yields a one-element array literal, as the single-file Gate role list did.
    # Purpose: PowerShell unwraps a one-element array returned from an if statement into a scalar, so indexing it returns a character (Codex 4932630393).
    It 'UnitT868_KeepsConditionalRoleListsAsArrays' {
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($validatorPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $assignments = @($ast.FindAll({
            param($node)
            $node -is [Management.Automation.Language.AssignmentStatementAst] -and $node.Left.Extent.Text -ceq '$expectedRoles' -and $node.Extent.Text -cmatch 'hasRegistry'
        }, $true))
        $assignments.Count | Should -Be 1
        foreach ($case in @(@{ HasRegistry = $false; Roles = @('main') }, @{ HasRegistry = $true; Roles = @('main', 'enemy-registry') })) {
            $hasRegistry = $case.HasRegistry
            $expectedRoles = $null
            . ([scriptblock]::Create($assignments[0].Extent.Text))
            $expectedRoles.Count | Should -Be $case.Roles.Count -Because "hasRegistry=$hasRegistry"
            for ($index = 0; $index -lt $case.Roles.Count; $index++) {
                $expectedRoles[$index] | Should -BeExactly $case.Roles[$index] -Because "hasRegistry=$hasRegistry index=$index"
            }
        }
    }

    # Scenario: A generated workset carries an unknown NEW file key, a registry outside the allow-list or MOD, an OLD/NEW path mismatch, or no Apply receipt.
    # Purpose: Every published-file shape other than the exact Another Scoreboard registry fails closed.
    It 'UnitT868_RejectsEveryRegistryShapeOutsideTheAllowList' {
        $module = New-RunnerFunctionModuleForTest -Names @('Get-PublishedLocalizationRegistryAllowList', 'Get-LocalizationWorksetPublishedRegistry')
        $staging = Join-Path $TestDrive 'registry-shape/staging/AnotherScoreboard'
        $inner = 'scripts/mods/AnotherScoreboard'
        $state = @{ modRelativePath = 'mods/AnotherScoreboard' }
        $newShape = {
            @{
                old = @{
                    path = 'mods/AnotherScoreboard/scripts/mods/AnotherScoreboard/AnotherScoreboard_localization.lua'
                    enemyRegistry = @{ path = 'mods/AnotherScoreboard/scripts/mods/AnotherScoreboard/AnotherScoreboard_enemies.lua'; sha256 = 'c' * 64; size = 3 }
                }
                new = @{
                    root = $staging; path = (Join-Path $staging "$inner/AnotherScoreboard_localization.lua"); sha256 = 'd' * 64; size = 4; bom = $false; newline = 'lf'
                    coverage = @{}; coverageInputBase64 = ''; zhTwSurvival = @()
                    enemyRegistry = @{ path = (Join-Path $staging "$inner/AnotherScoreboard_enemies.lua"); sha256 = 'a' * 64; size = 1; bom = $false; newline = 'lf'; coverageInputBase64 = '' }
                }
                apply = @{ enemyRegistry = @{ inputSha256 = 'a' * 64; outputSha256 = 'b' * 64; outputSize = 2; edits = @() } }
            }
        }.GetNewClosure()
        $invoke = {
            param($Workset, [switch] $RequireApplyReceipt)
            & $module { param($s, $w, $root, $require) Get-LocalizationWorksetPublishedRegistry -State $s -Workset $w -StagingModRoot $root -RequireApplyReceipt:$require } $state $Workset $staging $RequireApplyReceipt.IsPresent
        }.GetNewClosure()

        $accepted = & $invoke (& $newShape) -RequireApplyReceipt
        $accepted.relativePath | Should -BeExactly 'mods/AnotherScoreboard/scripts/mods/AnotherScoreboard/AnotherScoreboard_enemies.lua'
        $accepted.applyReceipt.outputSha256 | Should -BeExactly ('b' * 64)
        $plain = & $newShape
        $plain.new.Remove('enemyRegistry'); $plain.old.Remove('enemyRegistry'); $plain.Remove('apply')
        & $invoke $plain -RequireApplyReceipt | Should -BeNullOrEmpty

        $unknown = & $newShape; $unknown.new.secondFile = @{ path = 'x' }
        { & $invoke $unknown } | Should -Throw '*unsupported_published_file: secondFile*'
        $outsideAllowList = & $newShape; $outsideAllowList.new.enemyRegistry.path = Join-Path $staging "$inner/Other_enemies.lua"
        { & $invoke $outsideAllowList } | Should -Throw '*enemy_registry_path_not_allowlisted*'
        $caseVariant = & $newShape; $caseVariant.new.enemyRegistry.path = Join-Path $staging 'scripts/mods/anotherscoreboard/AnotherScoreboard_enemies.lua'
        { & $invoke $caseVariant } | Should -Throw '*enemy_registry_path_not_allowlisted*'
        $outsideMod = & $newShape; $outsideMod.new.enemyRegistry.path = Join-Path $staging "../OtherMod/$inner/AnotherScoreboard_enemies.lua"
        { & $invoke $outsideMod } | Should -Throw '*enemy_registry_path_not_allowlisted*'
        $oldMismatch = & $newShape; $oldMismatch.old.enemyRegistry.path = 'mods/AnotherScoreboard/scripts/mods/Other/AnotherScoreboard_enemies.lua'
        { & $invoke $oldMismatch } | Should -Throw '*enemy_registry_publication_mismatch*'
        $extraRegistryField = & $newShape; $extraRegistryField.new.enemyRegistry.secondPath = 'x'
        { & $invoke $extraRegistryField } | Should -Throw '*enemy_registry_publication_mismatch*'
        $oldOnly = & $newShape; $oldOnly.new.Remove('enemyRegistry'); $oldOnly.Remove('apply')
        { & $invoke $oldOnly } | Should -Throw '*enemy_registry_publication_mismatch*'
        $applyOnly = & $newShape; $applyOnly.new.Remove('enemyRegistry'); $applyOnly.old.Remove('enemyRegistry')
        { & $invoke $applyOnly } | Should -Throw '*enemy_registry_publication_mismatch*'
        $missingApply = & $newShape; $missingApply.Remove('apply')
        (& $invoke $missingApply).relativePath | Should -Not -BeNullOrEmpty
        { & $invoke $missingApply -RequireApplyReceipt } | Should -Throw '*enemy_registry_apply_receipt_missing*'
        $staleApply = & $newShape; $staleApply.apply.enemyRegistry.inputSha256 = 'e' * 64
        { & $invoke $staleApply -RequireApplyReceipt } | Should -Throw '*enemy_registry_apply_receipt_missing*'
    }

    # Scenario: Apply reports success, but the staged registry is not the bytes its receipt recorded.
    # Purpose: The runner never freezes or publishes a staged registry that differs from apply.enemyRegistry.outputSha256.
    It 'UnitT868_RejectsAStagedRegistryThatDiffersFromItsApplyReceipt' {
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $names = @('Invoke-LocalizationWorkset', 'Get-PublishedLocalizationRegistryAllowList', 'Get-LocalizationWorksetPublishedRegistry', 'New-LocalizationWorksetFileRecord', 'Get-Sha256Bytes')
        $texts = foreach ($name in $names) {
            $ast.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq $name }, $true).Extent.Text
        }
        $harness = Join-Path $TestDrive 'staged-registry-harness'
        $run = Join-Path $harness 'run'
        $worktree = Join-Path $harness 'worktree'
        $modRelative = 'mods/AnotherScoreboard'
        $inner = 'scripts/mods/AnotherScoreboard'
        $staging = Join-Path $run 'staging/localization-workset-input/AnotherScoreboard'
        $install = Join-Path $worktree $modRelative
        $utf8 = [Text.UTF8Encoding]::new($false)
        $sha = { param([byte[]] $b) [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($b)).ToLowerInvariant() }
        $mainBytes = $utf8.GetBytes('return {}')
        $registryBytes = $utf8.GetBytes('return { specials = {} }')
        $registryOutput = $utf8.GetBytes('return { specials = { } }')
        foreach ($root in @($install, $staging)) {
            New-Item -ItemType Directory -Path (Join-Path $root $inner) -Force | Out-Null
            [IO.File]::WriteAllBytes((Join-Path $root "$inner/AnotherScoreboard_localization.lua"), $mainBytes)
            [IO.File]::WriteAllBytes((Join-Path $root "$inner/AnotherScoreboard_enemies.lua"), $registryBytes)
        }
        New-Item -ItemType Directory -Path (Join-Path $run 'review-artifacts') -Force | Out-Null
        $worksetPath = Join-Path $run 'review-artifacts/localization-workset.json'
        [ordered]@{
            old = [ordered]@{ path = "$modRelative/$inner/AnotherScoreboard_localization.lua"; enemyRegistry = [ordered]@{ path = "$modRelative/$inner/AnotherScoreboard_enemies.lua" } }
            new = [ordered]@{
                root = $staging; path = (Join-Path $staging "$inner/AnotherScoreboard_localization.lua"); sha256 = (& $sha $mainBytes); size = $mainBytes.Length
                enemyRegistry = [ordered]@{ path = (Join-Path $staging "$inner/AnotherScoreboard_enemies.lua"); sha256 = (& $sha $registryBytes); size = $registryBytes.Length; bom = $false; newline = 'lf'; coverageInputBase64 = '' }
            }
            units = @()
            apply = [ordered]@{
                inputSha256 = (& $sha $mainBytes); outputSha256 = (& $sha $mainBytes); outputSize = $mainBytes.Length; edits = @()
                enemyRegistry = [ordered]@{ inputSha256 = (& $sha $registryBytes); outputSha256 = (& $sha $registryOutput); outputSize = $registryOutput.Length; edits = @(@{ operation = 'REPLACE' }) }
            }
        } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $worksetPath -NoNewline
        # The stub Apply "passes" but leaves the staged registry at its input bytes.
        # SYP-738: the stubs report document-proof-v2 so the runner's coverage assertion lets them through.
        '[pscustomobject]@{ status = ''ready''; coverageAssurance = ''document-proof-v2'' }' |
            Set-Content -LiteralPath (Join-Path $harness 'New-LocalizationWorkset.ps1') -NoNewline
        '[pscustomobject]@{ result = ''passed''; coverageAssurance = ''document-proof-v2'' }' |
            Set-Content -LiteralPath (Join-Path $harness 'Apply-LocalizationWorkset.ps1') -NoNewline
        $stubs = @'
Set-StrictMode -Version Latest
# $script:PSBoundParameters is the module scriptblock's own (only -path), so no runner option is bound.
$LuaJitPath = $null; $LuaJitReceiptPath = $null; $GameSourceRoot = $null
function Get-CompletedStageResult { param($State, $Name) $null }
function Start-Stage { param($Name) @{} }
function Assert-LockOwner { param($State) }
function Assert-NoReparseTree { param($Path, $Root, $Label) }
function Assert-NoReparsePath { param($Path, $Root, $Label, [switch] $AllowMissing) [IO.Path]::GetFullPath($Path) }
function Assert-ContainedPath { param($Candidate, $Root, $Label) [IO.Path]::GetFullPath($Candidate) }
function Read-FileBytesWithHeartbeat { param($Path) [IO.File]::ReadAllBytes($Path) }
function Get-FileSha256 { param($Path) Get-Sha256Bytes -Bytes ([IO.File]::ReadAllBytes($Path)) }
function Update-ActiveReservationHeartbeat { param([switch] $Force) }
function Update-ActiveSharedCoordinationHeartbeat { param([switch] $Force) }
function Invoke-Git { throw 'Records must not be created from an unverified staged registry.' }
function Write-ByteFile { throw 'Artifacts must not be frozen from an unverified staged registry.' }
'@
        # The runner imports Assert-CoverageV2 from the workset contract module at load time.
        $stubs += "`nImport-Module -Name '" + (Join-Path $skillRoot 'scripts/LocalizationWorksetContract.psm1') + "' -ErrorAction Stop"
        $harnessScript = Join-Path $harness 'runner-functions.ps1'
        ($stubs + "`n" + ($texts -join "`n")) | Set-Content -LiteralPath $harnessScript
        $module = New-Module -ArgumentList $harnessScript -ScriptBlock { param($path) . $path }
        $state = [ordered]@{
            runRoot = $run; repoModDirectory = 'AnotherScoreboard'; installRoot = $install; worktreePath = $worktree
            modRelativePath = $modRelative; repositoryRoot = $harness; artifactsRoot = (Join-Path $run 'artifacts'); modSlug = 'anotherscoreboard'
            baseOid = '0' * 40
        }

        { & $module { param($s) Invoke-LocalizationWorkset -State $s } $state } | Should -Throw '*Applied enemy registry output differs from its apply receipt*'

        # The raw worktree registry must also be exactly the workset NEW input before Apply runs.
        [IO.File]::WriteAllBytes((Join-Path $staging "$inner/AnotherScoreboard_enemies.lua"), $registryOutput)
        [IO.File]::WriteAllBytes((Join-Path $install "$inner/AnotherScoreboard_enemies.lua"), $registryOutput)
        { & $module { param($s) Invoke-LocalizationWorkset -State $s } $state } | Should -Throw '*Raw worktree enemy registry differs from the workset NEW input*'
    }

    # Scenario: New or Apply reports legacy-no-document-proof (a workset whose four coverage fields were stripped and rehashed) or no coverageAssurance at all.
    # Purpose: SYP-738 - the runner fails closed at Assert-CoverageV2 before AI review (the paid translation step) or Apply; v2 results pass both call sites.
    It 'UnitT738_RunnerRefusesNonV2NewAndApplyResultsBeforeTranslation' {
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $names = @('Invoke-LocalizationWorkset', 'Get-PublishedLocalizationRegistryAllowList', 'Get-LocalizationWorksetPublishedRegistry', 'Get-Sha256Bytes')
        $texts = foreach ($name in $names) {
            $ast.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq $name }, $true).Extent.Text
        }
        $harness = Join-Path $TestDrive 'coverage-v2-harness'
        $run = Join-Path $harness 'run'
        $worktree = Join-Path $harness 'worktree'
        $modRelative = 'mods/Example'
        $inner = 'scripts/mods/Example'
        $staging = Join-Path $run 'staging/localization-workset-input/Example'
        $install = Join-Path $worktree $modRelative
        $mainBytes = [Text.UTF8Encoding]::new($false).GetBytes('return {}')
        $mainSha = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($mainBytes)).ToLowerInvariant()
        foreach ($root in @($install, $staging)) {
            New-Item -ItemType Directory -Path (Join-Path $root $inner) -Force | Out-Null
            [IO.File]::WriteAllBytes((Join-Path $root "$inner/Example_localization.lua"), $mainBytes)
        }
        New-Item -ItemType Directory -Path (Join-Path $run 'review-artifacts') -Force | Out-Null
        $worksetPath = Join-Path $run 'review-artifacts/localization-workset.json'
        $translationLog = Join-Path $harness 'translation-handoffs.log'
        $applyLog = Join-Path $harness 'apply-calls.log'
        $stubs = @'
Set-StrictMode -Version Latest
$LuaJitPath = $null; $LuaJitReceiptPath = $null; $GameSourceRoot = $null
function Get-CompletedStageResult { param($State, $Name) $null }
function Start-Stage { param($Name) @{} }
function Assert-LockOwner { param($State) }
function Assert-NoReparseTree { param($Path, $Root, $Label) }
function Assert-NoReparsePath { param($Path, $Root, $Label, [switch] $AllowMissing) [IO.Path]::GetFullPath($Path) }
function Assert-ContainedPath { param($Candidate, $Root, $Label) [IO.Path]::GetFullPath($Candidate) }
function Read-FileBytesWithHeartbeat { param($Path) [IO.File]::ReadAllBytes($Path) }
function Get-FileSha256 { param($Path) Get-Sha256Bytes -Bytes ([IO.File]::ReadAllBytes($Path)) }
function Update-ActiveReservationHeartbeat { param([switch] $Force) }
function Update-ActiveSharedCoordinationHeartbeat { param([switch] $Force) }
function Write-ByteFile { throw 'Artifacts must not be frozen in this harness.' }
function New-LocalizationWorksetFileRecord { throw 'reached localization records after a v2 Apply result' }
'@
        # Suspending for AI review is the hand-off to the paid translation step; it is stubbed and counted here.
        $stubs += "`nfunction Suspend-Stage { param(`$State, `$Context, `$Result, `$ArtifactSha256, `$OutputStage, `$Data) Add-Content -LiteralPath '$translationLog' -Value 'translation'; 'suspended-for-ai-review' }"
        $stubs += "`nImport-Module -Name '" + (Join-Path $skillRoot 'scripts/LocalizationWorksetContract.psm1') + "' -ErrorAction Stop"
        $harnessScript = Join-Path $harness 'runner-functions.ps1'
        ($stubs + "`n" + ($texts -join "`n")) | Set-Content -LiteralPath $harnessScript
        $module = New-Module -ArgumentList $harnessScript -ScriptBlock { param($path) . $path }
        $state = [ordered]@{
            runRoot = $run; repoModDirectory = 'Example'; installRoot = $install; worktreePath = $worktree
            modRelativePath = $modRelative; repositoryRoot = $harness; artifactsRoot = (Join-Path $run 'artifacts'); modSlug = 'example'
            baseOid = '0' * 40
        }
        $setCase = {
            param([AllowNull()][string] $NewAssurance, [AllowNull()][string] $ApplyAssurance, [switch] $Pending)
            foreach ($log in @($translationLog, $applyLog)) { if (Test-Path -LiteralPath $log) { Remove-Item -LiteralPath $log } }
            $newField = if ([string]::IsNullOrEmpty($NewAssurance)) { '' } else { "; coverageAssurance = '$NewAssurance'" }
            $applyField = if ([string]::IsNullOrEmpty($ApplyAssurance)) { '' } else { "; coverageAssurance = '$ApplyAssurance'" }
            "[pscustomobject]@{ status = 'ready'$newField }" | Set-Content -LiteralPath (Join-Path $harness 'New-LocalizationWorkset.ps1') -NoNewline
            ("Add-Content -LiteralPath '$applyLog' -Value 'apply'`n[pscustomobject]@{ result = 'passed'$applyField }") |
                Set-Content -LiteralPath (Join-Path $harness 'Apply-LocalizationWorkset.ps1') -NoNewline
            $units = @()
            if ($Pending) { $units = @([ordered]@{ unitId = 'u1'; action = 'AI_REQUIRED'; reviewStatus = 'pending'; suggestedZhTwExpression = $null }) }
            [ordered]@{
                old = [ordered]@{ path = "$modRelative/$inner/Example_localization.lua" }
                new = [ordered]@{ root = $staging; path = (Join-Path $staging "$inner/Example_localization.lua"); sha256 = $mainSha; size = $mainBytes.Length }
                units = $units; counts = [ordered]@{}; immutableContractSha256 = 'f' * 64
                apply = [ordered]@{ inputSha256 = $mainSha; outputSha256 = $mainSha; outputSize = $mainBytes.Length; edits = @() }
            } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $worksetPath -NoNewline
        }.GetNewClosure()
        $callCount = { param($log) if (Test-Path -LiteralPath $log) { @(Get-Content -LiteralPath $log).Count } else { 0 } }
        $invoke = { & $module { param($s) Invoke-LocalizationWorkset -State $s } $state }.GetNewClosure()

        # Counter-example at New-result consumption: legacy or missing assurance stops before any translation hand-off or Apply.
        foreach ($assurance in @('legacy-no-document-proof', '')) {
            & $setCase -NewAssurance $assurance -ApplyAssurance 'document-proof-v2' -Pending
            $expected = if ($assurance) { $assurance } else { 'missing' }
            { & $invoke } | Should -Throw "*Localization New result coverageAssurance is $expected, not document-proof-v2: regenerate the workset*"
            & $callCount $translationLog | Should -Be 0
            & $callCount $applyLog | Should -Be 0
        }
        # Positive: a v2 New result with pending units reaches the AI review hand-off exactly once.
        & $setCase -NewAssurance 'document-proof-v2' -ApplyAssurance 'document-proof-v2' -Pending
        & $invoke | Should -BeExactly 'suspended-for-ai-review'
        & $callCount $translationLog | Should -Be 1
        & $callCount $applyLog | Should -Be 0

        # Counter-example at Apply-result consumption: nothing after Apply runs for a legacy or missing assurance.
        foreach ($assurance in @('legacy-no-document-proof', '')) {
            & $setCase -NewAssurance 'document-proof-v2' -ApplyAssurance $assurance
            $expected = if ($assurance) { $assurance } else { 'missing' }
            { & $invoke } | Should -Throw "*Localization Apply result coverageAssurance is $expected, not document-proof-v2: regenerate the workset*"
            & $callCount $applyLog | Should -Be 1
            & $callCount $translationLog | Should -Be 0
        }
        # Positive: a v2 Apply result continues to the localization records.
        & $setCase -NewAssurance 'document-proof-v2' -ApplyAssurance 'document-proof-v2'
        { & $invoke } | Should -Throw '*reached localization records after a v2 Apply result*'
        & $callCount $applyLog | Should -Be 1
    }

    # Scenario: The runner and the Candidate Gate consume New, Apply and Receipt results.
    # Purpose: SYP-738 - one helper, Assert-CoverageV2, guards each consumed result, and the runner loads it from the workset contract module.
    It 'UnitT738_GuardsEveryConsumedNewApplyAndReceiptResultWithOneHelper' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw
        $gate = Get-Content -LiteralPath $validatorPath -Raw
        $contract = Get-Content -LiteralPath (Join-Path $skillRoot 'scripts/LocalizationWorksetContract.psm1') -Raw
        ([regex]::Matches($contract, '(?m)^function Assert-CoverageV2\b')).Count | Should -Be 1
        ([regex]::Matches($runner + $gate, '(?m)^\s*function Assert-CoverageV2\b')).Count | Should -Be 0
        $runner | Should -Match "Join-Path \`$PSScriptRoot 'LocalizationWorksetContract\.psm1'"
        $runner | Should -Match '(?s)\$generation = & \$generator @generationParameters.*?Assert-CoverageV2 -Result \$generation -Stage ''New''.*?\$pending = '
        $runner | Should -Match '(?s)\$applied = & \$applier [^\r\n]*\r?\n[^\r\n]*\r?\n\s*Assert-CoverageV2 -Result \$applied -Stage ''Apply'''
        $gate | Should -Match '(?s)\$receiptVerification = & \$receiptVerifier [^\r\n]*\r?\n[^\r\n]*\r?\n[^\r\n]*\r?\n\s*Assert-CoverageV2 -Result \$receiptVerification -Stage ''Receipt'''
        # Every invocation of New, Apply or Receipt in the runner and the Gate is one of the three guarded sites above.
        # (The runner's other $receiptVerifier is the Nexus source-receipt verifier, not the workset Receipt.)
        ([regex]::Matches($runner, '& \$(generator|applier)\b')).Count | Should -Be 2
        ([regex]::Matches($gate, '& \$receiptVerifier\b')).Count | Should -Be 1
        ([regex]::Matches($runner + $gate, "'(New-LocalizationWorkset|Apply-LocalizationWorkset|Test-LocalizationWorksetReceipt)\.ps1'")).Count | Should -Be 3
    }

    # Scenario: Another Scoreboard upstream drops one registry zh-TW while its main localization file is unchanged.
    # Purpose: Publish the restored registry at C3 beside the unchanged main file, keep it out of C1, and make the Gate re-verify it.
    It 'InterT868_PublishesARegistryOnlyEditAndGatesItsRecords' {
        . (Join-Path $PSScriptRoot 'LocalizationEnemyRegistryCases.ps1')
        $repository = Join-Path $TestDrive 'ra'
        $modRoot = Join-Path $repository 'Warhammer 40,000 DARKTIDE/mods/AnotherScoreboard'
        $inner = 'scripts/mods/AnotherScoreboard'
        $utf8 = [Text.UTF8Encoding]::new($false)
        New-Item -ItemType Directory -Path (Join-Path $modRoot $inner) -Force | Out-Null
        & git -C $repository init --quiet
        & git -C $repository config --local core.longpaths true
        & git -C $repository config user.name 'Registry Publication Test'
        & git -C $repository config user.email 'registry-publication@example.invalid'
        $mainText = Get-LocalizationEnemyRegistryMainSource
        $oldRegistry = Get-LocalizationEnemyRegistrySource
        $newRegistry = Get-LocalizationEnemyRegistrySource -WithoutSpewerZhTw
        [IO.File]::WriteAllText((Join-Path $modRoot "$inner/AnotherScoreboard_localization.lua"), $mainText, $utf8)
        [IO.File]::WriteAllText((Join-Path $modRoot "$inner/AnotherScoreboard_enemies.lua"), $oldRegistry, $utf8)
        [IO.File]::WriteAllText((Join-Path $modRoot 'AnotherScoreboard.mod'), "version = 1`n", $utf8)
        & git -C $repository add .
        Add-TestTranslationRules -RepositoryRoot $repository
        & git -C $repository commit --quiet -m 'base localization'

        $runId = '86868686-4545-4666-8777-898989898989'
        $runRoot = Join-Path $repository 'AI Auto Update/In Progress/anotherscoreboard-86868686'
        $incoming = Join-Path $runRoot ".incoming-$runId"
        New-Item -ItemType Directory -Path $incoming -Force | Out-Null
        $downloadPath = Join-Path $incoming 'AS.zip'
        $stream = [IO.File]::Open($downloadPath, [IO.FileMode]::CreateNew)
        $zip = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Create, $false)
        try {
            foreach ($entryText in @(
                    @("AnotherScoreboard/$inner/AnotherScoreboard_localization.lua", $mainText),
                    @("AnotherScoreboard/$inner/AnotherScoreboard_enemies.lua", $newRegistry),
                    @('AnotherScoreboard/AnotherScoreboard.mod', "version = 2`n"))) {
                $entry = $zip.CreateEntry($entryText[0])
                $writer = [IO.StreamWriter]::new($entry.Open(), $utf8)
                try { $writer.Write($entryText[1]) } finally { $writer.Dispose() }
            }
        }
        finally { $zip.Dispose(); $stream.Dispose() }
        $requestPath = Join-Path $TestDrive 'ra.json'
        [ordered]@{
            schemaVersion = 2; gameDomain = 'warhammer40kdarktide'; modId = 1203; mainFileId = 868
            version = '2.0.0'; fileName = 'AS.zip'; pageUrl = 'https://www.nexusmods.com/warhammer40kdarktide/mods/1203'
            pageVersion = '2.0.0'; pageUpdatedAt = '2026-01-02T00:00:00.0000000+00:00'; mainFileUploadedAtUtc = '2026-01-01T00:00:00.0000000+00:00'
        } | ConvertTo-Json | Set-Content -LiteralPath $requestPath -NoNewline
        $archiveSha = (Get-FileHash -LiteralPath $downloadPath -Algorithm SHA256).Hash.ToLowerInvariant()
        $archiveSize = (Get-Item -LiteralPath $downloadPath).Length
        (@(
            '- Nexus MOD ID: 1203', '- Nexus URL: https://www.nexusmods.com/warhammer40kdarktide/mods/1203',
            '- Nexus page version: 2.0.0', '- Nexus last updated: 2026-01-02T00:00:00.0000000+00:00',
            '- Main file ID: 868', '- Main file version: 2.0.0',
            '- Main file uploaded at UTC: 2026-01-01T00:00:00.0000000+00:00',
            '- Archive filename: AS.zip', "- Archive size bytes: $archiveSize",
            "- Archive SHA-256: $archiveSha", '- Acquisition method: nexus-browser'
        ) -join "`n") | Set-Content -LiteralPath (Join-Path $repository 'README.md') -NoNewline
        New-Item -ItemType Directory -Path (Join-Path $repository '.hash') -Force | Out-Null
        (@(
            'nexus_id=1203', 'nexus_url=https://www.nexusmods.com/warhammer40kdarktide/mods/1203',
            'nexus_page_version=2.0.0', 'nexus_last_updated=2026-01-02T00:00:00.0000000+00:00',
            'main_file_id=868', 'version=2.0.0', 'main_file_uploaded_at_utc=2026-01-01T00:00:00.0000000+00:00',
            'filename=AS.zip', "size_bytes=$archiveSize", "sha256=$archiveSha", 'acquisition_method=nexus-browser'
        ) -join "`n") | Set-Content -LiteralPath (Join-Path $repository '.hash/anotherscoreboard.hash') -NoNewline
        & git -C $repository add README.md .hash/anotherscoreboard.hash
        & git -C $repository commit --quiet -m 'base source metadata'

        $sourceVerified = & $runnerPath run -RepositoryRoot $repository -ModDirectory 'AnotherScoreboard' -RunId $runId `
            -SourceRequestPath $requestPath -Provider browser -DownloadedFilePath $downloadPath `
            -SkillSourcePinPath $script:skillSourcePinPath -ObservationIntervalMilliseconds 0 -BaseRef HEAD `
            -MetadataPath 'README.md', '.hash/anotherscoreboard.hash' -Until source-verified -PassThru
        $sourceVerified.result | Should -Be 'passed'
        $statePath = $sourceVerified.statePath
        foreach ($stage in @('extract', 'install')) {
            (& $runnerPath $stage -RepositoryRoot $repository -StatePath $statePath -PassThru).result | Should -Be 'passed'
        }
        $localized = & $runnerPath localization -RepositoryRoot $repository -StatePath $statePath -PassThru
        $localized.result | Should -Be 'passed'
        $localized.data.fileCount | Should -Be 2
        (& $runnerPath build-commits -RepositoryRoot $repository -StatePath $statePath -PassThru).result | Should -Be 'passed'

        $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json -AsHashtable
        $modRelative = 'Warhammer 40,000 DARKTIDE/mods/AnotherScoreboard'
        $mainRelative = "$modRelative/$inner/AnotherScoreboard_localization.lua"
        $registryRelative = "$modRelative/$inner/AnotherScoreboard_enemies.lua"
        @($state.localizationFiles | ForEach-Object role) | Should -Be @('main', 'enemy-registry')
        @($state.localizationFiles | ForEach-Object relativePath) | Should -Be @($mainRelative, $registryRelative)
        @($state.evidenceTargetPaths) | Should -Contain $registryRelative
        $registryRecord = $state.localizationFiles[1]
        $registryRecord.worksetEditCount | Should -Be 1
        $state.localizationFiles[0].worksetEditCount | Should -Be 0
        $chain = $state.evidenceChain
        $worktree = [string]$state.worktreePath
        $changed = { param($base, $head) @(& git -C $worktree -c core.quotePath=false diff --name-only --no-renames "$base..$head") }
        $showBlob = {
            param([string] $Object)
            $start = [Diagnostics.ProcessStartInfo]::new('git')
            foreach ($argument in @('-C', $worktree, 'cat-file', 'blob', $Object)) { [void]$start.ArgumentList.Add($argument) }
            $start.RedirectStandardOutput = $true
            $start.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
            $start.UseShellExecute = $false
            $process = [Diagnostics.Process]::Start($start)
            $text = $process.StandardOutput.ReadToEnd()
            $process.WaitForExit()
            $process.ExitCode | Should -Be 0
            $text
        }.GetNewClosure()
        # C1 carries the upstream non-target file and never the registry.
        & $changed $chain.c0Oid $chain.c1Oid | Should -Be @("$modRelative/AnotherScoreboard.mod")
        # C2 is the upstream registry; C3 restores only its OLD zh-TW.
        & $changed $chain.c1Oid $chain.c2Oid | Should -Be @($registryRelative)
        & $changed $chain.c2Oid $chain.c3Oid | Should -Be @($registryRelative)
        (& $showBlob "$($chain.c2Oid):$registryRelative") | Should -BeExactly $newRegistry
        # Writeback inserts only the OLD zh-TW field at the head of the spewer name table.
        $restoredRegistry = $newRegistry.Replace("name = {`n`t`t`t`ten = `"Poxwalker Spewers`",", "name = {`n`t`t`t`t[`"zh-tw`"] = `"瘟疫行屍噴吐者`",`n`t`t`t`ten = `"Poxwalker Spewers`",")
        $restoredRegistry | Should -Not -BeExactly $newRegistry
        (& $showBlob "$($chain.fOid):$registryRelative") | Should -BeExactly $restoredRegistry
        (& $showBlob "$($chain.fOid):$mainRelative") | Should -BeExactly $mainText

        $baselineStateBytes = [IO.File]::ReadAllBytes($statePath)
        $manifestPath = [string]$state.localizationManifestPath
        $baselineManifestBytes = [IO.File]::ReadAllBytes($manifestPath)
        $validator = { & $validatorPath -StatePath $statePath -PassThru }
        $restore = { [IO.File]::WriteAllBytes($statePath, $baselineStateBytes); [IO.File]::WriteAllBytes($manifestPath, $baselineManifestBytes) }
        (& $validator).result | Should -Be 'passed'
        & $restore

        # A dropped registry record or a third record is never accepted.
        $mutated = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json -AsHashtable
        $mutated.localizationFiles = @($mutated.localizationFiles[0])
        $mutated | ConvertTo-Json -Depth 50 | Set-Content -LiteralPath $statePath -NoNewline
        { & $validator } | Should -Throw '*exactly one localization file, plus only the allow-listed enemy registry*'
        & $restore
        $mutated = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json -AsHashtable
        $mutated.localizationFiles = @($mutated.localizationFiles) + @($mutated.localizationFiles[1])
        $mutated | ConvertTo-Json -Depth 50 | Set-Content -LiteralPath $statePath -NoNewline
        { & $validator } | Should -Throw '*exactly one localization file, plus only the allow-listed enemy registry*'
        & $restore

        # Merged indexed evidence that no longer matches the F registry blob is rejected.
        $mergedIndexedPath = Join-Path ([string]$registryRecord.artifactDirectory) 'merged-indexed.lua'
        $baselineMergedIndexed = [IO.File]::ReadAllBytes($mergedIndexedPath)
        $tamperedIndexed = $utf8.GetBytes($newRegistry)
        $tamperedSha = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($tamperedIndexed)).ToLowerInvariant()
        try {
            [IO.File]::WriteAllBytes($mergedIndexedPath, $tamperedIndexed)
            foreach ($path in @($statePath, $manifestPath)) {
                $document = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable
                $files = if ($document.Contains('localizationFiles')) { $document.localizationFiles } else { $document.files }
                $files[1].mergedSha256 = $tamperedSha
                $document | ConvertTo-Json -Depth 50 | Set-Content -LiteralPath $path -NoNewline
            }
            { & $validator } | Should -Throw '*F localization blob differs from workset merged indexed bytes*'
        }
        finally { [IO.File]::WriteAllBytes($mergedIndexedPath, $baselineMergedIndexed); & $restore }

        # Registry OLD zh-TW survival is proven on the registry itself, not only on the main file.
        $mainRecord = $state.localizationFiles[0]
        $mergedPath = Join-Path ([string]$registryRecord.artifactDirectory) 'merged.lua'
        $baselineMerged = [IO.File]::ReadAllBytes($mergedPath)
        $receiptArguments = @{
            WorksetPath = [string]$state.localizationWorkset.path
            NewPath = Join-Path ([string]$mainRecord.artifactDirectory) 'new.lua'
            MergedPath = Join-Path ([string]$mainRecord.artifactDirectory) 'merged.lua'
            RunRoot = [string]$state.runRoot; RepositoryRoot = [string]$state.repositoryRoot
            ExpectedBaseOid = [string]$chain.c0Oid; ExpectedUpstreamOid = [string]$chain.c2Oid; ExpectedModRelativePath = [string]$state.modRelativePath
            EnemyRegistryNewPath = Join-Path ([string]$registryRecord.artifactDirectory) 'new.lua'
            EnemyRegistryMergedPath = $mergedPath
        }
        $receiptVerifier = Join-Path $skillRoot 'scripts/Test-LocalizationWorksetReceipt.ps1'
        (& $receiptVerifier @receiptArguments -PassThru).enemyRegistry.editCount | Should -Be 1
        $alteredRegistry = $utf8.GetString($baselineMerged).Replace('["zh-tw"] = "瘟疫獵犬"', '["zh-tw"] = "獵犬"')
        $alteredRegistry | Should -Not -BeExactly $utf8.GetString($baselineMerged)
        $alteredSha = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($utf8.GetBytes($alteredRegistry))).ToLowerInvariant()
        try {
            # An existing registry zh-TW is altered while the main file is byte-identical.
            [IO.File]::WriteAllBytes($mergedPath, $utf8.GetBytes($alteredRegistry))
            { & $receiptVerifier @receiptArguments -PassThru } | Should -Throw
            foreach ($path in @($statePath, $manifestPath)) {
                $document = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable
                $files = if ($document.Contains('localizationFiles')) { $document.localizationFiles } else { $document.files }
                $files[1].mergedRawSha256 = $alteredSha
                $document | ConvertTo-Json -Depth 50 | Set-Content -LiteralPath $path -NoNewline
            }
            $gateError = $null
            try { $null = & $validator } catch { $gateError = $_.Exception.Message }
            $gateError | Should -Match 'localization-workset-boundary'
            # The rejection comes from the receipt re-proof on the published registry, before any per-record hash check.
            $gateError | Should -Not -Match 'Workset merged bytes differ'
        }
        finally { [IO.File]::WriteAllBytes($mergedPath, $baselineMerged); & $restore }
        (Get-Content -LiteralPath $validatorPath -Raw) | Should -Match '@terminologyParameters @registryArtifactParameters'

        # The two records are atomic: F with the merged main file but the registry at upstream bytes is rejected.
        $fOid = [string]$chain.fOid
        $worktreeRegistryBytes = [IO.File]::ReadAllBytes((Join-Path $worktree $registryRelative))
        try {
            [IO.File]::WriteAllText((Join-Path $worktree $registryRelative), $newRegistry, $utf8)
            & git -C $worktree -c core.autocrlf=true add -- $registryRelative
            & git -C $worktree commit --quiet -m 'publish only the main localization file'
            $partial = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json -AsHashtable
            $partial.evidenceChain.fOid = (& git -C $worktree rev-parse HEAD).Trim()
            $partial.evidenceChain.fTreeOid = (& git -C $worktree rev-parse 'HEAD^{tree}').Trim()
            (& $showBlob "$($partial.evidenceChain.fOid):$mainRelative") | Should -BeExactly $mainText
            $partial | ConvertTo-Json -Depth 50 | Set-Content -LiteralPath $statePath -NoNewline
            $gateError = $null
            try { $null = & $validator } catch { $gateError = $_.Exception.Message }
            $gateError | Should -Match 'Worktree localization target differs from workset merged raw bytes'
            # Even with the merged registry back in the worktree, the F tree that carries only the merged main file is rejected.
            [IO.File]::WriteAllBytes((Join-Path $worktree $registryRelative), [IO.File]::ReadAllBytes((Join-Path ([string]$registryRecord.artifactDirectory) 'merged.lua')))
            $gateError = $null
            try { $null = & $validator } catch { $gateError = $_.Exception.Message }
            $gateError | Should -Match 'F localization blob differs from workset merged indexed bytes'
        }
        finally {
            & git -C $worktree reset --quiet --hard $fOid
            [IO.File]::WriteAllBytes((Join-Path $worktree $registryRelative), $worktreeRegistryBytes)
            & $restore
        }
        (& $validator).result | Should -Be 'passed'

        # SYP-738: the Gate stops on a Receipt result that is not document-proof-v2, even when the receipt itself passes.
        # The fixture Skill wraps the real receipt verifier and downgrades only its reported coverageAssurance.
        $legacyReceiptSkill = Join-Path $TestDrive 'legacy-receipt-skill'
        Copy-Item -LiteralPath $skillRoot -Destination $legacyReceiptSkill -Recurse
        $realReceiptVerifier = Join-Path $skillRoot 'scripts/Test-LocalizationWorksetReceipt.ps1'
        foreach ($assurance in @('legacy-no-document-proof', $null)) {
            $assignment = if ($null -eq $assurance) { "`$null = `$result.Remove('coverageAssurance')" } else { "`$result.coverageAssurance = '$assurance'" }
            ("`$result = & '$realReceiptVerifier' @args`n$assignment`n`$result") |
                Set-Content -LiteralPath (Join-Path $legacyReceiptSkill 'scripts/Test-LocalizationWorksetReceipt.ps1') -NoNewline
            $gateError = $null
            try { $null = & (Join-Path $legacyReceiptSkill 'scripts/Test-ModUpdateCandidate.ps1') -StatePath $statePath -PassThru } catch { $gateError = $_.Exception.Message }
            $expected = if ($null -eq $assurance) { 'missing' } else { $assurance }
            $gateError | Should -Match ("localization-workset-boundary: Localization Receipt result coverageAssurance is {0}, not document-proof-v2: regenerate the workset" -f [regex]::Escape($expected))
            & $restore
        }
        (& $validator).result | Should -Be 'passed'
    }

    # Scenario: The installed registry is edited while localization waits for AI review of a registry unit.
    # Purpose: C2 would stage those raw bytes, so resume rejects any worktree registry that is not the workset NEW input.
    It 'InterT868_RejectsARawWorktreeRegistryChangedWhileWaitingForReview' {
        . (Join-Path $PSScriptRoot 'LocalizationEnemyRegistryCases.ps1')
        $repository = Join-Path $TestDrive 'rw'
        $modRoot = Join-Path $repository 'Warhammer 40,000 DARKTIDE/mods/AnotherScoreboard'
        $inner = 'scripts/mods/AnotherScoreboard'
        $utf8 = [Text.UTF8Encoding]::new($false)
        New-Item -ItemType Directory -Path (Join-Path $modRoot $inner) -Force | Out-Null
        & git -C $repository init --quiet
        & git -C $repository config --local core.longpaths true
        & git -C $repository config user.name 'Registry Waiting Test'
        & git -C $repository config user.email 'registry-waiting@example.invalid'
        $mainText = Get-LocalizationEnemyRegistryMainSource
        $oldRegistry = Get-LocalizationEnemyRegistrySource
        $newRegistry = $oldRegistry.Replace('en = "Ragers"', 'en = "Berserkers"')
        [IO.File]::WriteAllText((Join-Path $modRoot "$inner/AnotherScoreboard_localization.lua"), $mainText, $utf8)
        [IO.File]::WriteAllText((Join-Path $modRoot "$inner/AnotherScoreboard_enemies.lua"), $oldRegistry, $utf8)
        & git -C $repository add .
        Add-TestTranslationRules -RepositoryRoot $repository
        & git -C $repository commit --quiet -m 'base localization'

        $runId = '86868686-5656-4777-8888-909090909090'
        $runRoot = Join-Path $repository 'AI Auto Update/In Progress/anotherscoreboard-86868686'
        $incoming = Join-Path $runRoot ".incoming-$runId"
        New-Item -ItemType Directory -Path $incoming -Force | Out-Null
        $downloadPath = Join-Path $incoming 'AS-2.1.0.zip'
        $stream = [IO.File]::Open($downloadPath, [IO.FileMode]::CreateNew)
        $zip = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Create, $false)
        try {
            foreach ($entryText in @(
                    @("AnotherScoreboard/$inner/AnotherScoreboard_localization.lua", $mainText),
                    @("AnotherScoreboard/$inner/AnotherScoreboard_enemies.lua", $newRegistry))) {
                $entry = $zip.CreateEntry($entryText[0])
                $writer = [IO.StreamWriter]::new($entry.Open(), $utf8)
                try { $writer.Write($entryText[1]) } finally { $writer.Dispose() }
            }
        }
        finally { $zip.Dispose(); $stream.Dispose() }
        $requestPath = Join-Path $TestDrive 'rw.json'
        [ordered]@{
            schemaVersion = 2; gameDomain = 'warhammer40kdarktide'; modId = 1203; mainFileId = 869
            version = '2.1.0'; fileName = 'AS-2.1.0.zip'; pageUrl = 'https://www.nexusmods.com/warhammer40kdarktide/mods/1203'
            pageVersion = '2.1.0'; pageUpdatedAt = '2026-01-03T00:00:00.0000000+00:00'; mainFileUploadedAtUtc = '2026-01-03T00:00:00.0000000+00:00'
        } | ConvertTo-Json | Set-Content -LiteralPath $requestPath -NoNewline

        $waiting = & $runnerPath run -RepositoryRoot $repository -ModDirectory 'AnotherScoreboard' -RunId $runId -WorktreeParent $TestDrive `
            -SourceRequestPath $requestPath -Provider browser -DownloadedFilePath $downloadPath `
            -SkillSourcePinPath $script:skillSourcePinPath -ObservationIntervalMilliseconds 0 -BaseRef HEAD `
            -Until localized -PassThru
        $waiting.result | Should -Be 'waiting-input' -Because ($waiting | ConvertTo-Json -Depth 6 -Compress)
        $waiting.stage | Should -Be 'localization-workset'
        $workset = Get-Content -LiteralPath $waiting.data.worksetPath -Raw | ConvertFrom-Json -AsHashtable
        $pending = @($workset.units | Where-Object { [string]$_.action -ceq 'AI_REQUIRED' })
        $pending.Count | Should -Be 1
        $pending[0].key | Should -BeExactly 'row_elite_rager'
        $pending[0].reviewStatus = 'approved'
        $pending[0].suggestedZhTwExpression = '"狂戰士"'
        [IO.File]::WriteAllText($waiting.data.worksetPath, ($workset | ConvertTo-Json -Depth 40), $utf8)

        $state = Get-Content -LiteralPath $waiting.statePath -Raw | ConvertFrom-Json
        $installedRegistry = Join-Path ([string]$state.installRoot) "$inner/AnotherScoreboard_enemies.lua"
        $installedBytes = [IO.File]::ReadAllBytes($installedRegistry)
        [IO.File]::WriteAllText($installedRegistry, $newRegistry.Replace('threat = 2', 'threat = 3'), $utf8)
        { & $runnerPath localization -RepositoryRoot $repository -StatePath $waiting.statePath -PassThru } |
            Should -Throw '*Raw worktree enemy registry differs from the workset NEW input*'

        [IO.File]::WriteAllBytes($installedRegistry, $installedBytes)
        $resumed = & $runnerPath localization -RepositoryRoot $repository -StatePath $waiting.statePath -PassThru
        $resumed.result | Should -Be 'passed'
        $localizedState = Get-Content -LiteralPath $waiting.statePath -Raw | ConvertFrom-Json -AsHashtable
        @($localizedState.localizationFiles | ForEach-Object role) | Should -Be @('main', 'enemy-registry')
        $registryMerged = [IO.File]::ReadAllText((Join-Path ([string]$localizedState.localizationFiles[1].artifactDirectory) 'merged.lua'))
        $registryMerged | Should -Match '\["zh-tw"\] = "狂戰士"'
        $registryMerged | Should -Match 'en = "Berserkers"'
    }

    # Scenario: The installed MOD root is swapped for a junction while localization waits for AI review and the same stage later resumes.
    # Purpose: Reject physical indirection before reading and verify the exact bytes read against the workset NEW digest.
    It 'UnitT147_RechecksTheRawLocalizationPathBeforeResumeReads' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw

        $runner | Should -Match '(?m)\$worktreeFile = Assert-ContainedPath[^\r\n]+\r?\n\s*\$worktreeFile = Assert-NoReparsePath -Path \$worktreeFile -Root \(\[string\]\$State\.worktreePath\) -Label ''Raw worktree localization input''\r?\n\s*\$rawBytes = Read-FileBytesWithHeartbeat -Path \$worktreeFile\r?\n\s*if \(-not \[string\]::Equals\(\(Get-Sha256Bytes -Bytes \$rawBytes\), \[string\]\$workset\.new\.sha256\)\) \{ throw '
    }

    # Scenario: The completed extraction tree is swapped for a junction before install resumes.
    # Purpose: Reject physical tree indirection before directory enumeration so archive files cannot be omitted or sourced outside run-owned staging.
    It 'UnitT148_RechecksThePhysicalExtractionTreeBeforeInstall' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw

        $runner | Should -Match '(?s)function Invoke-Install.*?Assert-NoReparseTree -Path \$source -Root \(\[string\]\$State\.runRoot\) -Label ''Verified extracted MOD tree before install''.*?Copy-DirectoryBytes -Source \$source -Destination \$target'
    }

    # Scenario: Validation fails after a candidate is generated.
    # Purpose: Keep validation independent from generation and reject mismatched manifests, byte spans, Git evidence, or artifact hashes.
    It 'UnitT150_KeepsTheCandidateGateIndependentAndFailClosed' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw
        $validator = Get-Content -LiteralPath $validatorPath -Raw

        $runner | Should -Match 'Test-ModUpdateCandidate\.ps1'
        $validator | Should -Match 'candidateGate'
        $validator | Should -Match 'rejected'
        $validator | Should -Match 'manifest'
        $validator | Should -Match "ls-tree', '-r', '-l', '--full-tree'"
        $validator | Should -Match 'Get-GitBlobBytes'
        $validator | Should -Match 'function Assert-ClaimedArchiveIntegrity'
        $validator | Should -Match "Add-ReviewCheck -Name 'claimed-archive'"
        $validator | Should -Match "Add-ValidationCheck -Name 'claimed-archive'"
        $validator | Should -Match 'Assert-NoReparsePath -Path \$archivePath -Root \(\[string\]\$State\.repositoryRoot\) -Label ''Claimed source archive'''
        $validator | Should -Match 'Join-Path \(Join-Path \(\[string\]\$State\.runRoot\) ''source''\) \(\[string\]\$Archive\.filename\)'
        $validator | Should -Match 'Assert-ClaimedArchiveIntegrity -State \$state'
        $validator | Should -Match "Deleted localization workset parent"
        $validator | Should -Not -Match 'Test-ManifestAgainstDirectory'
        $validator | Should -Match 'sha256'
        $validator | Should -Match 'exit 1'

        $runner | Should -Match '\$start\.WorkingDirectory\s*=\s*\[IO\.Path\]::GetFullPath\(\$WorkingDirectory\)'
        $validator | Should -Match '\$start\.WorkingDirectory\s*=\s*\[IO\.Path\]::GetFullPath\(\$WorkingDirectory\)'
        $runnerGhCalls = [regex]::Matches($runner, '(?m)Invoke-Gh\s+-')
        $runnerScopedGhCalls = [regex]::Matches($runner, '(?m)Invoke-Gh\s+-WorkingDirectory\s+\$State\.worktreePath\s+-Arguments')
        $runnerGhCalls.Count | Should -Be $runnerScopedGhCalls.Count
        $validatorGhCalls = [regex]::Matches($validator, '(?m)Invoke-GhCheck\s+-')
        $validatorScopedGhCalls = [regex]::Matches($validator, '(?m)Invoke-GhCheck\s+-WorkingDirectory\s+\$state\.worktreePath\s+-Arguments')
        $validatorGhCalls.Count | Should -Be $validatorScopedGhCalls.Count
    }

    # Scenario: Copilot review is pending, unavailable, or already exists for the immutable PR head.
    # Purpose: Permit exactly one bounded snapshot with no watcher, sleep, or positive polling wait.
    It 'UnitT160_UsesOneZeroWaitExternalReviewSnapshot' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw
        $validator = Get-Content -LiteralPath $validatorPath -Raw

        $runner | Should -Match 'pollingWaitSeconds\s*=\s*0'
        $runner | Should -Match '\$external\.Contains\(''pollingWaitSeconds''\)'
        $runner | Should -Match '\[int64\]\$external\.pollingWaitSeconds\s*-ne\s*0'
        $runner | Should -Not -Match '\$pollingWaitSeconds\s*=\s*0'
        $validator | Should -Match '\$state\.externalReview\.Contains\(''pollingWaitSeconds''\)'
        $runner | Should -Match 'requested-pending'
        $runner | Should -Match 'unavailable'
        $reviewStart = $runner.IndexOf('function Invoke-ReviewSnapshot')
        $reviewEnd = $runner.IndexOf('function Resolve-InitialState', $reviewStart)
        $reviewSnapshot = $runner.Substring($reviewStart, $reviewEnd - $reviewStart)
        $reviewSnapshot | Should -Not -Match 'Start-Sleep|--watch|while\s*\('
    }

    It 'UnitT175_UsesShortSharedLocksAndTokenGuardedReservationHeartbeats' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw
        $coordination = Get-Content -LiteralPath (Join-Path $skillRoot 'scripts/SharedCoordinationLock.psm1') -Raw
        $queue = Get-Content -LiteralPath (Join-Path $skillRoot 'scripts/Invoke-ModUpdateQueue.ps1') -Raw
        foreach ($contract in @(
            'function Enter-SharedCoordinationLock', 'source-acquisition', 'git-coordination',
            'function Read-ActiveReservationOwner', 'function Write-ActiveReservationOwner',
            'function Update-ActiveReservationHeartbeat', 'function Suspend-ModReservationWorker',
            'reservationToken', 'workerToken', 'workerProcessStartTicks', 'owner-history'
        )) { $runner | Should -Match ([regex]::Escape($contract)) }
        $runner | Should -Match 'lastRecovery = if \(\$plannedOwner\.Contains\(''lastRecovery''\)\)'
        $coordination | Should -Match 'function Enter-SharedCoordinationLease'
        $coordination | Should -Match 'function Start-SharedCoordinationAcquisitionAttempt'
        $coordination | Should -Match 'function Complete-SharedCoordinationAcquisitionAttempt'
        $coordination | Should -Match 'Test-CoordinationLeaseMatchesOwner'
        $coordination | Should -Match '\[int64\]::TryParse\(\[string\]\$Owner\.owner\.processStartTicks'
        $coordination | Should -Match "state = 'held'"
        $coordination | Should -Match '\$owner\.state = ''released'''
        $coordination | Should -Match '\$Lease\.pendingExpiresAt = \$now\.AddMinutes\(3\)\.ToString\(''o''\)'
        $coordination | Should -Match '\$owner\.expiresAt = \[string\]\$Lease\.pendingExpiresAt'
        $coordination | Should -Match 'Publish-PortableLeaseFile'
        $coordination | Should -Not -Match '\[IO\.Directory\]::Move'
        $coordination | Should -Match '\[scriptblock\] \$WaitHeartbeatAction'
        $coordination | Should -Match '\$null = & \$WaitHeartbeatAction'
        $queue | Should -Match 'Enter-SharedCoordinationLease.+source-acquisition'
        $queue | Should -Match '-AttemptToken \(\[string\]\$sourceInventoryAttempt\.attemptToken\)'
        $runner | Should -Match 'AttemptToken\s*=\s*\[string\]\$attempt\.attemptToken'
        $runner | Should -Match '\$gitCommand -in @\(''fetch'', ''push'', ''update-ref''\)'
        $runner | Should -Match '\$gitCommand -ceq ''worktree'''
        $runner | Should -Match 'HeartbeatAction = \{ Update-ActiveReservationHeartbeat \}'
        $runner | Should -Match 'WaitHeartbeatAction\s*=\s*\{ Update-ActiveReservationHeartbeat \}'
        $runner | Should -Match '(?s)finally \{.*?Suspend-ModReservationWorker.*?Exit-RunWriterLock'
        $runner | Should -Match '(?s)if \(-not \[string\]::IsNullOrWhiteSpace\(\$SourceReceiptPath\)\).*?ConvertTo-NexusSourceIdentity.*?\$acquisitionFull.*?\$baseOid = .*?\$plannedOwner = Enter-ModReservation'
        $runner | Should -Match '(?s)else \{.*?ConvertTo-NexusSourceIdentity.*?Source archive must be a regular file.*?\$plannedOwner = Enter-ModReservation.*?for \(\$second = 0; \$second -lt 10'
        $runner | Should -Match '(?s)\$sourceTuple = New-SourceTupleEvidence.*?\$plannedOwner = Read-ActiveReservationOwner'
        $runner | Should -Not -Match '\$gitCommand -in @\([^\)]*''commit'''
        $runner | Should -Not -Match '\$gitCommand -in @\([^\)]*''gh'''
    }

    It 'UnitT176_RequiresUniqueExactLabeledSourceMetadataValues' {
        $candidateSource = Get-Content -LiteralPath $validatorPath -Raw
        $candidateSource | Should -Match '''README\.md''\s*=\s*\$completeSourceFieldNames'
        foreach ($path in @($runnerPath, $validatorPath)) {
            $tokens = $null
            $parseErrors = $null
            $ast = [Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$parseErrors)
            @($parseErrors).Count | Should -Be 0
            $functionAst = $ast.Find({
                param($node)
                $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Test-MetadataSourceFieldMatch'
            }, $true)
            $functionAst | Should -Not -BeNullOrEmpty
            $module = New-Module -ScriptBlock ([scriptblock]::Create($functionAst.Extent.Text))
            $invokeMatch = {
                param($relativePath, $textValue, $fieldName, $fieldValue, $nexusPageUrl)
                Test-MetadataSourceFieldMatch -RelativePath $relativePath -Text $textValue -FieldName $fieldName `
                    -FieldValue $fieldValue -NexusPageUrl $nexusPageUrl
            }

            (& $module $invokeMatch 'README.md' '- Archive filename: ExampleMod.zip' 'archiveFileName' 'ExampleMod.zip') |
                Should -BeTrue
            (& $module $invokeMatch 'README.md' '- Archive filename: prefix-ExampleMod.zip.bak' 'archiveFileName' 'ExampleMod.zip') |
                Should -BeFalse
            (& $module $invokeMatch 'README.md' ("- Archive filename: ExampleMod.zip`n- Archive filename: ExampleMod.zip") 'archiveFileName' 'ExampleMod.zip') |
                Should -BeFalse
            (& $module $invokeMatch 'README.md' '- Main file ID: 999' 'nexusMainFileId' '456') |
                Should -BeFalse
            (& $module $invokeMatch '.hash/examplemod.hash' 'filename=ExampleMod.zip' 'archiveFileName' 'ExampleMod.zip') |
                Should -BeTrue
            (& $module $invokeMatch '.hash/examplemod.hash' 'filename=prefix-ExampleMod.zip.bak' 'archiveFileName' 'ExampleMod.zip') |
                Should -BeFalse

            $multiModReadme = @'
### [First MOD](https://www.nexusmods.com/warhammer40kdarktide/mods/1)
- Archive filename: FirstMod.zip

### [Example MOD](https://www.nexusmods.com/warhammer40kdarktide/mods/2?tab=files)
- Archive filename: ExampleMod.zip
'@
            (& $module $invokeMatch 'README.md' $multiModReadme 'archiveFileName' 'ExampleMod.zip' `
                'https://www.nexusmods.com/warhammer40kdarktide/mods/2') | Should -BeTrue
            (& $module $invokeMatch 'README.md' $multiModReadme 'archiveFileName' 'FirstMod.zip' `
                'https://www.nexusmods.com/warhammer40kdarktide/mods/2') | Should -BeFalse

            $nonWwwMultiModReadme = @'
### [First MOD](https://nexusmods.com/warhammer40kdarktide/mods/1/)
- Archive filename: Wrong-Section.zip

### [Example MOD](https://nexusmods.com/warhammer40kdarktide/mods/2/?tab=files)
- Archive filename: ExampleMod.zip
'@
            (& $module $invokeMatch 'README.md' $nonWwwMultiModReadme 'archiveFileName' 'ExampleMod.zip' `
                'https://nexusmods.com/warhammer40kdarktide/mods/2') | Should -BeTrue
            (& $module $invokeMatch 'README.md' $nonWwwMultiModReadme 'archiveFileName' 'Wrong-Section.zip' `
                'https://nexusmods.com/warhammer40kdarktide/mods/2') | Should -BeFalse
        }
    }

    It 'UnitT177_RefreshesLeasesAcrossBlockingProcessesAndChunkedFileOperations' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw
        $candidate = Get-Content -LiteralPath $validatorPath -Raw
        $scanner = Get-Content -LiteralPath (Join-Path $skillRoot 'scripts/LuaLocalizationScanner.psm1') -Raw
        $generator = Get-Content -LiteralPath (Join-Path $skillRoot 'scripts/New-LocalizationWorkset.ps1') -Raw
        $worksetReceipt = Get-Content -LiteralPath (Join-Path $skillRoot 'scripts/Test-LocalizationWorksetReceipt.ps1') -Raw
        $worksetContract = Get-Content -LiteralPath (Join-Path $skillRoot 'scripts/LocalizationWorksetContract.psm1') -Raw
        $receipt = Get-Content -LiteralPath (Join-Path $skillRoot 'scripts/Test-SourceReceipt.ps1') -Raw
        $reference = Get-Content -LiteralPath (Join-Path $skillRoot 'scripts/Test-ReferenceIntegrity.ps1') -Raw
        $runner | Should -Match 'while \(-not \$process\.WaitForExit\(1000\)\)'
        $runner | Should -Match 'function Read-FileBytesWithHeartbeat'
        $runner | Should -Match 'function Copy-FileWithHeartbeat'
        $runner | Should -Match 'function Remove-DirectoryTreeWithHeartbeat'
        $runner | Should -Match '\$quarantine = \$removalRoot \+ ''\.codex-removal'''
        $runner | Should -Match '\[IO\.Directory\]::Move\(\$removalRoot, \$quarantine\)'
        $runner | Should -Match 'Assert-NoReparseTree -Path \$quarantine -Root \$containmentRoot'
        $runner | Should -Match 'Assert-NoReparsePath -Path \$item\.FullName -Root \$quarantine'
        $runner | Should -Match 'function Write-BytesWithHeartbeat'
        $runner | Should -Match '\.CopyToAsync\(\$memory\)'
        $runner | Should -Not -Match '\.WaitForExit\(\)'
        $runner | Should -Not -Match '\[IO\.File\]::ReadAllBytes|\[IO\.File\]::Copy|Remove-Item[^\r\n]+-Recurse'
        $candidate | Should -Not -Match '\[IO\.File\]::ReadAllBytes'
        $candidate | Should -Not -Match '-HeartbeatAction \{ Invoke-Heartbeat \}'
        foreach ($content in @($runner, $candidate, $worksetContract)) {
            $content | Should -Match '\.CopyToAsync\(\$memory\)'
            $content | Should -Match 'ReadToEndAsync\(\)'
            $content | Should -Not -Match '\.BaseStream\.CopyTo\('
        }
        foreach ($content in @($generator, $worksetReceipt)) {
            $content | Should -Match 'Get-LocalizationGitBlobBytes[^\r\n]+-HeartbeatAction \$HeartbeatAction'
            $content | Should -Not -Match '\.BaseStream\.CopyTo\('
        }
        $scanner | Should -Match '\[scriptblock\] \$HeartbeatAction'
        $scanner | Should -Match 'function Read-LuaScannerFileBytes'
        $scanner | Should -Match 'function Get-LuaScannerSha256'
        $scanner | Should -Match 'finally \{\s*\$script:luaScannerHeartbeatAction = \$previousHeartbeatAction'
        foreach ($content in @($receipt, $reference)) {
            $content | Should -Match '\[scriptblock\] \$HeartbeatAction'
            $content | Should -Match 'IncrementalHash'
        }
        $runner | Should -Match 'Test-SourceReceipt\.ps1'
        $runner | Should -Match '-HeartbeatAction \{ Update-ActiveReservationHeartbeat \}'
    }

    It 'UnitT178_RejectsAnOldReservationTokenWithoutChangingTheNewOwner' {
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $requiredFunctions = @('Assert-NoReparsePath', 'Get-ModReservationOwnerPath', 'Get-ModReservationSnapshot', 'Write-ModReservationOwner')
        $allFunctions = $ast.FindAll({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst]
        }, $true)
        $functionTexts = foreach ($name in $requiredFunctions) {
            $functionAst = @($allFunctions | Where-Object Name -eq $name)[0]
            $functionAst | Should -Not -BeNullOrEmpty
            $functionAst.Extent.Text
        }
        $pathSafetyModule = Join-Path $skillRoot 'scripts/PathSafety.psm1'
        $moduleSource = "Import-Module -Name '$($pathSafetyModule.Replace("'", "''"))' -Force`n" + ($functionTexts -join "`n")
        $module = New-Module -ScriptBlock ([scriptblock]::Create($moduleSource))
        $repository = Join-Path $TestDrive 'old-reservation-token-repository'
        $lockPath = Join-Path $repository 'AI Auto Update/In Progress/.locks/mod/test.lock'
        New-Item -ItemType Directory -Path (Split-Path -Parent $lockPath) -Force | Out-Null
        $ownerPath = $lockPath
        $newReservationToken = [guid]::NewGuid().ToString('N')
        $newWorkerToken = [guid]::NewGuid().ToString('N')
        $owner = [ordered]@{
            schemaVersion = 2; runId = '17817817-8178-4178-8178-178178178178'
            reservationToken = $newReservationToken; workerToken = $newWorkerToken
            machineName = [Environment]::MachineName; workerId = $PID; workerProcessStartTicks = 1
            leaseMode = 'active'; heartbeat = [DateTimeOffset]::UtcNow.ToString('o')
        }
        $owner | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $ownerPath -NoNewline
        $ownerBefore = [IO.File]::ReadAllBytes($ownerPath)
        $attempted = $owner | ConvertTo-Json -Depth 10 | ConvertFrom-Json -AsHashtable
        $attempted.heartbeat = [DateTimeOffset]::UtcNow.AddMinutes(1).ToString('o')
        $invokeWrite = {
            param($actualLockPath, $actualRepository, $value, $reservationToken, $workerToken)
            Write-ModReservationOwner -ModLockPath $actualLockPath -Repository $actualRepository -Value $value `
                -ExpectedReservationToken $reservationToken -ExpectedWorkerToken $workerToken
        }
        { & $module $invokeWrite $lockPath $repository $attempted ([guid]::NewGuid().ToString('N')) $newWorkerToken } |
            Should -Throw '*ownership changed*'
        [Convert]::ToHexString([IO.File]::ReadAllBytes($ownerPath)) | Should -Be ([Convert]::ToHexString($ownerBefore))
        { & $module $invokeWrite $lockPath $repository $attempted $newReservationToken $newWorkerToken } |
            Should -Not -Throw
        [DateTimeOffset](Get-Content -LiteralPath $ownerPath -Raw | ConvertFrom-Json).heartbeat |
            Should -Be ([DateTimeOffset]$attempted.heartbeat)
    }

    It 'UnitT179_DoesNotAdoptAnActiveWorkerTokenFromTheSameProcessWithoutItsLease' {
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $functionAst = $ast.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
                $node.Name -eq 'Test-ReservationLeaseMatchesOwner'
        }, $true)
        $functionAst | Should -Not -BeNullOrEmpty
        $module = New-Module -ScriptBlock ([scriptblock]::Create($functionAst.Extent.Text))
        $invokeMatch = {
            param($lease, $owner)
            Test-ReservationLeaseMatchesOwner -Lease $lease -Owner $owner
        }
        $owner = [ordered]@{
            runId = '17917917-9179-4179-8179-179179179179'
            reservationToken = [guid]::NewGuid().ToString('N')
            workerToken = [guid]::NewGuid().ToString('N')
            machineName = [Environment]::MachineName
            workerId = $PID
            workerProcessStartTicks = (Get-Process -Id $PID).StartTime.ToUniversalTime().Ticks
            leaseMode = 'active'
        }
        $lease = $owner | ConvertTo-Json -Depth 10 | ConvertFrom-Json -AsHashtable
        (& $module $invokeMatch $null $owner) | Should -BeFalse
        (& $module $invokeMatch $lease $owner) | Should -BeTrue
        $lease.workerToken = [guid]::NewGuid().ToString('N')
        (& $module $invokeMatch $lease $owner) | Should -BeFalse

        $runner = Get-Content -LiteralPath $runnerPath -Raw
        $runner | Should -Match '\$sameWorker = Test-ReservationLeaseMatchesOwner -Lease \$script:activeReservationLease -Owner \$owner'
        $runner | Should -Match '(?s)\$createdByThisInvocation = \$publishedPreparedOwner.*?\$sameWorker = \$createdByThisInvocation -or\s+\(Test-ReservationLeaseMatchesOwner'
    }

    # Scenario: A run crashes, repeats a stage, encounters an existing PR, or resumes after publication.
    # Purpose: Require tuple-bound recovery and prevent duplicate commits, PRs, or force-pushed repairs.
    It 'UnitT170_RecordsRecoveryAndIdempotentStageReceipts' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw

        $runner | Should -Match 'lastRecovery'
        $runner | Should -Match 'completedStages'
        $runner | Should -Match 'existing PR'
        $runner | Should -Match 'same run'
        $runner | Should -Match 'published'
        $runner | Should -Match 'LocalReviewPath'
        $runner | Should -Match 'review-completion-validation\.json'
        $runner | Should -Match 'function Ensure-RunWriterLock'
        $runner | Should -Match '(?s)function Ensure-RunWriterLock.*?Assert-RunLocalSkillPackage -State \$State.*?Enter-ModReservationWorker -State \$State'
        $runner | Should -Match '(?s)function Get-CompletedStageResult.*?Assert-RunLocalSkillPackage -State \$State.*?Assert-LockOwner -State \$State'
        $runner | Should -Match '(?s)function Ensure-RunWriterLock.*?Enter-ModReservationWorker -State \$State.*?\$script:writerLease = Enter-RunWriterLock -State \$State'
        $runner | Should -Match '(?s)Ensure-RunWriterLock -State \$state\s+Write-AtomicJson -Path \$state\.statePath'
        $runner | Should -Match 'if \(-not \$script:writerLease\)'
        $runner | Should -Match '\$script:writerLease = Enter-RunWriterLock -State \$State'
        $runner | Should -Match '\$pendingWriterRecovery\s*=\s*\$null'
        $runner | Should -Match '(?s)\$script:writerLease = Enter-RunWriterLock -State \$State.*?\$State\.lastRecovery = \$script:writerLease\.recovery.*?Save-State -State \$State'
        $runner | Should -Match 'function Assert-PublishedPrAtF'
        ([regex]::Matches($runner, 'Assert-PublishedPrAtF -State \$State')).Count | Should -Be 3
        $runner | Should -Not -Match '(?s)\$stageName -eq ''review-snapshot''.*?completedStages.*?-notcontains ''review-snapshot'''
        $runner | Should -Match '(?s)foreach \(\$stageName in @\(.*?''review-snapshot''.*?\)\).*?Invoke-StageCommand -StageName \$stageName'
        $runner | Should -Match '(?s)function Invoke-ReviewSnapshot.*?Suspend-Stage.*?-OutputStage ''local-review'''
        $runner | Should -Match '(?s)if \(\$completed\).*?Assert-PublishedPrAtF -State \$State.*?\$State\.status = ''awaiting-user-merge''.*?Save-State -State \$State'
        $baseResolutionIndex = $runner.IndexOf('$baseOid = (Invoke-Git -WorkingDirectory $repository')
        $identityLockIndex = $runner.IndexOf('Enter-ModReservation -Plan $plan', $baseResolutionIndex)
        $baseResolutionIndex | Should -BeGreaterOrEqual 0
        $identityLockIndex | Should -BeGreaterThan $baseResolutionIndex
    }

    Context 'Completed-stage run-local Skill pin validation' {
        BeforeEach {
            $script:syp118Fixture = New-TestPinnedCompletedStageRun -SkillRoot $skillRoot `
                -FixtureRoot (Join-Path $TestDrive ("syp118-" + [guid]::NewGuid().ToString('N'))) `
                -SourcePinPath $script:skillSourcePinPath
            $legacyOwnerPath = [string]$script:syp118Fixture.OwnerPath
            $singleFilePath = Split-Path -Parent $legacyOwnerPath
            $owner = Get-Content -LiteralPath $legacyOwnerPath -Raw | ConvertFrom-TestJson -AsHashtable
            $owner.schemaVersion = 3
            $owner['state'] = 'held'
            $owner['expiresAt'] = [DateTimeOffset]::UtcNow.AddMinutes(30).ToString('o')
            $owner['platform'] = if ($IsWindows) { 'windows' } elseif ($IsMacOS) { 'macos' } else { 'linux' }
            $owner['lockPrimitive'] = 'dotnet-fileshare-none'
            [IO.File]::Delete($legacyOwnerPath)
            [IO.Directory]::Delete($singleFilePath)
            [IO.File]::WriteAllText($singleFilePath, ($owner | ConvertTo-Json -Depth 20), [Text.UTF8Encoding]::new($false))
            $script:syp118Fixture.OwnerPath = $singleFilePath
        }

        AfterEach {
            $fixtureSkillRoot = [IO.Path]::GetFullPath([string]$script:syp118Fixture.SkillRoot)
            Get-Module -Name 'SharedCoordinationLock' | Where-Object {
                $_.Path -and [IO.Path]::GetFullPath([string]$_.Path).StartsWith(
                    $fixtureSkillRoot,
                    [StringComparison]::OrdinalIgnoreCase
                )
            } | Remove-Module -Force
        }

        # Scenario: The installed package still exactly matches the immutable pin archived by the completed run.
        # Purpose: Preserve same-pin idempotency while re-proving the package before receipt reuse.
        It 'InterT171_ReusesACompletedStageWithTheSameRunLocalPin' {
            $stateShaBefore = (Get-FileHash -LiteralPath $script:syp118Fixture.StatePath -Algorithm SHA256).Hash
            $pinShaBefore = (Get-FileHash -LiteralPath $script:syp118Fixture.PinPath -Algorithm SHA256).Hash
            $artifactShaBefore = (Get-FileHash -LiteralPath $script:syp118Fixture.ArtifactPath -Algorithm SHA256).Hash
            $sourceShaBefore = (Get-FileHash -LiteralPath $script:syp118Fixture.SourcePath -Algorithm SHA256).Hash

            $result = & $script:syp118Fixture.RunnerPath verify-source `
                -RepositoryRoot $script:syp118Fixture.RepositoryRoot `
                -StatePath $script:syp118Fixture.StatePath -PassThru

            $result.result | Should -Be 'passed'
            $result.idempotent | Should -BeTrue
            $result.stage | Should -Be 'verify-source'
            (Get-FileHash -LiteralPath $script:syp118Fixture.StatePath -Algorithm SHA256).Hash | Should -Be $stateShaBefore
            (Get-FileHash -LiteralPath $script:syp118Fixture.PinPath -Algorithm SHA256).Hash | Should -Be $pinShaBefore
            (Get-FileHash -LiteralPath $script:syp118Fixture.ArtifactPath -Algorithm SHA256).Hash | Should -Be $artifactShaBefore
            (Get-FileHash -LiteralPath $script:syp118Fixture.SourcePath -Algorithm SHA256).Hash | Should -Be $sourceShaBefore
        }

        # Scenario: A non-runner installed package file differs from the content recorded by the run-local pin.
        # Purpose: Reject a completed receipt before state, reservation, source evidence, or pin mutation.
        It 'InterT172_RejectsDifferentPinnedPackageContentBeforeReceiptReuse' {
            [IO.File]::AppendAllText(
                (Join-Path $script:syp118Fixture.SkillRoot 'references/automation.md'),
                "`nRepository package drift`n",
                [Text.UTF8Encoding]::new($false)
            )
            $protectedPaths = @(
                $script:syp118Fixture.StatePath,
                $script:syp118Fixture.PinPath,
                $script:syp118Fixture.OwnerPath,
                $script:syp118Fixture.ArtifactPath,
                $script:syp118Fixture.SourcePath
            )
            $before = @{}
            foreach ($path in $protectedPaths) { $before[$path] = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash }

            { & $script:syp118Fixture.RunnerPath verify-source `
                    -RepositoryRoot $script:syp118Fixture.RepositoryRoot `
                    -StatePath $script:syp118Fixture.StatePath -PassThru } |
                Should -Throw '*Skill package drift*Installed Skill file differs from its source pin*'

            foreach ($path in $protectedPaths) {
                (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash | Should -Be $before[$path] -Because $path
            }
        }

        # Scenario: A replacement pin keeps the same version and package manifest but names a different commit.
        # Purpose: Make commit identity part of resume authorization instead of trusting SemVer alone.
        It 'InterT173_RejectsTheSameVersionFromADifferentPinnedCommit' {
            $pin = Get-Content -LiteralPath $script:syp118Fixture.PinPath -Raw | ConvertFrom-TestJson -AsHashtable
            $originalVersion = [string]$pin.resolvedVersion
            $pin.resolvedCommit = '2222222222222222222222222222222222222222'
            [IO.File]::WriteAllText(
                $script:syp118Fixture.PinPath,
                ($pin | ConvertTo-Json -Depth 20),
                [Text.UTF8Encoding]::new($false)
            )
            $state = Get-Content -LiteralPath $script:syp118Fixture.StatePath -Raw | ConvertFrom-TestJson -AsHashtable
            $state.workflowSourcePinSha256 = (Get-FileHash -LiteralPath $script:syp118Fixture.PinPath -Algorithm SHA256).Hash.ToLowerInvariant()
            $state.workflowSourceVersion | Should -Be $originalVersion
            $state.workflowCommitOid | Should -Not -Be $pin.resolvedCommit
            [IO.File]::WriteAllText(
                $script:syp118Fixture.StatePath,
                ($state | ConvertTo-Json -Depth 20),
                [Text.UTF8Encoding]::new($false)
            )
            $protectedPaths = @(
                $script:syp118Fixture.StatePath,
                $script:syp118Fixture.PinPath,
                $script:syp118Fixture.OwnerPath,
                $script:syp118Fixture.ArtifactPath,
                $script:syp118Fixture.SourcePath
            )
            $before = @{}
            foreach ($path in $protectedPaths) { $before[$path] = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash }

            { & $script:syp118Fixture.RunnerPath verify-source `
                    -RepositoryRoot $script:syp118Fixture.RepositoryRoot `
                    -StatePath $script:syp118Fixture.StatePath -PassThru } |
                Should -Throw '*Skill package drift*resolvedCommit*'

            foreach ($path in $protectedPaths) {
                (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash | Should -Be $before[$path] -Because $path
            }
        }

        # Scenario: The executing mod-update.ps1 bytes drift after the run archives its immutable package pin.
        # Purpose: Prove the runner cannot authorize reuse of its own completed-stage receipt after self drift.
        It 'InterT174_RejectsRunnerFileDriftBeforeStateOrLockMutation' {
            [IO.File]::AppendAllText(
                $script:syp118Fixture.RunnerPath,
                "`n# Runner drift`n",
                [Text.UTF8Encoding]::new($false)
            )
            $protectedPaths = @(
                $script:syp118Fixture.StatePath,
                $script:syp118Fixture.PinPath,
                $script:syp118Fixture.OwnerPath,
                $script:syp118Fixture.ArtifactPath,
                $script:syp118Fixture.SourcePath
            )
            $before = @{}
            foreach ($path in $protectedPaths) { $before[$path] = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash }

            { & $script:syp118Fixture.RunnerPath verify-source `
                    -RepositoryRoot $script:syp118Fixture.RepositoryRoot `
                    -StatePath $script:syp118Fixture.StatePath -PassThru } |
                Should -Throw '*Skill package drift*mod-update.ps1*'

            foreach ($path in $protectedPaths) {
                (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash | Should -Be $before[$path] -Because $path
            }
        }

        # Scenario: A pre-0.3 Schema 14 completed run has no run-local pin but retains its immutable authoring references.
        # Purpose: Exercise the real resume path and preserve compatibility without creating or migrating pin evidence.
        It 'InterT175_ResumesALegacySchema14RunWithoutMigratingItsPin' {
            $integrity = & (Join-Path $script:syp118Fixture.SkillRoot 'scripts/Test-ReferenceIntegrity.ps1') -PassThru
            $state = Get-Content -LiteralPath $script:syp118Fixture.StatePath -Raw | ConvertFrom-TestJson -AsHashtable
            foreach ($field in @(
                'workflowSourcePinPath', 'workflowSourcePinSha256', 'workflowSourceRepository',
                'workflowSourceVersion', 'workflowSourceContentSha256'
            )) { $state.Remove($field) }
            $state.schemaVersion = 14
            $state.workflowSchemaVersion = 14
            $state.workflowCommitOid = [string]$integrity.authoringSourceCommit
            $state.workflowPath = [string]$integrity.workflow.originalPath
            $state.workflowBlobOid = [string]$integrity.workflow.gitBlobOid
            $state.workflowSha256 = [string]$integrity.workflow.sha256
            $state.reviewBaselinePath = [string]$integrity.reviewBaseline.originalPath
            $state.reviewBaselineBlobOid = [string]$integrity.reviewBaseline.gitBlobOid
            $state.reviewBaselineSha256 = [string]$integrity.reviewBaseline.sha256
            [IO.File]::WriteAllText(
                $script:syp118Fixture.StatePath,
                ($state | ConvertTo-Json -Depth 20),
                [Text.UTF8Encoding]::new($false)
            )
            [IO.File]::Delete($script:syp118Fixture.PinPath)
            $stateShaBefore = (Get-FileHash -LiteralPath $script:syp118Fixture.StatePath -Algorithm SHA256).Hash

            $result = & $script:syp118Fixture.RunnerPath verify-source `
                -RepositoryRoot $script:syp118Fixture.RepositoryRoot `
                -StatePath $script:syp118Fixture.StatePath -PassThru

            $result.result | Should -Be 'passed'
            $result.idempotent | Should -BeTrue
            (Get-FileHash -LiteralPath $script:syp118Fixture.StatePath -Algorithm SHA256).Hash | Should -Be $stateShaBefore
            Test-Path -LiteralPath $script:syp118Fixture.PinPath | Should -BeFalse
        }

        # Scenario: A Schema 15 completed run loses both recorded run-local pin fields before resume.
        # Purpose: Fail before reservation or state mutation instead of silently entering the Schema 14 compatibility path.
        It 'InterT176_RejectsANonLegacyRunWhosePinRecordIsMissing' {
            $state = Get-Content -LiteralPath $script:syp118Fixture.StatePath -Raw | ConvertFrom-TestJson -AsHashtable
            $state.Remove('workflowSourcePinPath')
            $state.Remove('workflowSourcePinSha256')
            [IO.File]::WriteAllText(
                $script:syp118Fixture.StatePath,
                ($state | ConvertTo-Json -Depth 20),
                [Text.UTF8Encoding]::new($false)
            )
            $protectedPaths = @(
                $script:syp118Fixture.StatePath,
                $script:syp118Fixture.PinPath,
                $script:syp118Fixture.OwnerPath,
                $script:syp118Fixture.ArtifactPath,
                $script:syp118Fixture.SourcePath
            )
            $before = @{}
            foreach ($path in $protectedPaths) { $before[$path] = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash }

            { & $script:syp118Fixture.RunnerPath verify-source `
                    -RepositoryRoot $script:syp118Fixture.RepositoryRoot `
                    -StatePath $script:syp118Fixture.StatePath -PassThru } |
                Should -Throw '*Skill package drift*Run-local Skill source pin is missing*'

            foreach ($path in $protectedPaths) {
                (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash | Should -Be $before[$path] -Because $path
            }
        }

        # Scenario: A Schema 15 completed run retains the pin path but loses the recorded pin SHA-256.
        # Purpose: Reject a partial pin tuple before any writer or reservation mutation.
        It 'InterT177_RejectsAnIncompleteRunLocalPinRecord' {
            $state = Get-Content -LiteralPath $script:syp118Fixture.StatePath -Raw | ConvertFrom-TestJson -AsHashtable
            $state.Remove('workflowSourcePinSha256')
            [IO.File]::WriteAllText(
                $script:syp118Fixture.StatePath,
                ($state | ConvertTo-Json -Depth 20),
                [Text.UTF8Encoding]::new($false)
            )
            $protectedPaths = @(
                $script:syp118Fixture.StatePath,
                $script:syp118Fixture.PinPath,
                $script:syp118Fixture.OwnerPath,
                $script:syp118Fixture.ArtifactPath,
                $script:syp118Fixture.SourcePath
            )
            $before = @{}
            foreach ($path in $protectedPaths) { $before[$path] = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash }

            { & $script:syp118Fixture.RunnerPath verify-source `
                    -RepositoryRoot $script:syp118Fixture.RepositoryRoot `
                    -StatePath $script:syp118Fixture.StatePath -PassThru } |
                Should -Throw '*Skill package drift*pin record is incomplete*'

            foreach ($path in $protectedPaths) {
                (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash | Should -Be $before[$path] -Because $path
            }
        }

        # Scenario: A Schema 15 state is edited to reference a pin outside its fixed run-local evidence path.
        # Purpose: Reject pin relocation before reading alternate bytes or acquiring the reservation worker.
        It 'InterT178_RejectsRunLocalPinPathRelocation' {
            $state = Get-Content -LiteralPath $script:syp118Fixture.StatePath -Raw | ConvertFrom-TestJson -AsHashtable
            $alternatePin = Join-Path $script:syp118Fixture.RunRoot 'alternate-pin.json'
            [IO.File]::Copy($script:syp118Fixture.PinPath, $alternatePin)
            $state.workflowSourcePinPath = [IO.Path]::GetFullPath($alternatePin)
            [IO.File]::WriteAllText(
                $script:syp118Fixture.StatePath,
                ($state | ConvertTo-Json -Depth 20),
                [Text.UTF8Encoding]::new($false)
            )
            $protectedPaths = @(
                $script:syp118Fixture.StatePath,
                $script:syp118Fixture.PinPath,
                $script:syp118Fixture.OwnerPath,
                $script:syp118Fixture.ArtifactPath,
                $script:syp118Fixture.SourcePath,
                $alternatePin
            )
            $before = @{}
            foreach ($path in $protectedPaths) { $before[$path] = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash }

            { & $script:syp118Fixture.RunnerPath verify-source `
                    -RepositoryRoot $script:syp118Fixture.RepositoryRoot `
                    -StatePath $script:syp118Fixture.StatePath -PassThru } |
                Should -Throw '*Skill package drift*pin path changed*'

            foreach ($path in $protectedPaths) {
                (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash | Should -Be $before[$path] -Because $path
            }
        }

        # Scenario: The fixed run-local pin remains valid JSON but its bytes change after the state records its SHA-256.
        # Purpose: Reject any pin rewrite even when its semantic fields still describe the same package.
        It 'InterT179_RejectsChangedRunLocalPinBytes' {
            [IO.File]::AppendAllText($script:syp118Fixture.PinPath, "`n", [Text.UTF8Encoding]::new($false))
            $protectedPaths = @(
                $script:syp118Fixture.StatePath,
                $script:syp118Fixture.PinPath,
                $script:syp118Fixture.OwnerPath,
                $script:syp118Fixture.ArtifactPath,
                $script:syp118Fixture.SourcePath
            )
            $before = @{}
            foreach ($path in $protectedPaths) { $before[$path] = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash }

            { & $script:syp118Fixture.RunnerPath verify-source `
                    -RepositoryRoot $script:syp118Fixture.RepositoryRoot `
                    -StatePath $script:syp118Fixture.StatePath -PassThru } |
                Should -Throw '*Skill package drift*pin bytes*'

            foreach ($path in $protectedPaths) {
                (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash | Should -Be $before[$path] -Because $path
            }
        }
    }

    # Scenario: A maintainer installs the Skill, recovers a failed run, rolls back, or adds a MOD exception.
    # Purpose: Keep operational documentation and known limitations available without loading it for unrelated Schema 14 steps.
    It 'UnitT180_DocumentsOperationRecoveryRollbackAndModExceptions' {
        $automation = Get-Content -LiteralPath (Join-Path $skillRoot 'references/automation.md') -Raw

        foreach ($topic in @('Install', 'Usage', 'Recovery', 'Rollback', 'Known limitations', 'MOD exceptions')) {
            $automation | Should -Match ([regex]::Escape($topic))
        }
        $automation | Should -Match 'awaiting-user-merge'
        $automation | Should -Match 'state\.json'
    }

    # Scenario: README or the first-time formal hash metadata is absent when build-commits starts.
    # Purpose: Pause for explicit Agent preparation before C1 without recording a failed run or partial evidence commits.
    It 'UnitT181_SuspendsForFirstTimeMetadataPreparationBeforeCreatingC1' {
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $functions = $ast.FindAll({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst]
        }, $true)
        $metadataFunction = @($functions | Where-Object Name -eq 'Assert-BuildMetadataPaths')[0]
        $buildFunction = @($functions | Where-Object Name -eq 'Invoke-BuildCommits')[0]
        $metadataFunction | Should -Not -BeNullOrEmpty
        $buildFunction | Should -Not -BeNullOrEmpty
        $moduleSource = @'
function Assert-ContainedPath { param($Candidate, $Root, $Label) [IO.Path]::GetFullPath($Candidate) }
function Assert-NoReparsePath { param($Path, $Root, $Label, [switch]$AllowMissing) [IO.Path]::GetFullPath($Path) }
'@ + "`n" + $metadataFunction.Extent.Text
        $module = New-Module -ScriptBlock ([scriptblock]::Create($moduleSource))
        $worktree = Join-Path $TestDrive 'metadata-preflight-worktree'
        New-Item -ItemType Directory -Path $worktree -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $worktree 'README.md'), 'ready', [Text.UTF8Encoding]::new($false))
        $state = [ordered]@{
            worktreePath = $worktree
            modSlug = 'examplemod'
            metadataPaths = @('README.md', '.hash/examplemod.hash')
        }

        { & $module { param($value) Assert-BuildMetadataPaths -State $value } $state } |
            Should -Throw '*Metadata path is missing: .hash/examplemod.hash*'
        $preparation = @(& $module { param($value) Assert-BuildMetadataPaths -State $value -AllowMissing } $state)
        $preparation.Count | Should -Be 2
        @($preparation | Where-Object { -not $_.exists }).relativePath | Should -Be @('.hash/examplemod.hash')
        $buildText = $buildFunction.Extent.Text
        $readinessIndex = $buildText.IndexOf('Assert-BuildMetadataPaths -State $State -AllowMissing', [StringComparison]::Ordinal)
        $suspendIndex = $buildText.IndexOf("-OutputStage 'metadata-preparation'", [StringComparison]::Ordinal)
        $preflightIndex = $buildText.IndexOf('New-BuildMetadataPreview -State $State', [StringComparison]::Ordinal)
        $c1CommitIndex = $buildText.IndexOf('sync upstream non-localization [C1]', [StringComparison]::Ordinal)
        $readinessIndex | Should -BeGreaterOrEqual 0
        $suspendIndex | Should -BeGreaterThan $readinessIndex
        $preflightIndex | Should -BeGreaterOrEqual 0
        $preflightIndex | Should -BeGreaterThan $suspendIndex
        $c1CommitIndex | Should -BeGreaterThan $preflightIndex
    }

    # Scenario: a crash recovery or external Git operation leaves an unrelated path staged before a checkpoint commit.
    # Purpose: Fail before C1/C2/C3/F can absorb out-of-scope index entries, and run Git's whitespace/error check on every staged checkpoint.
    It 'UnitT181A_EnforcesTheStagedIndexBoundaryBeforeEveryCheckpointCommit' {
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $functions = $ast.FindAll({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst]
        }, $true)
        $guardFunction = @($functions | Where-Object Name -eq 'Assert-StagedCheckpointBoundary')[0]
        $buildFunction = @($functions | Where-Object Name -eq 'Invoke-BuildCommits')[0]
        $guardFunction | Should -Not -BeNullOrEmpty
        $buildFunction | Should -Not -BeNullOrEmpty

        $moduleSource = @'
function Invoke-Git {
    param([string] $WorkingDirectory, [string[]] $Arguments, [switch] $AllowFailure)
    $output = & git -C $WorkingDirectory @Arguments 2>&1 | Out-String
    $result = [pscustomobject]@{ exitCode = $LASTEXITCODE; output = $output.TrimEnd(); warning = '' }
    if ($result.exitCode -ne 0 -and -not $AllowFailure) { throw $result.output }
    $result
}
'@ + "`n" + $guardFunction.Extent.Text
        $module = New-Module -ScriptBlock ([scriptblock]::Create($moduleSource))
        $repository = Join-Path $TestDrive 'checkpoint-index-boundary'
        New-Item -ItemType Directory -Path (Join-Path $repository 'mods/ExampleMod') -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $repository 'mods/ExampleMod/upstream.txt'), "old`n", [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $repository 'outside.txt'), "old`n", [Text.UTF8Encoding]::new($false))
        & git -C $repository init --quiet --initial-branch=main
        & git -C $repository config --local core.longpaths true
        $LASTEXITCODE | Should -Be 0
        & git -C $repository config user.name 'Fixture User'
        & git -C $repository config user.email 'fixture@example.invalid'
        & git -C $repository add --all
        $LASTEXITCODE | Should -Be 0
        & git -C $repository commit --quiet -m baseline
        $LASTEXITCODE | Should -Be 0
        try {
            [IO.File]::WriteAllText((Join-Path $repository 'mods/ExampleMod/upstream.txt'), "new`n", [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $repository 'outside.txt'), "changed`n", [Text.UTF8Encoding]::new($false))
            & git -C $repository add --all
            $LASTEXITCODE | Should -Be 0

            { & $module {
                    param($worktree)
                    Assert-StagedCheckpointBoundary -WorkingDirectory $worktree -Checkpoint 'C1' -AllowedRoot 'mods/ExampleMod'
                } $repository } | Should -Throw '*C1 staged path is outside its allowlist: outside.txt*'

            & git -C $repository reset --quiet HEAD -- outside.txt
            { & $module {
                    param($worktree)
                    Assert-StagedCheckpointBoundary -WorkingDirectory $worktree -Checkpoint 'C1' -AllowedRoot 'mods/ExampleMod'
                } $repository } | Should -Not -Throw
        }
        finally {
            Remove-Module $module -Force
        }

        $buildText = $buildFunction.Extent.Text
        foreach ($checkpoint in @('C1', 'C2', 'C3', 'F')) {
            $buildText | Should -Match ("Assert-StagedCheckpointBoundary[^`r`n]+-Checkpoint '$checkpoint'")
        }
        ([regex]::Matches($buildText, 'Assert-StagedCheckpointBoundary')).Count | Should -Be 4
    }

    # Scenario: A checkpoint has no targets, an ordinal mixed-case target set, or a historical Schema 14 ordering.
    # Purpose: Preserve null trees and verify the same immutable path contract in the writer and candidate gate.
    It 'UnitT201_ReconstructsImmutableCheckpointReasons: <Case>' -ForEach @(
        @{ Case = 'not applicable'; Schema = 14; Mode = 'none'; Paths = @() }
        @{ Case = 'ordinal paths'; Schema = 15; Mode = 'zh-tw'; Paths = @('mods/D/scripts/B_localization.lua', 'mods/D/scripts/a_localization.lua') }
        @{ Case = 'stored legacy order'; Schema = 14; Mode = 'zh-tw'; Paths = @('mods/D/scripts/a_localization.lua', 'mods/D/scripts/B_localization.lua') }
    ) {
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $reasonFunction = @($ast.FindAll({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'New-CheckpointReason'
        }, $true))[0]
        $reasonFunction | Should -Not -BeNullOrEmpty
        $gateAst = [Management.Automation.Language.Parser]::ParseFile($validatorPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $gateFunctions = $gateAst.FindAll({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
                $node.Name -in @('Assert-CheckpointReasonIntegrity', 'ConvertTo-InvariantString', 'Get-ContractSha256')
        }, $true).Extent.Text
        $moduleSource = @'
function Get-Sha256Bytes {
    param([byte[]] $Bytes)
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
}
function Get-FileSha256 { param([string] $Path) 'a' * 64 }
function Assert-NoReparsePath { param($Path, $Root, $Label) $Path }
function Invoke-GitCheck { param($WorkingDirectory, $Arguments) @{ output = 'tree' } }
function Get-SourceTupleContractSha256 {
    param([Collections.IDictionary] $Contract)
    Get-Sha256Bytes -Bytes ([Text.UTF8Encoding]::new($false).GetBytes(($Contract | ConvertTo-Json -Depth 20 -Compress)))
}
'@ + "`n" + $reasonFunction.Extent.Text + "`n" + ($gateFunctions -join "`n")
        $module = New-Module -ArgumentList (Join-Path $skillRoot 'scripts/PathSafety.psm1'), $moduleSource -ScriptBlock {
            param($PathSafetyModule, $Source)
            Import-Module $PathSafetyModule -Scope Local
            . ([scriptblock]::Create($Source))
        }
        $manifestPath = Join-Path $TestDrive 'localization-manifest.json'
        $manifestMode = if ($Schema -ge 15 -and $Mode -eq 'zh-tw') { 'zh-tw-workset' } else { $Mode }
        [IO.File]::WriteAllText($manifestPath, (ConvertTo-Json -InputObject @{ mode = $manifestMode }))
        $targetJson = ConvertTo-Json -InputObject @($Paths) -Compress
        $targetSha = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
            [Text.UTF8Encoding]::new($false).GetBytes($targetJson))).ToLowerInvariant()
        $state = [ordered]@{
            schemaVersion = $Schema
            localizationMode = $Mode
            evidenceTargetPaths = $Paths
            evidenceTargetPathsSha256 = $targetSha
            localizationManifestPath = $manifestPath
            repositoryRoot = $TestDrive
            stageTimings = @{ localization = @{ artifactSha256 = 'a' * 64 } }
        }

        $tree = if ($Mode -eq 'zh-tw') { 'tree' }
        $status = if ($Mode -eq 'zh-tw') { 'committed' } else { 'not-applicable' }
        $code = if ($Mode -eq 'zh-tw') { 'upstream-localization-unchanged' } else { 'localization-not-applicable' }
        $reason = & $module { param($value, $tree) New-CheckpointReason -State $value -Checkpoint C2 -ParentTreeOid $tree -TreeOid $tree } $state $tree
        $reason.parentTreeOid | Should -BeExactly $tree
        $reason.treeOid | Should -BeExactly $tree
        $expectedContract = [ordered]@{
            checkpoint = 'C2'; code = $code; disposition = 'KEEP'; localizationMode = $Mode
            parentTreeOid = $tree; treeOid = $tree; targetPathsSha256 = $targetSha; targetPathCount = $Paths.Count
            localizationManifestSha256 = 'a' * 64
        }
        $expectedSha = & $module { param($contract) Get-SourceTupleContractSha256 -Contract $contract } $expectedContract
        $reason.contractSha256 | Should -BeExactly $expectedSha
        $c3Reason = & $module { param($value, $tree) New-CheckpointReason -State $value -Checkpoint C3 -ParentTreeOid $tree -TreeOid $tree } $state $tree
        $chain = @{
            c2Reason = $reason; c3Reason = $c3Reason; c2Status = $status; c3Status = $status
            c2Oid = $tree; c3Oid = $tree; c2TreeOid = $tree; c3TreeOid = $tree
        }
        & $module { param($value, $chain) Assert-CheckpointReasonIntegrity -State $value -Chain $chain -Worktree $value.repositoryRoot } $state $chain |
            Should -Match 'independently reconstructed'

        $state.evidenceTargetPathsSha256 = '0' * 64
        { & $module { param($value, $tree) New-CheckpointReason -State $value -Checkpoint C2 -ParentTreeOid $tree -TreeOid $tree } $state $tree } |
            Should -Throw '*immutable localization target contract*'
    }

    # Scenario: An approved span uses the uppercase SHA-256 spelling emitted by Get-FileHash.
    # Purpose: Both consumers accept the same digest while still rejecting a different digest.
    It 'UnitT202_AcceptsUppercaseApprovedSpanDigest: <Consumer>' -ForEach @(
        @{ Consumer = 'runner' }
        @{ Consumer = 'candidate gate' }
    ) {
        $functionNames = @('Get-Sha256Bytes', 'Copy-ByteRangeWithHeartbeat')
        if ($Consumer -eq 'runner') {
            $path = $runnerPath
            $functionNames += @('Invoke-ApprovedSpans', 'Write-MemoryByteRangeWithHeartbeat')
        }
        else {
            $path = $validatorPath
            $functionNames += 'Test-ApprovedSpanCandidate'
        }
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $functions = $ast.FindAll({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -in $functionNames
        }, $true).Extent.Text
        $stubs = @'
function Invoke-Heartbeat {}
function Update-ActiveReservationHeartbeat { param([switch] $Force) }
function Update-ActiveSharedCoordinationHeartbeat { param([switch] $Force) }
'@
        $module = New-Module -ScriptBlock ([scriptblock]::Create($stubs + "`n" + ($functions -join "`n")))
        $indexed = [Text.Encoding]::UTF8.GetBytes('Hello')
        $merged = [Text.Encoding]::UTF8.GetBytes('World')
        $span = @{ startByte = 0; length = 5; oldSha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($indexed));
            replacementBase64 = [Convert]::ToBase64String($merged) }
        $verify = if ($Consumer -eq 'runner') {
            { param($indexed, $merged, $span) [Text.Encoding]::UTF8.GetString((Invoke-ApprovedSpans $indexed @($span))) -ceq 'World' }
        }
        else { { param($indexed, $merged, $span) Test-ApprovedSpanCandidate $indexed $merged @($span) } }
        & $module $verify $indexed $merged $span | Should -BeTrue
        $span.oldSha256 = '0' * 64
        { & $module $verify $indexed $merged $span } | Should -Throw '*oldSha256 does not match indexed bytes*'
    }

    # Scenario: build-commits failed after C1 and state retained the exact C1 OID and tree.
    # Purpose: Resume the same generation from C1 only when HEAD still matches the recorded checkpoint tuple.
    It 'UnitT182_ResumesTheRecordedC1PartialCheckpoint' {
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        $functionAst = $ast.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Get-BuildCommitsResumeCheckpoint'
        }, $true)
        $functionAst | Should -Not -BeNullOrEmpty
        $module = New-Module -ScriptBlock ([scriptblock]::Create($functionAst.Extent.Text))
        $c0 = '0' * 40
        $c1 = '1' * 40
        $c0Tree = 'a' * 40
        $c1Tree = 'b' * 40
        $state = [ordered]@{ evidenceChain = [ordered]@{
            c0Oid = $c0; c0TreeOid = $c0Tree; c1Oid = $c1; c1TreeOid = $c1Tree
            c2Oid = $null; c2TreeOid = $null; c3Oid = $null; c3TreeOid = $null; fOid = $null; fTreeOid = $null
        } }

        (& $module { param($value, $head, $tree) Get-BuildCommitsResumeCheckpoint -State $value -HeadOid $head -HeadTreeOid $tree } `
            $state $c1 $c1Tree) | Should -Be 'c1'
        { & $module { param($value, $head, $tree) Get-BuildCommitsResumeCheckpoint -State $value -HeadOid $head -HeadTreeOid $tree } `
                $state $c1 ('c' * 40) } | Should -Throw '*partial checkpoint tree*'
    }

    # Scenario: build-commits failed after C3 and state retained the exact C1/C2/C3 chain.
    # Purpose: Continue with metadata and evidence generation without creating duplicate C1/C2/C3 commits.
    It 'UnitT183_ResumesTheRecordedC3PartialCheckpoint' {
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        $functionAst = $ast.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Get-BuildCommitsResumeCheckpoint'
        }, $true)
        $functionAst | Should -Not -BeNullOrEmpty
        $module = New-Module -ScriptBlock ([scriptblock]::Create($functionAst.Extent.Text))
        $state = [ordered]@{ evidenceChain = [ordered]@{
            c0Oid = '0' * 40; c0TreeOid = 'a' * 40; c1Oid = '1' * 40; c1TreeOid = 'b' * 40
            c2Oid = '2' * 40; c2TreeOid = 'c' * 40; c3Oid = '3' * 40; c3TreeOid = 'd' * 40
            fOid = $null; fTreeOid = $null
        } }

        (& $module { param($value) Get-BuildCommitsResumeCheckpoint -State $value -HeadOid ('3' * 40) -HeadTreeOid ('d' * 40) } $state) |
            Should -Be 'c3'
    }

    # Scenario: a failed partial attempt is followed by a deterministic same-run success.
    # Purpose: Preserve the failed timing record instead of overwriting it when the resumed attempt passes.
    It 'UnitT184_PreservesFailedAttemptHistoryAfterSuccessfulResume' {
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        $functionAst = $ast.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Get-StageAttemptHistory'
        }, $true)
        $functionAst | Should -Not -BeNullOrEmpty
        $module = New-Module -ScriptBlock ([scriptblock]::Create($functionAst.Extent.Text))
        $failed = [ordered]@{ attempt = 1; result = 'failed'; partialCheckpoint = 'c1' }
        $timing = [ordered]@{ attempt = 1; result = 'failed'; attempts = @($failed) }
        $history = @(& $module { param($value) Get-StageAttemptHistory -Timing $value } $timing)

        $history.Count | Should -Be 1
        $history[0].result | Should -Be 'failed'
        $history[0].partialCheckpoint | Should -Be 'c1'
        $runner = Get-Content -LiteralPath $runnerPath -Raw
        $runner | Should -Match 'recoveryDisposition'
        $runner | Should -Match 'same-run-checkpoint-resume'
    }

    # Scenario: a state-mutating resume presents a pin whose bytes no longer equal the run-local pin receipt.
    # Purpose: Reject package drift before any completed-stage receipt can be reused.
    It 'UnitT185_RejectsRunLocalPinContentDrift' {
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        $functionAst = $ast.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Assert-RunLocalSkillPinRecord'
        }, $true)
        $functionAst | Should -Not -BeNullOrEmpty
        $module = New-Module -ScriptBlock ([scriptblock]::Create($functionAst.Extent.Text))
        $pin = [ordered]@{
            repository = 'https://github.com/SyuanTsai/Skill-Darktide-Translate.git'
            requestedRef = 'test-fixture'
            resolvedCommit = '1' * 40; resolvedVersion = '0.3.1'; contentSha256 = 'a' * 64; pinSha256 = 'b' * 64
        }
        $state = [ordered]@{
            workflowSourceRepository = $pin.repository; workflowRef = $pin.requestedRef; workflowCommitOid = $pin.resolvedCommit
            workflowSourceVersion = $pin.resolvedVersion; workflowSourceContentSha256 = $pin.contentSha256
            workflowSourcePinSha256 = $pin.pinSha256
        }

        { & $module { param($value, $record) Assert-RunLocalSkillPinRecord -State $value -PinRecord $record -ActualPinSha256 ('c' * 64) } `
                $state $pin } | Should -Throw '*Skill package drift*pin bytes*'
    }

    # Scenario: installed package metadata reports the same version but a different immutable commit from the run.
    # Purpose: Treat commit identity as authoritative and never migrate the old run pin to the current package.
    It 'UnitT186_RejectsTheSameVersionFromADifferentCommit' {
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        $functionAst = $ast.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Assert-RunLocalSkillPinRecord'
        }, $true)
        $module = New-Module -ScriptBlock ([scriptblock]::Create($functionAst.Extent.Text))
        $pin = [ordered]@{
            repository = 'https://github.com/SyuanTsai/Skill-Darktide-Translate.git'
            requestedRef = 'test-fixture'
            resolvedCommit = '2' * 40; resolvedVersion = '0.3.1'; contentSha256 = 'a' * 64; pinSha256 = 'b' * 64
        }
        $state = [ordered]@{
            workflowSourceRepository = $pin.repository; workflowRef = $pin.requestedRef; workflowCommitOid = '1' * 40
            workflowSourceVersion = $pin.resolvedVersion; workflowSourceContentSha256 = $pin.contentSha256
            workflowSourcePinSha256 = $pin.pinSha256
        }

        { & $module { param($value, $record) Assert-RunLocalSkillPinRecord -State $value -PinRecord $record -ActualPinSha256 $record.pinSha256 } `
                $state $pin } | Should -Throw '*Skill package drift*commit*'
    }

    # Scenario: a caller resumes a completed stage under the identical immutable package pin.
    # Purpose: Verify the pin before writer acquisition and again inside the completed-stage fast path while retaining idempotency.
    It 'UnitT187_PreflightsTheIdenticalPinBeforeWriterAndCompletedReceiptReuse' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw
        $completedFunctionStart = $runner.IndexOf('function Get-CompletedStageResult', [StringComparison]::Ordinal)
        $completedFunctionEnd = $runner.IndexOf('function Assert-LockOwner', $completedFunctionStart, [StringComparison]::Ordinal)
        $completedFunction = $runner.Substring($completedFunctionStart, $completedFunctionEnd - $completedFunctionStart)
        $completedFunction | Should -Match 'Assert-RunLocalSkillPackage -State \$State'
        $resumePreflightIndex = $runner.IndexOf('Assert-RunLocalSkillPackage -State $state', $runner.IndexOf("elseif (`$Command -eq 'run')", [StringComparison]::Ordinal), [StringComparison]::Ordinal)
        $writerIndex = $runner.IndexOf('Ensure-RunWriterLock -State $state', $runner.IndexOf("elseif (`$Command -eq 'run')", [StringComparison]::Ordinal), [StringComparison]::Ordinal)
        $resumePreflightIndex | Should -BeGreaterOrEqual 0
        $writerIndex | Should -BeGreaterThan $resumePreflightIndex
    }

    # Scenario: package drift is detected after a writer was acquired but before a completed receipt is reused.
    # Purpose: Report the drift while preserving the old run state, source, lock identity, and immutable pin evidence.
    It 'UnitT188_DoesNotWritePackageDriftIntoThePinnedRunState' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw
        $runner | Should -Match '(?s)catch \{.*?\$isPackageDrift.*?if \(-not \$isPackageDrift -and \$writerLease'
    }

    # Scenario: a pre-0.3 Schema 14 run has no run-local pin and presents its recorded authoring-reference tuple.
    # Purpose: Preserve legacy compatibility only when the installed Workflow and Review Baseline still match that tuple.
    It 'UnitT189_ValidatesTheLegacySchema14AuthoringTupleWithoutMigratingIt' {
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        $functionAst = $ast.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Assert-LegacySchema14SkillPackageRecord'
        }, $true)
        $functionAst | Should -Not -BeNullOrEmpty
        $module = New-Module -ScriptBlock ([scriptblock]::Create($functionAst.Extent.Text))
        $integrity = [ordered]@{
            result = 'passed'
            authoringSourceCommit = '1' * 40
            workflow = [ordered]@{ originalPath = 'AI Prompt/workflow.md'; gitBlobOid = '2' * 40; sha256 = 'a' * 64 }
            reviewBaseline = [ordered]@{ originalPath = 'AI Prompt/review.md'; gitBlobOid = '3' * 40; sha256 = 'b' * 64 }
        }
        $state = [ordered]@{
            schemaVersion = 14
            workflowCommitOid = $integrity.authoringSourceCommit
            workflowPath = $integrity.workflow.originalPath
            workflowBlobOid = $integrity.workflow.gitBlobOid
            workflowSha256 = $integrity.workflow.sha256
            reviewBaselinePath = $integrity.reviewBaseline.originalPath
            reviewBaselineBlobOid = $integrity.reviewBaseline.gitBlobOid
            reviewBaselineSha256 = $integrity.reviewBaseline.sha256
        }

        (& $module { param($value, $record) Assert-LegacySchema14SkillPackageRecord -State $value -Integrity $record } `
            $state $integrity).result | Should -Be 'legacy-schema-14'
        $state.workflowCommitOid = '4' * 40
        { & $module { param($value, $record) Assert-LegacySchema14SkillPackageRecord -State $value -Integrity $record } `
                $state $integrity } | Should -Throw '*legacy Schema 14 authoring reference tuple*'
    }

    # Scenario: Schema 15 pauses after it has started localization because AI decisions are still required.
    # Purpose: Preserve that waiting attempt and clear the active stage context so same-run resume has complete timing evidence.
    It 'UnitT190_RecordsWaitingInputAsAResumableStageAttempt' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw
        $runner | Should -Match 'function Suspend-Stage'
        $localizationStart = $runner.IndexOf('function Invoke-LocalizationWorkset', [StringComparison]::Ordinal)
        $localizationEnd = $runner.IndexOf('function Invoke-Localization', $localizationStart + 1, [StringComparison]::Ordinal)
        $localizationFunction = $runner.Substring($localizationStart, $localizationEnd - $localizationStart)
        ([regex]::Matches($localizationFunction, 'Suspend-Stage -State \$State -Context \$stage')).Count | Should -Be 2
        $localizationFunction | Should -Match "-Result 'waiting-input'"
    }

    # Scenario: A PR keeps the immutable F head but its evidence summary body is stale or externally edited.
    # Purpose: Reject Review completion unless the remote PR body still carries the current Gate/evidence tuple.
    It 'UnitT191_RevalidatesTheRemotePrEvidenceSummary' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw
        $validator = Get-Content -LiteralPath $validatorPath -Raw
        $assertStart = $runner.IndexOf('function Assert-PublishedPrAtF', [StringComparison]::Ordinal)
        $assertEnd = $runner.IndexOf('function Invoke-Publish', $assertStart, [StringComparison]::Ordinal)
        $assertFunction = $runner.Substring($assertStart, $assertEnd - $assertStart)
        $assertFunction | Should -Match "headRefOid,body"
        $assertFunction | Should -Match 'Get-PrBody -State \$State'
        $assertFunction | Should -Match 'Published PR evidence summary body changed'
        $runner | Should -Match '(?s)pr'', ''edit''.*?--body'', \$updatedBody.*?Assert-PublishedPrAtF -State \$State'
        $validator | Should -Match 'function Assert-PrBodyEvidenceSummary'
        $validator | Should -Match "Add-ReviewCheck -Name 'pr-evidence-summary'"
    }

    It 'UnitT191A_AppendsApiTranslationSummaryOnlyWhenPresent' {
        $module = New-RunnerFunctionModuleForTest -Names @('Get-PrBody', 'Assert-NoReparsePath')
        $state = @{ schemaVersion = 14; runRoot = $TestDrive; localizationFiles = @(); securityOverrides = @() }
        $summaryPath = Join-Path $TestDrive 'api-summary.md'
        (& $module { param($s) Get-PrBody -State $s } $state) | Should -Not -Match '## API 翻譯'
        @('## Claude API 臺灣繁中翻譯', '', 'Approved items: 2') | Set-Content -LiteralPath $summaryPath
        (& $module { param($s) Get-PrBody -State $s } $state) |
            Should -Match '(?m)^## API 翻譯\r?\n\r?\n### Claude API 臺灣繁中翻譯\r?\n\r?\nApproved items: 2$'
    }

    # Scenario: The evidence receipt claims that the coordinator checked every changed-path boundary.
    # Purpose: Require reconstructible range/allowlist evidence instead of accepting a self-asserted passed string.
    It 'UnitT192_ReconstructsCoordinatorChangedPathAllowlists' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw
        $validator = Get-Content -LiteralPath $validatorPath -Raw

        $runner | Should -Match 'function Assert-EvidenceChangedPathAllowlists'
        $runner | Should -Match '\$changedPathVerification\s*=\s*Assert-EvidenceChangedPathAllowlists -State \$State'
        $runner | Should -Match 'changedPathAllowlists\s*=\s*\$changedPathVerification'
        $validator | Should -Match '\$verification\.changedPathAllowlists\.result\s*-cne\s*''passed'''
        $validator | Should -Match 'changedPathAllowlists\.contractSha256'
        $validator | Should -Match 'evidence-generation-receipt coordinator changed-path allowlists changed'
    }

    # Scenario: Review completion is resumed or independently rechecked after Gate artifacts or review content drift.
    # Purpose: Bind the completion decision to the immutable evidence receipt, Candidate Gate SHA, and actionable finding schema.
    It 'UnitT193_RevalidatesImmutableEvidenceAndLocalReviewAtCompletion' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw
        $validator = Get-Content -LiteralPath $validatorPath -Raw
        $reviewStart = $runner.IndexOf('function Invoke-ReviewSnapshot', [StringComparison]::Ordinal)
        $reviewEnd = $runner.IndexOf('function Resolve-InitialState', $reviewStart, [StringComparison]::Ordinal)
        $reviewFunction = $runner.Substring($reviewStart, $reviewEnd - $reviewStart)
        $completionStart = $validator.IndexOf('if ($ReviewCompletion)', [StringComparison]::Ordinal)
        $completionEnd = $validator.IndexOf('$checks = [ordered]@{}', $completionStart, [StringComparison]::Ordinal)
        $completionBlock = $validator.Substring($completionStart, $completionEnd - $completionStart)

        $reviewFunction | Should -Match '(?s)if \(\$completed\).*?Test-ModUpdateCandidate\.ps1.*?-ReviewCompletion'
        $completionBlock | Should -Match "Add-ReviewCheck -Name 'evidence-generation-receipt'"
        $completionBlock | Should -Match 'Assert-EvidenceGenerationReceiptIntegrity -State \$state'
        $completionBlock | Should -Match '\$review\.candidateGateSha256\s*-ne\s*\$state\.candidateGate\.validationReportSha256'
        foreach ($field in @('priority', 'location', 'violatedBaseline', 'evidence', 'consequence', 'disposition')) {
            $completionBlock | Should -Match ([regex]::Escape("'$field'"))
        }
    }

    # Scenario: GitHub accepts no Copilot review request for the current F.
    # Purpose: Record unavailable with failure evidence instead of falsely claiming a request is pending.
    It 'UnitT194_DoesNotCallAFailedExternalReviewRequestPending' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw
        $reviewStart = $runner.IndexOf('function Invoke-ReviewSnapshot', [StringComparison]::Ordinal)
        $reviewEnd = $runner.IndexOf('function Resolve-InitialState', $reviewStart, [StringComparison]::Ordinal)
        $reviewFunction = $runner.Substring($reviewStart, $reviewEnd - $reviewStart)

        $reviewFunction | Should -Match '(?s)\$request\s*=\s*Invoke-Gh.*?if \(\$request\.exitCode -ne 0\).*?status\s*=\s*''unavailable'''
        $reviewFunction | Should -Match 'External Review request failed'
    }

    # Scenario: A source archive adds or changes executable, script, or nested-archive payload bytes.
    # Purpose: Stop before publishing extracted bytes unless an exact archive/path/file-SHA approval exists.
    It 'UnitT195_GatesChangedRiskyArchivePayloads' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw
        $extractStart = $runner.IndexOf('function Invoke-Extract', [StringComparison]::Ordinal)
        $extractEnd = $runner.IndexOf('function Copy-DirectoryBytes', $extractStart, [StringComparison]::Ordinal)
        $extractFunction = $runner.Substring($extractStart, $extractEnd - $extractStart)

        $runner | Should -Match 'function Get-ArchivePayloadRisk'
        $runner | Should -Match 'function Assert-ArchivePayloadSecurity'
        $runner | Should -Match '(?i)\.dll'
        $runner | Should -Match '(?i)nested-archive'
        $runner | Should -Match 'archiveSha256'
        $runner | Should -Match 'fileSha256'
        $extractFunction | Should -Match 'Assert-ArchivePayloadSecurity -State \$State -ExtractedRoot \$temporaryRoot'
        $extractFunction.IndexOf('Assert-ArchivePayloadSecurity', [StringComparison]::Ordinal) |
            Should -BeLessThan $extractFunction.IndexOf('[IO.Directory]::Move', [StringComparison]::Ordinal)
    }

    # Scenario: Risk classification receives known risky content plus Windows ZIP external attributes whose upper word overlaps Unix execute bits.
    # Purpose: Preserve executable/script/archive blocking without treating DOS metadata as Unix executable permissions in either security implementation.
    It 'UnitT196_ClassifiesRiskyPayloadContentAndExtensions' {
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $riskFunction = $ast.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Get-ArchivePayloadRisk'
        }, $true)
        $riskFunction | Should -Not -BeNullOrEmpty
        $module = New-Module -ScriptBlock ([scriptblock]::Create($riskFunction.Extent.Text))

        (& $module { Get-ArchivePayloadRisk -RelativePath 'ExampleMod/payload.dll' -Bytes ([byte[]](1, 2)) }) | Should -Be 'native-executable'
        (& $module { Get-ArchivePayloadRisk -RelativePath 'ExampleMod/nested.zip' -Bytes ([byte[]](1, 2)) }) | Should -Be 'nested-archive'
        (& $module { Get-ArchivePayloadRisk -RelativePath 'ExampleMod/install.ps1' -Bytes ([byte[]](1, 2)) }) | Should -Be 'install-or-system-script'
        (& $module { Get-ArchivePayloadRisk -RelativePath 'ExampleMod/unknown.bin' -Bytes ([byte[]](0x7F, 0x45, 0x4C, 0x46)) }) | Should -Be 'native-executable'
        (& $module { Get-ArchivePayloadRisk -RelativePath 'ExampleMod/localization.lua' -Bytes ([byte[]](1, 2)) }) | Should -BeNullOrEmpty
        (& $module { Get-ArchivePayloadRisk -RelativePath 'ExampleMod/ExampleMod.mod' -Bytes ([byte[]](1, 2)) -ExternalAttributes 0x00080020 }) | Should -BeNullOrEmpty
        (& $module { Get-ArchivePayloadRisk -RelativePath 'ExampleMod/tool' -Bytes ([byte[]](1, 2)) -ExternalAttributes 0x81ED0000 }) | Should -Be 'native-executable'
        (& $module { Get-ArchivePayloadRisk -RelativePath 'ExampleMod/tool' -Bytes ([byte[]](1, 2)) -ExternalAttributes 0x01ED0000 }) | Should -Be 'native-executable'

        $validatorTokens = $null
        $validatorParseErrors = $null
        $validatorAst = [Management.Automation.Language.Parser]::ParseFile($validatorPath, [ref]$validatorTokens, [ref]$validatorParseErrors)
        @($validatorParseErrors).Count | Should -Be 0
        $validatorRiskFunction = $validatorAst.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Get-ArchivePayloadRisk'
        }, $true)
        $validatorRiskFunction | Should -Not -BeNullOrEmpty
        $validatorModule = New-Module -ScriptBlock ([scriptblock]::Create($validatorRiskFunction.Extent.Text))
        (& $validatorModule { Get-ArchivePayloadRisk -RelativePath 'ExampleMod/ExampleMod.mod' -Bytes ([byte[]](1, 2)) -ExternalAttributes 0x00080020 }) | Should -BeNullOrEmpty
        (& $validatorModule { Get-ArchivePayloadRisk -RelativePath 'ExampleMod/tool' -Bytes ([byte[]](1, 2)) -ExternalAttributes 0x81ED0000 }) | Should -Be 'native-executable'
        (& $validatorModule { Get-ArchivePayloadRisk -RelativePath 'ExampleMod/tool' -Bytes ([byte[]](1, 2)) -ExternalAttributes 0x01ED0000 }) | Should -Be 'native-executable'
    }

    It 'UnitT197_ImportsSecurityApprovalAsAnAuditedRunArtifact' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw
        $runner | Should -Match '\[string\]\s*\$SecurityOverridePath'
        $runner | Should -Match 'function Import-SecurityOverrides'
        $runner | Should -Match 'security-overrides\.json'
        $runner | Should -Match 'runId'
        $runner | Should -Match 'archiveSha256'
        $runner | Should -Match '(?s)function Invoke-Extract.*?Import-SecurityOverrides -State \$State -Path \$SecurityOverridePath.*?Assert-ArchivePayloadSecurity'
    }

    It 'UnitT198_IndependentlyReconstructsRiskyPayloadApprovalAtTheCandidateGate' {
        $validator = Get-Content -LiteralPath $validatorPath -Raw
        $validator | Should -Match 'function Get-ArchivePayloadRisk'
        $validator | Should -Match 'function Assert-ArchivePayloadSecurityIntegrity'
        $validator | Should -Match "Add-ValidationCheck -Name 'security-payload'"
        $validator | Should -Match 'securityOverrideReceipt'
        $validator | Should -Match 'approved-exact-tuple'
        $validator | Should -Match 'unchanged-from-c0'
    }

    It 'UnitT199_ReconstructsEveryExternalReviewTerminalObservation' {
        $validator = Get-Content -LiteralPath $validatorPath -Raw
        $completionStart = $validator.IndexOf('if ($ReviewCompletion)', [StringComparison]::Ordinal)
        $completionEnd = $validator.IndexOf('$checks = [ordered]@{}', $completionStart, [StringComparison]::Ordinal)
        $completionBlock = $validator.Substring($completionStart, $completionEnd - $completionStart)
        $completionBlock | Should -Match 'switch \(\[string\]\$state\.externalReview\.status\)'
        foreach ($field in @('requestEvidence', 'reviewId', 'reviewerLogin', 'submittedAt', 'reviewCommitOid', 'snapshotAt', 'verifiedAt', 'reason')) {
            $completionBlock | Should -Match ([regex]::Escape($field))
        }
        $completionBlock | Should -Match 'External Review head does not equal F'
    }

    It 'UnitT202_RendersAndValidatesExactSecurityApprovalEvidenceInThePrBody' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw
        $validator = Get-Content -LiteralPath $validatorPath -Raw
        $runner | Should -Match '\$securityOverrideSummary'
        $runner | Should -Match 'archiveSha256=.*relativePath=.*fileSha256='
        $runner | Should -Match 'Security override receipt SHA-256'
        $validator | Should -Match 'Security override receipt SHA-256'
    }

    # Scenario: A build resumes after extraction while its exact risky-payload approval evidence may have drifted.
    # Purpose: Re-run the independent payload-security verifier before any checkpoint commit can be created or resumed.
    It 'UnitT203_RevalidatesPayloadSecurityBeforeCheckpointCommits' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw
        $validator = Get-Content -LiteralPath $validatorPath -Raw
        $buildStart = $runner.IndexOf('function Invoke-BuildCommits', [StringComparison]::Ordinal)
        $buildEnd = $runner.IndexOf('function Invoke-Validate', $buildStart, [StringComparison]::Ordinal)
        $buildFunction = $runner.Substring($buildStart, $buildEnd - $buildStart)

        $validator | Should -Match '\[switch\]\s*\$SecurityPayloadOnly'
        $validator | Should -Match 'precommit-security-validation\.json'
        $validator | Should -Match "Add-ValidationCheck -Name 'precommit-security-validation'"
        $validator | Should -Match 'securityPrecommitValidationSha256'
        $buildFunction | Should -Match '(?s)Test-ModUpdateCandidate\.ps1.*?-SecurityPayloadOnly'
        $buildFunction.IndexOf('-SecurityPayloadOnly', [StringComparison]::Ordinal) |
            Should -BeLessThan $buildFunction.IndexOf("@('commit'", [StringComparison]::Ordinal)
    }

    # Scenario: Review completion or its completed-stage fast path is resumed after feedback evidence changes.
    # Purpose: Bind the local Review and independent completion decision to one immutable PR feedback snapshot artifact.
    It 'UnitT204_BindsReviewCompletionToTheImmutableFeedbackSnapshot' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw
        $validator = Get-Content -LiteralPath $validatorPath -Raw

        $runner | Should -Match 'reviewSnapshot\s*=\s*\[ordered\]'
        $runner | Should -Match 'feedbackSnapshotSha256'
        $validator | Should -Match "Add-ReviewCheck -Name 'feedback-snapshot'"
        $validator | Should -Match 'review-snapshot\.json'
        $validator | Should -Match '\$review\.feedbackSnapshotSha256'
        $validator | Should -Match 'Feedback snapshot SHA-256 changed'
        $validator | Should -Match 'Local review predates the immutable feedback snapshot'
    }

    # Scenario: A non-localization run can still have security, metadata, or evidence feedback on its PR.
    # Purpose: Capture PR feedback for local Review even when optional external localization Review is not applicable.
    It 'UnitT205_CapturesPrFeedbackWhenLocalizationModeIsNone' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw
        $reviewStart = $runner.IndexOf('function Invoke-ReviewSnapshot', [StringComparison]::Ordinal)
        $reviewEnd = $runner.IndexOf('function Resolve-InitialState', $reviewStart, [StringComparison]::Ordinal)
        $reviewFunction = $runner.Substring($reviewStart, $reviewEnd - $reviewStart)

        $viewIndex = $reviewFunction.IndexOf("'headRefOid,reviews,reviewRequests,comments'", [StringComparison]::Ordinal)
        $noneIndex = $reviewFunction.IndexOf('[string]::Equals($State.localizationMode, ''none'')', [StringComparison]::Ordinal)
        $viewIndex | Should -BeGreaterOrEqual 0
        $noneIndex | Should -BeGreaterThan $viewIndex
        $reviewFunction | Should -Match 'reviewThreads\(first:100\)'
        $reviewFunction | Should -Match '\$snapshot\[''reviewThreads''\]\s*='
        $reviewFunction | Should -Match 'Review feedback snapshot exceeds the bounded thread capacity'
    }

    # Scenario: An untrusted ZIP reaches the documented high-entry boundary without any file/ancestor collision.
    # Purpose: Keep collision validation proportional to path depth instead of comparing every entry with every other entry.
    It 'UnitT206_IndexesArchiveAncestorPrefixesInLinearSpace' {
        $scriptRoot = Split-Path -Parent $runnerPath
        Import-Module (Join-Path $scriptRoot 'PathSafety.psm1') -Force
        . (Join-Path $scriptRoot 'DesktopArchive.ps1')
        function New-UnitT206Entries([int] $Count) {
            @(for ($index = 0; $index -lt $Count; $index++) {
                @{path="ExampleMod/dir-$index/file.lua"; directory=$false; externalAttributes=0; size=0; compressedSize=0}
            })
        }
        # Observation-only sink: production leaves it undefined (no-op); here it records the prefix-index work counters.
        $global:DarktideObservationSink = [Collections.Generic.List[object]]::new()
        try {
            Assert-DesktopArchiveManifest (New-UnitT206Entries 2500)
            $stopwatch = [Diagnostics.Stopwatch]::StartNew()
            Assert-DesktopArchiveManifest (New-UnitT206Entries 5000)
            $stopwatch.Stop()
            $indexObservations = @($global:DarktideObservationSink | Where-Object event -eq 'archive-prefix-index')
        }
        finally { Remove-Variable -Name DarktideObservationSink -Scope Global -ErrorAction SilentlyContinue }

        # Deterministic form of the linear bound: every entry has depth 3, so the indexer must consult the prefix index
        # exactly once per path component (3N probes) and hold exactly the N+N+1 distinct prefixes. Doubling N must
        # exactly double both counts; a quadratic indexer (rescanning earlier entries or prefixes) cannot satisfy this.
        $indexObservations.Count | Should -Be 2
        $counters = foreach ($observation in $indexObservations) {
            $fields = @{}
            foreach ($pair in $observation.detail.Split(';')) {
                $name, $value = $pair.Split('=', 2)
                $fields[$name] = [int64]$value
            }
            $fields
        }
        foreach ($counter in $counters) {
            $counter.probes | Should -Be (3 * $counter.entries) -Because 'each path component costs one prefix-index probe'
            $counter.prefixes | Should -Be (2 * $counter.entries + 1) -Because 'the index holds only the distinct prefixes'
        }
        $counters[0].entries | Should -Be 2500
        $counters[1].entries | Should -Be 5000
        $counters[1].probes | Should -Be (2 * $counters[0].probes) -Because 'prefix-index work must grow linearly with entries'
        $counters[1].prefixes | Should -Be (2 * $counters[0].prefixes - 1) -Because 'prefix-index space must grow linearly with entries'

        # CI keeps the original 3 s bound; local hosts under full-suite load keep only a hang detector.
        $wallClockLimitSeconds = if (Test-StrictContinuousIntegration) { 3 } else { 60 }
        $stopwatch.Elapsed.TotalSeconds | Should -BeLessThan $wallClockLimitSeconds
    }

    # Scenario: A refactor swaps the hashed prefix lookup for a scan of the index; probe counters still report 3N.
    # Purpose: Pin the per-component prefix membership test to an O(1) hashed lookup, independent of counters and timing.
    It 'UnitT206b_LooksUpArchivePrefixesByHashWithoutEnumeratingTheIndex' {
        $archivePath = Join-Path (Split-Path -Parent $runnerPath) 'DesktopArchive.ps1'
        $tokens = $null
        $parseErrors = $null
        $archiveAst = [Management.Automation.Language.Parser]::ParseFile($archivePath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $manifestAst = $archiveAst.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Assert-DesktopArchiveManifest'
        }, $true)
        $manifestAst | Should -Not -BeNullOrEmpty

        # The prefix index is the pair of hashed dictionaries keyed by normalized prefix.
        $indexNames = @('names', 'directories')
        foreach ($indexName in $indexNames) {
            $manifestAst.Extent.Text | Should -Match ('\${0}\s*=\s*\[Collections\.Generic\.Dictionary\[string,\w+\]\]::new\(\[StringComparer\]::OrdinalIgnoreCase\)' -f $indexName)
        }
        $componentLoops = @($manifestAst.FindAll({
            param($node)
            $node -is [Management.Automation.Language.ForStatementAst] -and $node.Condition.Extent.Text -match '\$parts\.Length'
        }, $true))
        $componentLoops.Count | Should -Be 1
        $componentLoop = $componentLoops[0].Body

        # (a) The membership test is a hashed lookup on the index: the loop branches on $names.ContainsKey($key).
        $membershipTests = @($componentLoop.FindAll({
            param($node)
            if ($node -isnot [Management.Automation.Language.IfStatementAst]) { return $false }
            $condition = $node.Clauses[0].Item1
            $expression = if ($condition -is [Management.Automation.Language.PipelineAst] -and $condition.PipelineElements.Count -eq 1 -and
                $condition.PipelineElements[0] -is [Management.Automation.Language.CommandExpressionAst]) {
                $condition.PipelineElements[0].Expression
            }
            $expression -is [Management.Automation.Language.InvokeMemberExpressionAst] -and
                $expression.Expression -is [Management.Automation.Language.VariableExpressionAst] -and
                $expression.Expression.VariablePath.UserPath -eq 'names' -and
                $expression.Member.Value -in @('ContainsKey', 'TryGetValue') -and
                $expression.Arguments.Count -ge 1 -and $expression.Arguments[0].Extent.Text -eq '$key'
        }, $true))
        $membershipTests.Count | Should -Be 1 -Because 'the per-component prefix membership test must be $names.ContainsKey($key) or TryGetValue'

        # (b) Inside the loop, every use of an index variable must be an O(1) keyed operation. This rejects .Keys, .Values,
        # .GetEnumerator(), foreach over the index, pipelines, Where-Object/ForEach-Object, -in/-contains, and aliasing.
        $allowedMembers = @('ContainsKey', 'TryGetValue', 'Add', 'Remove')
        $indexUses = @($componentLoop.FindAll({
            param($node)
            $node -is [Management.Automation.Language.VariableExpressionAst] -and $node.VariablePath.UserPath -in $indexNames
        }, $true))
        $indexUses.Count | Should -BeGreaterThan 0
        foreach ($use in $indexUses) {
            $parent = $use.Parent
            $isKeyedCall = $parent -is [Management.Automation.Language.InvokeMemberExpressionAst] -and
                [object]::ReferenceEquals($parent.Expression, $use) -and -not $parent.Static -and
                $parent.Member -is [Management.Automation.Language.StringConstantExpressionAst] -and
                $parent.Member.Value -in $allowedMembers
            $isIndexer = $parent -is [Management.Automation.Language.IndexExpressionAst] -and
                [object]::ReferenceEquals($parent.Target, $use)
            ($isKeyedCall -or $isIndexer) |
                Should -BeTrue -Because "prefix-index use '$($parent.Extent.Text)' must be a keyed O(1) operation, not an enumeration"
        }
        $componentLoop.Extent.Text | Should -Not -Match '(?i)\.(Keys|Values|GetEnumerator)\b|Where-Object|ForEach-Object|-(?:[ci])?(?:not)?(?:in|contains)\b'
    }

    # Scenario: Evidence generation has been consolidated into the bounded batch implementation.
    # Purpose: Prevent a second unused Git evidence implementation from drifting away from the audited path.
    It 'UnitT207_UsesOnlyTheBoundedGitEvidenceImplementation' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw

        $runner | Should -Not -Match 'function New-GitEvidenceFile'
        ([regex]::Matches($runner, 'New-GitEvidenceBatch')).Count | Should -Be 2
    }

    # Scenario: Archive and candidate manifests may each contain up to the documented 100,000 payload files.
    # Purpose: Prevent repeated PowerShell array copies from reintroducing quadratic work after ZIP validation.
    It 'UnitT208_UsesLinearCollectionsForHighCardinalityManifestEnumeration' {
        $runner = Get-Content -LiteralPath $runnerPath -Raw
        $validator = Get-Content -LiteralPath $validatorPath -Raw
        $tokens = $null
        $parseErrors = $null
        $runnerAst = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        foreach ($functionName in @('New-Manifest', 'Import-SecurityOverrides', 'New-GitNormalizationManifest', 'New-GitTreeManifest', 'Invoke-Localization')) {
            $functionAst = $runnerAst.Find({
                param($node)
                $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $functionName
            }, $true)
            $functionAst | Should -Not -BeNullOrEmpty
            $functionAst.Extent.Text | Should -Not -Match '\$[A-Za-z][A-Za-z0-9_]*\s*\+=\s*\[ordered\]'
            if ($functionName -ne 'New-Manifest') {
                $functionAst.Extent.Text | Should -Match 'Collections\.Generic\.List\[object\]'
            }
        }
        $validator | Should -Not -Match '\$actual\s*\+=\s*\[ordered\]'
        $validator | Should -Match '\$actual\s*=\s*\[Collections\.Generic\.List\[object\]\]::new\(\)'
    }

    # Scenario: Any immutable source-tuple field differs between state and the run-local package pin.
    # Purpose: Keep every authorization field fail-closed rather than protecting only pin bytes and commit identity.
    It 'UnitT209_RejectsEveryRunLocalSkillSourceTupleMismatch' {
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        $functionAst = $ast.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
                $node.Name -eq 'Assert-RunLocalSkillPinRecord'
        }, $true)
        $module = New-Module -ScriptBlock ([scriptblock]::Create($functionAst.Extent.Text))
        $pin = [ordered]@{
            repository = 'https://github.com/SyuanTsai/Skill-Darktide-Translate.git'
            requestedRef = 'v0.3.2'
            resolvedCommit = '1' * 40
            resolvedVersion = '0.3.2'
            contentSha256 = 'a' * 64
            pinSha256 = 'b' * 64
        }
        $state = [ordered]@{
            workflowSourceRepository = $pin.repository
            workflowRef = $pin.requestedRef
            workflowCommitOid = $pin.resolvedCommit
            workflowSourceVersion = $pin.resolvedVersion
            workflowSourceContentSha256 = $pin.contentSha256
            workflowSourcePinSha256 = $pin.pinSha256
        }
        $mismatches = [ordered]@{
            workflowSourceRepository = 'https://example.invalid/other.git'
            workflowRef = 'other-ref'
            workflowCommitOid = '2' * 40
            workflowSourceVersion = '9.9.9'
            workflowSourceContentSha256 = 'c' * 64
            workflowSourcePinSha256 = 'd' * 64
        }

        foreach ($field in $mismatches.Keys) {
            $changed = $state | ConvertTo-Json -Depth 10 | ConvertFrom-TestJson -AsHashtable
            $changed[$field] = $mismatches[$field]
            { & $module { param($value, $record) Assert-RunLocalSkillPinRecord -State $value -PinRecord $record -ActualPinSha256 $record.pinSha256 } `
                    $changed $pin } | Should -Throw '*Skill package drift*'
        }
    }

    # Scenario: the Candidate Gate retry passes after a failure, or either repair guard remains unsatisfied.
    # Purpose: Restore only the valid publishable checkpoint while preserving all non-eligible states and diagnostics.
    It 'UnitT210_RepairsTheTopLevelStateAfterACandidateGateRetryPasses' {
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        $functionAst = $ast.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
                $node.Name -eq 'Repair-SuccessfulCandidateGateState'
        }, $true)
        $functionAst | Should -Not -BeNullOrEmpty
        $module = New-Module -ScriptBlock ([scriptblock]::Create($functionAst.Extent.Text))
        $state = [ordered]@{
            status = 'failed'
            waitingReason = [ordered]@{ code = 'stale-wait' }
            lastError = [ordered]@{ stage = 'validate'; error = 'first attempt failed' }
            candidateGate = [ordered]@{ status = 'passed' }
            stageTimings = [ordered]@{ validate = [ordered]@{ attempts = @([ordered]@{ result = 'failed' }) } }
        }

        (& $module { param($value) Repair-SuccessfulCandidateGateState -State $value } $state) | Should -BeTrue
        $state.status | Should -Be 'candidate-committed'
        $state.waitingReason | Should -BeNullOrEmpty
        $state.lastError | Should -BeNullOrEmpty
        $state.stageTimings.validate.attempts[0].result | Should -Be 'failed'

        $negativeCases = @(
            [ordered]@{ candidateGateStatus = 'rejected'; status = 'failed' },
            [ordered]@{ candidateGateStatus = 'passed'; status = 'waiting-user' }
        )
        foreach ($case in $negativeCases) {
            $unchangedState = [ordered]@{
                status = $case.status
                waitingReason = [ordered]@{ code = 'keep-wait' }
                lastError = [ordered]@{ stage = 'validate'; error = 'keep-error' }
                candidateGate = [ordered]@{ status = $case.candidateGateStatus }
                stageTimings = [ordered]@{ validate = [ordered]@{ attempts = @([ordered]@{ result = 'failed' }) } }
            }

            (& $module { param($value) Repair-SuccessfulCandidateGateState -State $value } $unchangedState) | Should -BeFalse
            $unchangedState.status | Should -Be $case.status
            $unchangedState.waitingReason.code | Should -Be 'keep-wait'
            $unchangedState.lastError.error | Should -Be 'keep-error'
            $unchangedState.candidateGate.status | Should -Be $case.candidateGateStatus
            $unchangedState.stageTimings.validate.attempts[0].result | Should -Be 'failed'
        }
    }

    # Scenario: A normalization path is exact, a unique case-only variant, untracked, case-sensitive, or ambiguous under core.ignorecase.
    # Purpose: Preserve exact Git identity, canonicalize only the unique ignore-case case, and fail closed on ambiguous tracked paths.
    # Scenario: Reservation acquisition either retries the same published actor token or observes another generation.
    # Purpose: Make acquisition idempotent only for the exact actor and preserve the established competing-generation result.
    It 'UnitT211_HandlesPublishedReservationAcquisition_<Case>' -ForEach @(
        @{ Case = 'SameOwnerRetry' }
        @{ Case = 'OtherOwnerRejected' }
    ) {
        $tokens = $null; $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $source = ($ast.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Enter-ModReservation' }, $true)).Extent.Text
        $module = New-Module -ArgumentList $source -ScriptBlock {
            param($functionSource)
            $script:owner = $null; $script:writeCount = 0; $script:activeReservationLease = $null
            function Assert-NoReparsePath { param($Path,$Root,$Label,[switch]$AllowMissing) }
            function Get-CurrentProcessIdentity { [ordered]@{ machineName='test-machine'; processId=123; processStartTicks=[int64]456 } }
            function Get-ModReservationActorToken { param($Value) 'a' * 32 }
            function Get-PortablePlatformName { 'windows' }
            function Get-PortableLockPrimitive { 'dotnet-fileshare-none' }
            function Get-UtcTimestamp { [DateTimeOffset]::UtcNow.ToString('o') }
            function Test-ReservationLeaseMatchesOwner { param($Lease,$Owner) $false }
            function Get-ModReservationSnapshot { param($ModLockPath,$Repository)
                if ($null -eq $script:owner) { return [ordered]@{ exists=$false } }
                [ordered]@{ exists=$true; value=$script:owner }
            }
            function Read-ModReservationOwner { param($ModLockPath,$Repository) $script:owner }
            function Write-ModReservationOwner {
                param($ModLockPath,$Repository,$Value,$ExpectedReservationToken,$ExpectedWorkerToken)
                $script:owner = $Value; $script:writeCount++
                if ($script:interruptAfterFinalPublish -and $script:writeCount -eq 2) { throw 'published-before-return' }
            }
            . ([scriptblock]::Create($functionSource))
        }
        try {
            $repository = Join-Path $TestDrive "reservation-acquire-$Case"
            $lockPath = Join-Path $repository 'locks/mod.lock'
            $plan = [ordered]@{ repositoryRoot=$repository; modLockPath=$lockPath; modRelativePath='mods/example'; lockKey='key' }
            $statePath = Join-Path $repository 'state.json'
            & $module {
                param($actualCase,$actualPlan,$actualStatePath)
                if ($actualCase -ceq 'SameOwnerRetry') {
                    $script:interruptAfterFinalPublish = $true
                    { Enter-ModReservation -Plan $actualPlan -ActualRunId 'run-211' -PlannedStatePath $actualStatePath } | Should -Throw '*published-before-return*'
                    $before = $script:owner | ConvertTo-Json -Depth 20 -Compress
                    $script:interruptAfterFinalPublish = $false
                    { Enter-ModReservation -Plan $actualPlan -ActualRunId 'run-211' -PlannedStatePath $actualStatePath } | Should -Not -Throw
                    ($script:owner | ConvertTo-Json -Depth 20 -Compress) | Should -BeExactly $before
                }
                else {
                    $script:owner = [ordered]@{ state='held'; reservationToken=('b' * 32); runId='other-run'; modLockKey='key'; plannedStatePath=$actualStatePath }
                    { Enter-ModReservation -Plan $actualPlan -ActualRunId 'run-211' -PlannedStatePath $actualStatePath } | Should -Throw '*already owns this canonical MOD identity*'
                }
            } $Case $plan $statePath
        }
        finally { Remove-Module $module -Force }
    }

    # Scenario: Reservation heartbeat publication either returns late to the same lease or is attempted with another token.
    # Purpose: Preserve a non-regressing published heartbeat and reject cross-owner retries.
    It 'UnitT212_HandlesPublishedReservationHeartbeat_<Case>' -ForEach @(
        @{ Case = 'SameOwnerRetry' }
        @{ Case = 'OtherOwnerRejected' }
    ) {
        $tokens = $null; $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $names = @('Test-ReservationLeaseMatchesOwner','Update-ActiveReservationHeartbeat')
        $source = @($ast.FindAll({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -in $names }, $true)).Extent.Text -join "`n"
        $module = New-Module -ArgumentList $source -ScriptBlock {
            param($functionSource)
            $now = [DateTimeOffset]::UtcNow.AddMinutes(-1).ToString('o')
            $script:activeReservationLease = [ordered]@{ modLockPath='owner.lock';repositoryRoot='repo';runId='run';reservationToken=('a'*32);workerToken=('b'*32);machineName='machine';workerId=1;workerProcessStartTicks=[int64]2;lastHeartbeatUtc=[DateTimeOffset]::UtcNow.AddMinutes(-1) }
            $script:owner = [ordered]@{ state='held';leaseMode='active';runId='run';reservationToken=('a'*32);workerToken=('b'*32);machineName='machine';workerId=1;workerProcessStartTicks=[int64]2;heartbeat=$now;expiresAt=$now }
            function Read-ModReservationOwner { param($ModLockPath,$Repository) $script:owner }
            function Get-UtcTimestamp { [DateTimeOffset]::UtcNow.ToString('o') }
            function Write-ModReservationOwner { param($ModLockPath,$Repository,$Value,$ExpectedReservationToken,$ExpectedWorkerToken) $script:owner=$Value; if($script:interruptAfterPublish){$script:interruptAfterPublish=$false;throw 'heartbeat-published-before-return'} }
            . ([scriptblock]::Create($functionSource))
        }
        try {
            & $module {
                param($actualCase)
                if ($actualCase -ceq 'SameOwnerRetry') {
                    $script:interruptAfterPublish = $true
                    { Update-ActiveReservationHeartbeat -Force } | Should -Throw '*heartbeat-published-before-return*'
                    $before = $script:owner | ConvertTo-Json -Depth 20 -Compress
                    { Update-ActiveReservationHeartbeat -Force } | Should -Not -Throw
                    ($script:owner | ConvertTo-Json -Depth 20 -Compress) | Should -BeExactly $before
                }
                else {
                    $script:owner.workerToken = 'c' * 32
                    { Update-ActiveReservationHeartbeat -Force } | Should -Throw '*ownership changed*'
                }
            } $Case
        }
        finally { Remove-Module $module -Force }
    }

    # Scenario: Two distinct queue items provide the same explicit run ID.
    # Purpose: Reject the ambiguous generation tuple before any parallel acquisition worker starts.
    It 'UnitT213_RejectsDuplicateExplicitQueueRunIdsOrdinally' {
        $repository = Join-Path $TestDrive 'duplicate-queue-run-id'
        New-Item -ItemType Directory -Path $repository -Force | Out-Null
        $queuePath = Join-Path $TestDrive 'duplicate-run-id-queue.json'
        $runId = '21321321-3213-4213-8213-213213213213'
        [ordered]@{
            schemaVersion = 1
            items = @(
                [ordered]@{ modDirectory = 'FirstMod'; sourceRequestPath = (Join-Path $TestDrive 'first.json'); provider = 'browser'; runId = $runId },
                [ordered]@{ modDirectory = 'SecondMod'; sourceRequestPath = (Join-Path $TestDrive 'second.json'); provider = 'browser'; runId = $runId }
            )
        } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $queuePath -NoNewline
        $queueRunner = Join-Path $skillRoot 'scripts/Invoke-ModUpdateQueue.ps1'
        { & $queueRunner -RepositoryRoot $repository -QueuePath $queuePath -PassThru } |
            Should -Throw "*duplicate explicit runId: $runId*"
    }

    # Scenario: Reservation release owner bytes publish successfully, then the caller is interrupted before return.
    # Purpose: Retry the same token through the real owner writer without rewriting bytes, while foreign tokens fail closed.
    It 'UnitT214_RecoversReservationReleaseAfterPublishedOwnerBeforeReturn' {
        $tokens = $null; $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $names = @(
            'Get-ModFinalizationResultSha256', 'Assert-NoReparsePath', 'Get-ModReservationOwnerPath', 'Get-ModReservationSnapshot',
            'Read-ModReservationOwner', 'Write-ModReservationOwner', 'Invoke-ModReservationFaultInjection',
            'Get-ModReservationReleaseReceipt', 'Release-ModReservation'
        )
        $source = @($ast.FindAll({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -in $names
        }, $true)).Extent.Text -join "`n"
        $pathSafetyPath = Join-Path $skillRoot 'scripts/PathSafety.psm1'
        $module = New-Module -ArgumentList $source, $pathSafetyPath -ScriptBlock {
            param($functionSource, $pathSafetyModule)
            Import-Module -Name $pathSafetyModule -Force
            function Get-UtcTimestamp { [DateTimeOffset]::UtcNow.ToString('o') }
            function Get-ModReservationActorToken {
                param($Value)
                [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.UTF8Encoding]::new($false).GetBytes([string]$Value))).ToLowerInvariant().Substring(0, 32)
            }
            . ([scriptblock]::Create($functionSource))
        }
        try {
            $repository = Join-Path $TestDrive 'reservation-release-real-write'
            $lockRoot = Join-Path $repository 'AI Auto Update/In Progress/.locks/mod'
            New-Item -ItemType Directory -Path $lockRoot -Force | Out-Null
            $lockPath = Join-Path $lockRoot (('d' * 64) + '.lock')
            $reservationToken = 'a' * 32
            $state = [ordered]@{
                runId = 'release-real-write-run'; modLockKey = 'd' * 64; modLockPath = $lockPath
                repositoryRoot = $repository; reservationToken = $reservationToken
            }
            $finalizationResult = [ordered]@{
                result = 'passed'; status = 'merged-and-finalized'; data = [ordered]@{ reservationReleased = $true }
            }
            & $module {
                param($value, $result)
                $owner = [ordered]@{
                    schemaVersion = 3; state = 'held'; reservationState = 'cleanup-pending'
                    runId = [string]$value.runId; modLockKey = [string]$value.modLockKey
                    reservationToken = [string]$value.reservationToken; workerToken = $null; leaseMode = 'reserved'
                    heartbeat = Get-UtcTimestamp; expiresAt = [DateTimeOffset]::UtcNow.AddMinutes(30).ToString('o')
                    cleanup = [ordered]@{
                        finalizationResultSha256 = Get-ModFinalizationResultSha256 -Value $result
                        writerLockReleased = $true; claimDirectoryRemoved = $true; runRootRemoved = $true
                    }
                }
                Write-ModReservationOwner -ModLockPath ([string]$value.modLockPath) -Repository ([string]$value.repositoryRoot) -Value $owner
                $script:ModReservationFaultInjectionHook = {
                    param($point)
                    if ($point -ceq 'release-published-before-return') { throw 'injected reservation release interruption' }
                }
                { Release-ModReservation -State $value -FinalizationResult $result } |
                    Should -Throw '*injected reservation release interruption*'
                [byte[]]$publishedBytes = [IO.File]::ReadAllBytes([string]$value.modLockPath)
                $script:ModReservationFaultInjectionHook = $null
                { Release-ModReservation -State $value -FinalizationResult $result } | Should -Not -Throw
                [Convert]::ToHexString([IO.File]::ReadAllBytes([string]$value.modLockPath)) |
                    Should -BeExactly ([Convert]::ToHexString($publishedBytes))
                $released = Read-ModReservationOwner -ModLockPath ([string]$value.modLockPath) -Repository ([string]$value.repositoryRoot)
                $released.state | Should -BeExactly 'released'
                $released.cleanup.finalizationResult.status | Should -BeExactly 'merged-and-finalized'
                $released.cleanup.finalizationResult.data.reservationReleased | Should -BeTrue
                $foreign = [ordered]@{}; foreach ($entry in $value.GetEnumerator()) { $foreign[$entry.Key] = $entry.Value }
                $foreign.reservationToken = 'f' * 32
                { Release-ModReservation -State $foreign -FinalizationResult $result } | Should -Throw '*owner token changed*'
            } $state $finalizationResult
        }
        finally {
            & $module { $script:ModReservationFaultInjectionHook = $null }
            Remove-Module $module -Force
        }
    }

    # Scenario: a new claim encounters a released MOD reservation whose terminal evidence is missing or inconsistent.
    # Purpose: Fail before owner publication and preserve the released owner bytes for explicit recovery.
    It 'UnitT395_RejectsReleasedModReservationWithoutCompleteTerminalEvidence_<Case>' -ForEach @(
        @{ Case = 'MissingReceipt' }
        @{ Case = 'TamperedReceipt' }
        @{ Case = 'IncompleteCleanup' }
        @{ Case = 'FinalizationHashMismatch' }
    ) {
        $tokens = $null; $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $names = @('Get-ModFinalizationResultSha256', 'Assert-ReleasedModReservationOwnerReusable', 'Enter-ModReservation')
        $source = @($ast.FindAll({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -in $names
        }, $true)).Extent.Text -join "`n"
        $module = New-Module -ArgumentList $source -ScriptBlock {
            param($functionSource)
            $script:writes = 0
            $script:receiptMode = 'valid'
            function Assert-NoReparsePath { param($Path,$Root,$Label,[switch]$AllowMissing) [IO.Path]::GetFullPath($Path) }
            function Get-CurrentProcessIdentity { [ordered]@{ machineName = 'test'; processId = 42; processStartTicks = 43 } }
            function Get-ModReservationActorToken { param($Value) 'a' * 32 }
            function Get-ModReservationSnapshot { param($ModLockPath,$Repository) $script:snapshot }
            function Get-ModReservationReleaseReceipt {
                param($State,$OwnerToken)
                if ($script:receiptMode -ceq 'missing') { throw 'MOD reservation terminal receipt is missing.' }
                [ordered]@{
                    path = [string]$script:snapshot.value.releaseReceiptPath
                    sha256 = if ($script:receiptMode -ceq 'tampered') { 'f' * 64 } else { [string]$script:snapshot.value.releaseReceiptSha256 }
                }
            }
            function Write-ModReservationOwner { $script:writes++ }
            . ([scriptblock]::Create($functionSource))
        }
        try {
            $repository = Join-Path $TestDrive "released-mod-validation-$Case"
            $runId = '36636636-3663-4663-8663-366366366366'
            $lockKey = 'd' * 64
            $runRoot = Join-Path $repository 'AI Auto Update/In Progress/examplemod-36636636'
            $statePath = Join-Path $runRoot 'state.json'
            $plan = [ordered]@{
                repositoryRoot = $repository
                modLockPath = Join-Path $repository "AI Auto Update/In Progress/.locks/mod/$lockKey.lock"
                lockKey = $lockKey
                modRelativePath = 'Warhammer 40,000 DARKTIDE/mods/ExampleMod'
            }
            $result = [ordered]@{ result = 'passed'; runId = $runId }
            $owner = [ordered]@{
                schemaVersion = 3; state = 'released'; reservationState = 'released'; runId = $runId
                canonicalModRelativePath = [string]$plan.modRelativePath; modLockKey = $lockKey
                plannedStatePath = $statePath; statePath = $statePath
                reservationToken = 'b' * 32; releasedByOwnerToken = 'b' * 32; workerToken = $null
                releaseReceiptPath = Join-Path (Split-Path -Parent ([string]$plan.modLockPath)) ((Split-Path -Leaf ([string]$plan.modLockPath)) + '.released-' + ('b' * 32) + '.json')
                releaseReceiptSha256 = 'c' * 64
                cleanup = [ordered]@{
                    schemaVersion = 1; runId = $runId
                    evidencePath = Join-Path $repository "AI Auto Update/Finished/.evidence/$runId"
                    claimDirectory = Join-Path $repository "AI Auto Update/.claims/$runId"
                    runRoot = $runRoot; finalizationResult = $result
                    finalizationResultSha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
                            [Text.UTF8Encoding]::new($false).GetBytes(($result | ConvertTo-Json -Depth 40 -Compress))
                        )).ToLowerInvariant()
                    startedAt = [DateTimeOffset]::UtcNow.ToString('o')
                    writerLockReleased = $true; claimDirectoryRemoved = $true; runRootRemoved = $true
                }
            }
            if ($Case -ceq 'IncompleteCleanup') { $owner.cleanup.Remove('runRootRemoved') }
            if ($Case -ceq 'FinalizationHashMismatch') { $owner.cleanup.finalizationResultSha256 = 'e' * 64 }
            & $module {
                param($planValue,$ownerValue,$stateValue,$caseValue)
                $script:snapshot = [ordered]@{ exists = $true; value = $ownerValue }
                $script:receiptMode = if ($caseValue -ceq 'MissingReceipt') { 'missing' }
                    elseif ($caseValue -ceq 'TamperedReceipt') { 'tampered' } else { 'valid' }
                $before = $ownerValue | ConvertTo-Json -Depth 30 -Compress
                { Enter-ModReservation -Plan $planValue -ActualRunId 'new-claim' -PlannedStatePath $stateValue } |
                    Should -Throw
                ($ownerValue | ConvertTo-Json -Depth 30 -Compress) | Should -BeExactly $before
                $script:writes | Should -Be 0
            } $plan $owner $statePath $Case
        }
        finally { Remove-Module $module -Force }
    }

    # Scenario: a released MOD reservation has an exact receipt, cleanup tuple, and finalization result hash.
    # Purpose: Positive control proves the predecessor validation accepts complete terminal evidence.
    It 'UnitT396_AcceptsCompleteReleasedModReservationTerminalEvidence' {
        $tokens = $null; $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $names = @('Get-ModFinalizationResultSha256', 'Assert-ReleasedModReservationOwnerReusable', 'Enter-ModReservation')
        $source = @($ast.FindAll({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -in $names
        }, $true)).Extent.Text -join "`n"
        $module = New-Module -ArgumentList $source -ScriptBlock {
            param($functionSource)
            $script:writes = 0
            function Assert-NoReparsePath { param($Path,$Root,$Label,[switch]$AllowMissing) [IO.Path]::GetFullPath($Path) }
            function Get-CurrentProcessIdentity { [ordered]@{ machineName = 'test'; processId = 42; processStartTicks = 43 } }
            function Get-ModReservationActorToken { param($Value) 'a' * 32 }
            function Get-ModReservationSnapshot { param($ModLockPath,$Repository) $script:snapshot }
            function Get-ModReservationReleaseReceipt {
                param($State,$OwnerToken)
                [ordered]@{
                    path = [string]$script:snapshot.value.releaseReceiptPath
                    sha256 = [string]$script:snapshot.value.releaseReceiptSha256
                }
            }
            function Write-ModReservationOwner {
                param($ModLockPath,$Repository,$Value,$ExpectedReservationToken,$ExpectedWorkerToken)
                $script:writes++
                $script:snapshot = [ordered]@{ exists = $true; value = $Value }
            }
            function Read-ModReservationOwner { param($ModLockPath,$Repository) $script:snapshot.value }
            function Get-PortablePlatformName { 'Windows' }
            function Get-PortableLockPrimitive { 'dotnet-fileshare-none' }
            function Test-ReservationLeaseMatchesOwner { param($Lease,$Owner) $false }
            function Get-UtcTimestamp { [DateTimeOffset]::UtcNow.ToString('o') }
            . ([scriptblock]::Create($functionSource))
        }
        try {
            $repository = Join-Path $TestDrive 'released-mod-validation-valid'
            $runId = '36736736-7367-4367-8367-367367367367'
            $lockKey = 'd' * 64
            $runRoot = Join-Path $repository 'AI Auto Update/In Progress/examplemod-36736736'
            $statePath = Join-Path $runRoot 'state.json'
            $plan = [ordered]@{
                repositoryRoot = $repository
                modLockPath = Join-Path $repository "AI Auto Update/In Progress/.locks/mod/$lockKey.lock"
                lockKey = $lockKey
                modRelativePath = 'Warhammer 40,000 DARKTIDE/mods/ExampleMod'
            }
            $result = [ordered]@{ result = 'passed'; runId = $runId }
            $owner = [ordered]@{
                schemaVersion = 3; state = 'released'; reservationState = 'released'; runId = $runId
                canonicalModRelativePath = [string]$plan.modRelativePath; modLockKey = $lockKey
                plannedStatePath = $statePath; statePath = $statePath
                reservationToken = 'b' * 32; releasedByOwnerToken = 'b' * 32; workerToken = $null
                releaseReceiptPath = Join-Path (Split-Path -Parent ([string]$plan.modLockPath)) ((Split-Path -Leaf ([string]$plan.modLockPath)) + '.released-' + ('b' * 32) + '.json')
                releaseReceiptSha256 = 'c' * 64
                cleanup = [ordered]@{
                    schemaVersion = 1; runId = $runId
                    evidencePath = Join-Path $repository "AI Auto Update/Finished/.evidence/$runId"
                    claimDirectory = Join-Path $repository "AI Auto Update/.claims/$runId"
                    runRoot = $runRoot; finalizationResult = $result
                    finalizationResultSha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
                            [Text.UTF8Encoding]::new($false).GetBytes(($result | ConvertTo-Json -Depth 40 -Compress))
                        )).ToLowerInvariant()
                    startedAt = [DateTimeOffset]::UtcNow.ToString('o')
                    writerLockReleased = $true; claimDirectoryRemoved = $true; runRootRemoved = $true
                }
            }
            $newOwner = & $module {
                param($planValue,$ownerValue,$stateValue)
                $script:snapshot = [ordered]@{ exists = $true; value = $ownerValue }
                $value = Enter-ModReservation -Plan $planValue -ActualRunId 'new-valid-claim' -PlannedStatePath $stateValue
                [ordered]@{ value = $value; writes = $script:writes }
            } $plan $owner $statePath
            $newOwner.value.state | Should -BeExactly 'held'
            $newOwner.value.runId | Should -BeExactly 'new-valid-claim'
            $newOwner.value.reservationToken | Should -Not -BeExactly ('b' * 32)
            $newOwner.writes | Should -BeGreaterOrEqual 2
        }
        finally { Remove-Module $module -Force }
    }

    It 'UnitT215_ResolvesOnlyUniqueIgnoreCaseGitNormalizationPaths' {
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $functionAst = $ast.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
                $node.Name -eq 'Resolve-GitNormalizationRepositoryPath'
        }, $true)
        $functionAst | Should -Not -BeNullOrEmpty
        $module = New-Module -ScriptBlock ([scriptblock]::Create($functionAst.Extent.Text))
        $trackedPath = 'Warhammer 40,000 DARKTIDE/mods/ExampleMod/UI/UI.lua'
        $caseVariant = 'Warhammer 40,000 DARKTIDE/mods/ExampleMod/ui/UI.lua'
        $untrackedPath = 'Warhammer 40,000 DARKTIDE/mods/ExampleMod/ui/New.lua'
        $exact = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $null = $exact.Add($trackedPath)
        $ignoreCase = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)
        $ignoreCase.Add($trackedPath, $trackedPath)
        $ambiguous = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $index = [ordered]@{ coreIgnoreCase = $true; exact = $exact; ignoreCase = $ignoreCase; ambiguousIgnoreCase = $ambiguous }

        (& $module { param($path, $value) Resolve-GitNormalizationRepositoryPath -RepositoryPath $path -TrackedPathIndex $value } `
                $trackedPath $index) | Should -BeExactly $trackedPath
        (& $module { param($path, $value) Resolve-GitNormalizationRepositoryPath -RepositoryPath $path -TrackedPathIndex $value } `
                $caseVariant $index) | Should -BeExactly $trackedPath
        (& $module { param($path, $value) Resolve-GitNormalizationRepositoryPath -RepositoryPath $path -TrackedPathIndex $value } `
                $untrackedPath $index) | Should -BeExactly $untrackedPath

        $index.coreIgnoreCase = $false
        (& $module { param($path, $value) Resolve-GitNormalizationRepositoryPath -RepositoryPath $path -TrackedPathIndex $value } `
                $caseVariant $index) | Should -BeExactly $caseVariant
        $index.coreIgnoreCase = $true
        $null = $ambiguous.Add($caseVariant)
        { & $module { param($path, $value) Resolve-GitNormalizationRepositoryPath -RepositoryPath $path -TrackedPathIndex $value } `
                $caseVariant $index } | Should -Throw '*ambiguous under core.ignorecase*'
    }

    # Scenario: Git diff --check reports exactly one recognized upstream whitespace exception.
    # Purpose: Keep the independent Candidate Gate from scalar-unwrapping the single signature before reading Count.
    It 'UnitT216_PreservesASingleDiffCheckSignatureAsAnArray' {
        $tokens = $null
        $parseErrors = $null
        $validatorAst = [Management.Automation.Language.Parser]::ParseFile($validatorPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0

        $finalSignatureAssignments = @($validatorAst.FindAll({
            param($node)
            $node -is [Management.Automation.Language.AssignmentStatementAst] -and
                $node.Left -is [Management.Automation.Language.VariableExpressionAst] -and
                $node.Left.VariablePath.UserPath -ceq 'finalSignatures'
        }, $true))
        $finalSignatureAssignments.Count | Should -Be 1
        $finalSignatureAssignments[0].Right | Should -BeOfType ([Management.Automation.Language.CommandExpressionAst])
        $finalSignatureAssignments[0].Right.Expression | Should -BeOfType ([Management.Automation.Language.ArrayExpressionAst])

        $signatureFunction = $validatorAst.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
                $node.Name -ceq 'Get-DiffCheckSignatures'
        }, $true)
        $signatureFunction | Should -Not -BeNullOrEmpty
        $signatureModule = New-Module -ScriptBlock ([scriptblock]::Create($signatureFunction.Extent.Text))
        try {
            $singleSignature = & $signatureModule {
                Write-Output -NoEnumerate @(Get-DiffCheckSignatures -Output 'upstream.lua:12: trailing whitespace.')
            }
            $singleSignature.Count | Should -Be 1
            $singleSignature[0] | Should -BeExactly 'upstream.lua|trailing whitespace|'
        }
        finally {
            Remove-Module $signatureModule -Force
        }
    }

    # Scenario: Later translation edits insert lines before an unchanged upstream whitespace exception.
    # Purpose: Bind the exception to its path, kind, and exact offending line without treating a shifted line number as new whitespace.
    It 'UnitT217_MatchesShiftedDiffCheckSignaturesByExactOffendingLine' {
        $tokens = $null
        $parseErrors = $null
        $validatorAst = [Management.Automation.Language.Parser]::ParseFile($validatorPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $signatureFunction = $validatorAst.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
                $node.Name -ceq 'Get-DiffCheckSignatures'
        }, $true)
        $signatureModule = New-Module -ScriptBlock ([scriptblock]::Create($signatureFunction.Extent.Text))
        try {
            $offendingLine = '+        -- Need loc - ["zh-cn"] = ' + ' '
            $beforeTranslation = "SpecialsTracker_localization.lua:182: trailing whitespace.`n$offendingLine"
            $afterTranslation = "SpecialsTracker_localization.lua:184: trailing whitespace.`n$offendingLine"
            $differentOffendingLine = "SpecialsTracker_localization.lua:184: trailing whitespace.`n" +
                '+        -- Different line = ' + ' '

            $beforeSignature = & $signatureModule { param($output) Write-Output -NoEnumerate @(Get-DiffCheckSignatures -Output $output) } $beforeTranslation
            $afterSignature = & $signatureModule { param($output) Write-Output -NoEnumerate @(Get-DiffCheckSignatures -Output $output) } $afterTranslation
            $differentSignature = & $signatureModule { param($output) Write-Output -NoEnumerate @(Get-DiffCheckSignatures -Output $output) } $differentOffendingLine

            $beforeSignature.Count | Should -Be 1
            $afterSignature.Count | Should -Be 1
            $beforeSignature[0] | Should -BeExactly $afterSignature[0]
            $beforeSignature[0] | Should -Not -BeExactly $differentSignature[0]
        }
        finally {
            Remove-Module $signatureModule -Force
        }
    }

    # Scenario: Git diff --check ends with an offending line whose trailing space is the evidence under review.
    # Purpose: Remove only terminal line separators from Git stdout so the final whitespace byte survives signature construction.
    It 'UnitT218_PreservesSignificantTrailingWhitespaceInGitCheckOutput' {
        $fixtureRepo = Join-Path $TestDrive 'git-check-output-repository'
        New-Item -ItemType Directory -Path $fixtureRepo -Force | Out-Null
        & git -C $fixtureRepo init --quiet --initial-branch=main
        & git -C $fixtureRepo config --local core.longpaths true
        $LASTEXITCODE | Should -Be 0
        & git -C $fixtureRepo config user.name 'Fixture User'
        & git -C $fixtureRepo config user.email 'fixture@example.invalid'
        $fixturePath = Join-Path $fixtureRepo 'upstream.lua'
        [IO.File]::WriteAllText($fixturePath, "return true`n", [Text.UTF8Encoding]::new($false))
        & git -C $fixtureRepo add upstream.lua
        $LASTEXITCODE | Should -Be 0
        & git -C $fixtureRepo commit --quiet -m 'fixture baseline'
        $LASTEXITCODE | Should -Be 0
        [IO.File]::WriteAllText($fixturePath, ('return true' + ' ' + "`n"), [Text.UTF8Encoding]::new($false))

        $tokens = $null
        $parseErrors = $null
        $validatorAst = [Management.Automation.Language.Parser]::ParseFile($validatorPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors).Count | Should -Be 0
        $gitCheckFunction = $validatorAst.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
                $node.Name -ceq 'Invoke-GitCheck'
        }, $true)
        $gitCheckModule = New-Module -ScriptBlock ([scriptblock]::Create(
                "function Invoke-Heartbeat {}`n" + $gitCheckFunction.Extent.Text
            ))
        try {
            $check = & $gitCheckModule {
                param($repository)
                Invoke-GitCheck -WorkingDirectory $repository -Arguments @('diff', '--check') -AllowFailure
            } $fixtureRepo
            $check.exitCode | Should -Be 2
            $check.output.EndsWith("`r", [StringComparison]::Ordinal) | Should -BeFalse
            $check.output.EndsWith("`n", [StringComparison]::Ordinal) | Should -BeFalse
            $check.output.EndsWith(' ', [StringComparison]::Ordinal) | Should -BeTrue
        }
        finally {
            Remove-Module $gitCheckModule -Force
        }
    }

    # Scenario: A real ZIP changes an active localization file, uses archive path casing that differs from the tracked index, and exercises resumable failures.
    # Purpose: Prove byte-preserving recovery and scope LuaJIT receipt evidence to the gate invocation and scans that produced it.
    It 'InterT200_ExecutesABytePreservingLocalizedCandidateAndChecksCompilerReceiptEvidenceEndToEnd' {
        $fixtureRepo = Join-Path $TestDrive 'fixture-repository'
        $modRoot = Join-Path $fixtureRepo 'Warhammer 40,000 DARKTIDE/mods/ExampleMod'
        $queueRoot = Join-Path $fixtureRepo 'AI Auto Update'
        New-Item -ItemType Directory -Path $modRoot -Force | Out-Null
        New-Item -ItemType Directory -Path $queueRoot -Force | Out-Null
        $relativeLocalization = 'Warhammer 40,000 DARKTIDE/mods/ExampleMod/scripts/mods/ExampleMod/ExampleMod_localization.lua'
        $relativeNewLocalization = 'Warhammer 40,000 DARKTIDE/mods/ExampleMod/scripts/mods/ExampleMod/new_localization.lua'
        $relativeRemovedLocalization = 'Warhammer 40,000 DARKTIDE/mods/ExampleMod/scripts/mods/ExampleMod/removed_localization.lua'
        $oldLocalizationPath = Join-Path $fixtureRepo $relativeLocalization
        New-Item -ItemType Directory -Path (Split-Path -Parent $oldLocalizationPath) -Force | Out-Null
        [IO.File]::WriteAllText($oldLocalizationPath, "return { key = `"Old`" }`n", [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $fixtureRepo $relativeRemovedLocalization), "return { removed = `"舊翻譯`" }`n", [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $modRoot 'upstream.txt'), "old`n", [Text.UTF8Encoding]::new($false))
        $trackedCaseRelative = 'Warhammer 40,000 DARKTIDE/mods/ExampleMod/scripts/mods/ExampleMod/UI/UI.lua'
        $trackedCasePath = Join-Path $fixtureRepo $trackedCaseRelative
        New-Item -ItemType Directory -Path (Split-Path -Parent $trackedCasePath) -Force | Out-Null
        [IO.File]::WriteAllText($trackedCasePath, "old case-preserved content`n", [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $fixtureRepo '.gitattributes'), "*.lua text`n*.txt text`n", [Text.UTF8Encoding]::new($false))
        & git -C $fixtureRepo init --quiet --initial-branch=main
        & git -C $fixtureRepo config --local core.longpaths true
        $LASTEXITCODE | Should -Be 0
        & git -C $fixtureRepo config user.name 'Fixture User'
        & git -C $fixtureRepo config user.email 'fixture@example.invalid'
        & git -C $fixtureRepo config core.ignorecase true
        & git -C $fixtureRepo add --all
        $LASTEXITCODE | Should -Be 0
        & git -C $fixtureRepo commit --quiet -m 'fixture baseline'
        $LASTEXITCODE | Should -Be 0

        $archivePath = Join-Path $queueRoot 'ExampleMod.zip'
        $rawText = "return {`r`n`tkey = `"Hello`",`r`n`tdynamic = `"Dynamic`",`n" + ("`r`n" * 22) + "`t`r`n`ttrail = `"keep`"`t`r`n}"
        $archiveStream = [IO.File]::Open($archivePath, [IO.FileMode]::CreateNew)
        $archive = [IO.Compression.ZipArchive]::new($archiveStream, [IO.Compression.ZipArchiveMode]::Create, $false)
        try {
            $localizationEntry = $archive.CreateEntry('ExampleMod/scripts/mods/ExampleMod/ExampleMod_localization.lua')
            $entryStream = $localizationEntry.Open()
            try {
                $rawBytes = [Text.Encoding]::UTF8.GetBytes($rawText)
                $entryStream.Write($rawBytes, 0, $rawBytes.Length)
            }
            finally { $entryStream.Dispose() }
            $newLocalizationText = "return { added = `"New upstream text`" }`r`n"
            $newLocalizationEntry = $archive.CreateEntry('ExampleMod/scripts/mods/ExampleMod/new_localization.lua')
            $entryStream = $newLocalizationEntry.Open()
            try {
                $newLocalizationBytes = [Text.Encoding]::UTF8.GetBytes($newLocalizationText)
                $entryStream.Write($newLocalizationBytes, 0, $newLocalizationBytes.Length)
            }
            finally { $entryStream.Dispose() }
            $upstreamEntry = $archive.CreateEntry('ExampleMod/upstream.txt')
            $entryStream = $upstreamEntry.Open()
            try {
                $bytes = [Text.Encoding]::UTF8.GetBytes("new`r`n")
                $entryStream.Write($bytes, 0, $bytes.Length)
            }
            finally { $entryStream.Dispose() }
            $caseVariantEntry = $archive.CreateEntry('ExampleMod/scripts/mods/ExampleMod/ui/UI.lua')
            $entryStream = $caseVariantEntry.Open()
            try {
                $bytes = [Text.Encoding]::UTF8.GetBytes("new case-preserved content`r`n")
                $entryStream.Write($bytes, 0, $bytes.Length)
            }
            finally { $entryStream.Dispose() }
        }
        finally { $archive.Dispose(); $archiveStream.Dispose() }

        $manualSourceRequestPath = Join-Path $TestDrive 'manual-source-request.json'
        [ordered]@{
            schemaVersion = 2; gameDomain = 'warhammer40kdarktide'; modId = 123; mainFileId = 456
            version = '2.0.0'; fileName = 'ExampleMod.zip'; pageUrl = 'https://www.nexusmods.com/warhammer40kdarktide/mods/123'
            pageVersion = '2.0.0'; pageUpdatedAt = '2026-01-02T00:00:00.0000000+00:00'; mainFileUploadedAtUtc = '2026-01-01T00:00:00.0000000+00:00'
        } | ConvertTo-Json | Set-Content -LiteralPath $manualSourceRequestPath -NoNewline
        $manualArchiveSha = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash.ToLowerInvariant()
        $manualArchiveSize = (Get-Item -LiteralPath $archivePath).Length
        (@(
            '- Nexus MOD ID: 123', '- Nexus URL: https://www.nexusmods.com/warhammer40kdarktide/mods/123',
            '- Nexus page version: 2.0.0', '- Nexus last updated: 2026-01-02T00:00:00.0000000+00:00',
            '- Main file ID: 456', '- Main file version: 2.0.0',
            '- Main file uploaded at UTC: 2026-01-01T00:00:00.0000000+00:00',
            '- Archive filename: ExampleMod.zip', "- Archive size bytes: $manualArchiveSize",
            "- Archive SHA-256: $manualArchiveSha", '- Acquisition method: manual-queue'
        ) -join "`n") | Set-Content -LiteralPath (Join-Path $fixtureRepo 'README.md') -NoNewline
        $manualHashDirectory = Join-Path $fixtureRepo '.hash'
        New-Item -ItemType Directory -Path $manualHashDirectory -Force | Out-Null
        (@(
            'nexus_id=123', 'nexus_url=https://www.nexusmods.com/warhammer40kdarktide/mods/123',
            'nexus_page_version=2.0.0', 'nexus_last_updated=2026-01-02T00:00:00.0000000+00:00',
            'main_file_id=456', 'version=2.0.0', 'main_file_uploaded_at_utc=2026-01-01T00:00:00.0000000+00:00',
            'filename=ExampleMod.zip', "size_bytes=$manualArchiveSize", "sha256=$manualArchiveSha", 'acquisition_method=manual-queue'
        ) -join "`n") | Set-Content -LiteralPath (Join-Path $manualHashDirectory 'examplemod.hash') -NoNewline
        & git -C $fixtureRepo add README.md .hash/examplemod.hash
        $LASTEXITCODE | Should -Be 0
        & git -C $fixtureRepo commit --quiet -m 'fixture source metadata'
        $LASTEXITCODE | Should -Be 0
        # Observation-only sink: production leaves it undefined (no-op); here it records the claim's stage window and waits.
        $global:DarktideObservationSink = [Collections.Generic.List[object]]::new()
        try {
            $claimWallClock = [Diagnostics.Stopwatch]::StartNew()
            $claim = & $runnerPath claim -RepositoryRoot $fixtureRepo -ArchivePath $archivePath -ModDirectory 'ExampleMod' `
                -SourceRequestPath $manualSourceRequestPath -SkillSourcePinPath $script:skillSourcePinPath -BaseRef HEAD -WorktreeParent $TestDrive `
                -PassThru
            $claimWallClock.Stop()
            $claimObservations = @($global:DarktideObservationSink)
        }
        finally { Remove-Variable -Name DarktideObservationSink -Scope Global -ErrorAction SilentlyContinue }
        $claim.result | Should -Be 'passed'
        $claim.status | Should -Be 'worktree-ready'
        $claim.stageTimings.stabilityObservationMilliseconds | Should -BeGreaterOrEqual 9000
        $claim.stageTimings.coordinationWaitMilliseconds | Should -BeGreaterOrEqual 0
        $claim.stageTimings.waitingMilliseconds | Should -Be `
            ([int64]$claim.stageTimings.stabilityObservationMilliseconds + [int64]$claim.stageTimings.coordinationWaitMilliseconds)
        ([int64]$claim.stageTimings.activeMilliseconds + [int64]$claim.stageTimings.waitingMilliseconds) |
            Should -Be ([int64]$claim.stageTimings.wallClockMilliseconds)
        # Deterministic form of the wall-clock bound below: the claim stage window opens before and closes after every wait,
        # so no wait escapes the reported wallClockMilliseconds, and the uncontended claim takes no lock wait or retry.
        $claimEvents = @($claimObservations | ForEach-Object { '{0}:{1}' -f $_.event, $_.detail })
        @($claimEvents | Where-Object { $_ -like 'stage-*' }) | Should -Be @('stage-start:claim', 'stage-end:claim')
        $claimWindowStart = [Array]::IndexOf($claimEvents, 'stage-start:claim')
        $claimWindowEnd = [Array]::IndexOf($claimEvents, 'stage-end:claim')
        $claimLockWaits = @($claimEvents | Where-Object { $_ -like 'lock-wait:*' })
        $claimLockWaits.Count | Should -Be 0 -Because "an uncontended claim must not wait on or retry a lock (observed: $($claimLockWaits -join ', '))"
        @($claimEvents | Where-Object { $_ -eq 'stability-wait:claim' }).Count | Should -Be 10
        for ($index = 0; $index -lt $claimEvents.Count; $index++) {
            if ($claimEvents[$index] -like 'stage-*') { continue }
            ($index -gt $claimWindowStart -and $index -lt $claimWindowEnd) |
                Should -BeTrue -Because "wait '$($claimEvents[$index])' must fall inside the measured claim stage window"
        }
        # CI keeps the original 5000 ms fidelity bound; local hosts (slow AV/startup outside the stage window) keep only a hang detector.
        $claimWallClockToleranceMilliseconds = if (Test-StrictContinuousIntegration) { 5000 } else { 60000 }
        [Math]::Abs([int64]$claimWallClock.ElapsedMilliseconds - [int64]$claim.stageTimings.wallClockMilliseconds) |
            Should -BeLessThan $claimWallClockToleranceMilliseconds
        $statePath = $claim.statePath
        $claimStateAfterExit = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        $claimOwner = Get-Content -LiteralPath $claimStateAfterExit.modLockPath -Raw | ConvertFrom-Json
        $claimOwner.state | Should -Be 'held'
        $claimOwner.leaseMode | Should -Be 'reserved'
        $claimOwner.workerToken | Should -BeNullOrEmpty
        $claimOwner.workerId | Should -BeNullOrEmpty

        $claimedState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        @($claimedState.metadataPaths) | Should -Be @('README.md', '.hash/examplemod.hash')
        $secondArchivePath = Join-Path $queueRoot 'ExampleMod-second.zip'
        [IO.File]::Copy($claimedState.archive.path, $secondArchivePath)
        $secondSourceRequestPath = Join-Path $TestDrive 'manual-source-request-second.json'
        $secondSourceRequest = Get-Content -LiteralPath $manualSourceRequestPath -Raw | ConvertFrom-TestJson
        $secondSourceRequest.fileName = 'ExampleMod-second.zip'
        $secondSourceRequest | ConvertTo-Json | Set-Content -LiteralPath $secondSourceRequestPath -NoNewline
        { & $runnerPath claim -RepositoryRoot $fixtureRepo -ArchivePath $secondArchivePath -ModDirectory 'ExampleMod' `
                -SourceRequestPath $secondSourceRequestPath -SkillSourcePinPath $script:skillSourcePinPath -BaseRef HEAD -PassThru } |
            Should -Throw '*already owns this canonical MOD identity*'
        Test-Path -LiteralPath $secondArchivePath -PathType Leaf | Should -Be $true
        [IO.File]::Delete($secondArchivePath)

        $incompleteClaim = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-TestJson -AsHashtable
        $incompleteClaim.status = 'claiming'
        $incompleteClaim.completedStages = @($incompleteClaim.completedStages | Where-Object { $_ -ne 'claim' })
        $incompleteClaim.stageTimings.Remove('claim')
        $incompleteClaim.archive.originalPath | Should -Not -BeNullOrEmpty
        [IO.File]::Move([string]$incompleteClaim.archive.path, [string]$incompleteClaim.archive.originalPath)
        [IO.File]::WriteAllText($statePath, ($incompleteClaim | ConvertTo-Json -Depth 40), [Text.UTF8Encoding]::new($false))
        $claimRecovery = & $runnerPath claim -RepositoryRoot $fixtureRepo -StatePath $statePath -PassThru
        $claimRecovery.result | Should -Be 'passed'
        Test-Path -LiteralPath $incompleteClaim.archive.originalPath | Should -Be $false
        Test-Path -LiteralPath $incompleteClaim.archive.path -PathType Leaf | Should -Be $true
        (Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json).lastRecovery.reason | Should -Be 'incomplete claim reattached to original run tuple'

        $writerState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-TestJson -AsHashtable
        $writerLockPath = Join-Path $writerState.runRoot '.writer.lock'
        $liveWriter = [ordered]@{
            schemaVersion = 1; runId = $writerState.runId; statePath = $statePath; token = [guid]::NewGuid().ToString()
            machineName = [Environment]::MachineName; processId = $PID
            processStartTicks = (Get-Process -Id $PID).StartTime.ToUniversalTime().Ticks; acquiredAt = [DateTimeOffset]::UtcNow.ToString('o')
        }
        [IO.File]::WriteAllText($writerLockPath, ($liveWriter | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
        { & $runnerPath verify-source -RepositoryRoot $fixtureRepo -StatePath $statePath -PassThru } |
            Should -Throw '*active single writer*'
        [IO.File]::Delete($writerLockPath)
        $staleWriter = $liveWriter
        $staleWriter.processId = 2147483000
        $staleWriter.processStartTicks = 1
        [IO.File]::WriteAllText($writerLockPath, ($staleWriter | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
        (& $runnerPath verify-source -RepositoryRoot $fixtureRepo -StatePath $statePath -PassThru).result | Should -Be 'passed'
        $writerRecoveryState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        $writerRecoveryState.lastRecovery.reason | Should -Be 'stale run writer lock retained'
        Test-Path -LiteralPath $writerRecoveryState.lastRecovery.retainedPath -PathType Leaf | Should -Be $true
        $preExtractState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-TestJson -AsHashtable
        $archiveBackupPath = Join-Path $preExtractState.runRoot 'archive-before-tamper.zip'
        [IO.File]::Copy([string]$preExtractState.archive.path, $archiveBackupPath)
        try {
            $appendStream = [IO.File]::Open([string]$preExtractState.archive.path, [IO.FileMode]::Append, [IO.FileAccess]::Write, [IO.FileShare]::None)
            try { $appendStream.WriteByte(0) } finally { $appendStream.Dispose() }
            { & $runnerPath extract -RepositoryRoot $fixtureRepo -StatePath $statePath -PassThru } |
                Should -Throw '*Claimed archive SHA-256 changed before ZIP processing*'
        }
        finally {
            [IO.File]::Copy($archiveBackupPath, [string]$preExtractState.archive.path, $true)
        }
        $partialExtraction = Join-Path $preExtractState.runRoot 'staging/extracted'
        New-Item -ItemType Directory -Path $partialExtraction -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $partialExtraction 'partial.txt'), 'crash residue', [Text.UTF8Encoding]::new($false))
        (& $runnerPath extract -RepositoryRoot $fixtureRepo -StatePath $statePath -PassThru).result | Should -Be 'passed'

        $preInstallState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-TestJson -AsHashtable
        $worktreeModRoot = Join-Path ([string]$preInstallState.worktreePath) 'Warhammer 40,000 DARKTIDE/mods/ExampleMod'
        $outsideInstallTarget = Join-Path $TestDrive 'install-junction-target'
        Move-Item -LiteralPath $worktreeModRoot -Destination $outsideInstallTarget
        New-TestReparsePoint -Path $worktreeModRoot -Target $outsideInstallTarget | Out-Null
        try {
            { & $runnerPath install -RepositoryRoot $fixtureRepo -StatePath $statePath -PassThru } |
                Should -Throw '*reparse*'
            Test-Path -LiteralPath (Join-Path $outsideInstallTarget 'upstream.txt') -PathType Leaf | Should -Be $true
        }
        finally {
            if (Test-Path -LiteralPath $worktreeModRoot) {
                $installedItem = Get-Item -LiteralPath $worktreeModRoot -Force
                if ($installedItem.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                    Remove-Item -LiteralPath $worktreeModRoot -Force
                }
                else {
                    Remove-Item -LiteralPath $worktreeModRoot -Recurse -Force
                }
            }
            Move-Item -LiteralPath $outsideInstallTarget -Destination $worktreeModRoot
        }
        (& $runnerPath install -RepositoryRoot $fixtureRepo -StatePath $statePath -PassThru).result | Should -Be 'passed'
        $installedState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-TestJson -AsHashtable
        $normalization = Get-Content -LiteralPath $installedState.gitIndexNormalization.path -Raw | ConvertFrom-TestJson -AsHashtable
        $caseVariantRecord = @($normalization.files | Where-Object { $_.path -ceq 'scripts/mods/ExampleMod/ui/UI.lua' })
        $caseVariantRecord.Count | Should -Be 1
        $caseVariantRecord[0].repositoryPath | Should -BeExactly $trackedCaseRelative

        $indexedText = $rawText.Replace("`r`n", "`n")
        $indexedBytes = [Text.Encoding]::UTF8.GetBytes($indexedText)
        $helloCharacterOffset = $indexedText.IndexOf('Hello', [StringComparison]::Ordinal)
        $helloByteOffset = [Text.Encoding]::UTF8.GetByteCount($indexedText.Substring(0, $helloCharacterOffset))
        $oldBytes = [Text.Encoding]::UTF8.GetBytes('Hello')
        $replacementBytes = [Text.Encoding]::UTF8.GetBytes('你好')
        $dynamicCharacterOffset = $indexedText.IndexOf('Dynamic', [StringComparison]::Ordinal)
        $dynamicByteOffset = [Text.Encoding]::UTF8.GetByteCount($indexedText.Substring(0, $dynamicCharacterOffset))
        $dynamicOldBytes = [Text.Encoding]::UTF8.GetBytes('Dynamic')
        $dynamicReplacementBytes = [Text.Encoding]::UTF8.GetBytes('動態')
        $newIndexedBytes = [Text.Encoding]::UTF8.GetBytes($newLocalizationText.Replace("`r`n", "`n"))
        $planPath = Join-Path $TestDrive 'localization-plan.json'
        $plan = [ordered]@{
            schemaVersion = 1
            mode = 'zh-tw'
            files = @(
                [ordered]@{
                    relativePath = $relativeLocalization
                    indexedSha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($indexedBytes)).ToLowerInvariant()
                    approvedSpans = @(
                        [ordered]@{
                            startByte = $helloByteOffset
                            length = $oldBytes.Length
                            oldSha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($oldBytes)).ToLowerInvariant()
                            replacementBase64 = [Convert]::ToBase64String($replacementBytes)
                        },
                        [ordered]@{
                            startByte = $dynamicByteOffset
                            length = $dynamicOldBytes.Length
                            oldSha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($dynamicOldBytes)).ToLowerInvariant()
                            replacementBase64 = [Convert]::ToBase64String($dynamicReplacementBytes)
                        }
                    )
                },
                [ordered]@{
                    relativePath = $relativeNewLocalization
                    indexedSha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($newIndexedBytes)).ToLowerInvariant()
                    approvedSpans = @()
                }
            )
            removedPaths = @($relativeRemovedLocalization)
        }
        [IO.File]::WriteAllText($planPath, ($plan | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
        $localization = & $runnerPath localization -RepositoryRoot $fixtureRepo -StatePath $statePath -LocalizationPlanPath $planPath -PassThru
        $localization.result | Should -Be 'passed'
        $localization.status | Should -Be 'localized'
        $localizedState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-TestJson -AsHashtable
        [string]$localizedState.status | Should -Be 'localized'
        @($localizedState.completedStages) | Should -Contain 'localization'
        $localizationArtifactSha = [string]$localizedState.stageTimings.localization.artifactSha256
        $localizedState.status = 'installed'
        [IO.File]::WriteAllText($statePath, ($localizedState | ConvertTo-Json -Depth 40), [Text.UTF8Encoding]::new($false))
        $localizationRecovery = & $runnerPath localization -RepositoryRoot $fixtureRepo -StatePath $statePath -LocalizationPlanPath $planPath -PassThru
        $localizationRecovery.result | Should -Be 'passed'
        $localizationRecovery.idempotent | Should -BeTrue
        $localizationRecovery.status | Should -Be 'localized'
        $recoveredLocalizationState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-TestJson -AsHashtable
        [string]$recoveredLocalizationState.status | Should -Be 'localized'
        [string]$recoveredLocalizationState.stageTimings.localization.artifactSha256 | Should -Be $localizationArtifactSha
        @($recoveredLocalizationState.completedStages | Where-Object { $_ -ceq 'localization' }).Count | Should -Be 1

        $unexpectedInstallPath = Join-Path ([string]$recoveredLocalizationState.installRoot) 'unexpected-after-install.txt'
        [IO.File]::WriteAllText($unexpectedInstallPath, 'not from the verified archive', [Text.UTF8Encoding]::new($false))
        $remoteTrackingRef = "refs/remotes/$($recoveredLocalizationState.remote)/$($recoveredLocalizationState.branch)"
        & git -C $recoveredLocalizationState.worktreePath show-ref --verify --quiet $remoteTrackingRef
        $LASTEXITCODE | Should -Be 1
        { & $runnerPath build-commits -RepositoryRoot $fixtureRepo -StatePath $statePath -PassThru } |
            Should -Throw '*Pre-C1 raw install tree file count differs from its immutable manifest*'
        $installDriftState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-TestJson -AsHashtable
        (& git -C $installDriftState.worktreePath rev-parse HEAD).Trim() | Should -Be $installDriftState.evidenceChain.c0Oid
        $installDriftState.evidenceChain.c1Oid | Should -BeNullOrEmpty
        [IO.File]::Delete($unexpectedInstallPath)

        $attributesPath = Join-Path ([string]$recoveredLocalizationState.worktreePath) '.gitattributes'
        $attributesBytes = [IO.File]::ReadAllBytes($attributesPath)
        [IO.File]::AppendAllText($attributesPath, "upstream.txt -text`n", [Text.UTF8Encoding]::new($false))
        { & $runnerPath build-commits -RepositoryRoot $fixtureRepo -StatePath $statePath -PassThru } |
            Should -Throw '*C1 index blob differs from its immutable expected SHA-256*'
        $attributeDriftState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-TestJson -AsHashtable
        (& git -C $attributeDriftState.worktreePath rev-parse HEAD).Trim() | Should -Be $attributeDriftState.evidenceChain.c0Oid
        $attributeDriftState.evidenceChain.c1Oid | Should -BeNullOrEmpty
        [IO.File]::WriteAllBytes($attributesPath, $attributesBytes)

        $metadataReadmePath = Join-Path ([string]$recoveredLocalizationState.worktreePath) 'README.md'
        $metadataReadmeBytes = [IO.File]::ReadAllBytes($metadataReadmePath)
        $metadataReadmeText = [Text.Encoding]::UTF8.GetString($metadataReadmeBytes)
        $metadataReadmeText = $metadataReadmeText.Replace(
            '- Nexus page version: 2.0.0',
            '- Nexus page version: incorrect-version'
        )
        [IO.File]::WriteAllText($metadataReadmePath, $metadataReadmeText, [Text.UTF8Encoding]::new($false))
        { & $runnerPath build-commits -RepositoryRoot $fixtureRepo -StatePath $statePath -PassThru } |
            Should -Throw '*Metadata preflight field mismatch: README.md nexusPageVersion*'
        $metadataMismatchState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-TestJson -AsHashtable
        (& git -C $metadataMismatchState.worktreePath rev-parse HEAD).Trim() | Should -Be $metadataMismatchState.evidenceChain.c0Oid
        $metadataMismatchState.evidenceChain.c1Oid | Should -BeNullOrEmpty
        [IO.File]::WriteAllBytes($metadataReadmePath, $metadataReadmeBytes)

        $metadataHashPath = Join-Path ([string]$recoveredLocalizationState.worktreePath) '.hash/examplemod.hash'
        $metadataHashBytes = [IO.File]::ReadAllBytes($metadataHashPath)
        [IO.File]::Delete($metadataHashPath)
        $metadataWaiting = & $runnerPath build-commits -RepositoryRoot $fixtureRepo -StatePath $statePath -PassThru
        $metadataWaiting.result | Should -Be 'waiting-input'
        $metadataWaiting.stage | Should -Be 'metadata-preparation'
        @($metadataWaiting.data.missingPaths) | Should -Be @('.hash/examplemod.hash')
        [string]$metadataWaiting.data.sourceTupleSha256 | Should -Be ([string]$recoveredLocalizationState.sourceTuple.sha256)
        $metadataFailureState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-TestJson -AsHashtable
        (& git -C $metadataFailureState.worktreePath rev-parse HEAD).Trim() | Should -Be $metadataFailureState.evidenceChain.c0Oid
        $metadataFailureState.evidenceChain.c1Oid | Should -BeNullOrEmpty
        $metadataFailureState.status | Should -Be 'waiting-input'
        $metadataFailureState.stageTimings.'build-commits'.result | Should -Be 'waiting-input'
        $metadataFailureState.waitingReason.code | Should -Be 'metadata_preparation_required'
        [IO.File]::WriteAllBytes($metadataHashPath, $metadataHashBytes)

        $c1FailureState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-TestJson -AsHashtable
        $expectedIndexedSha = [string]$c1FailureState.localizationFiles[0].indexedSha256
        $c1FailureState.localizationFiles[0].indexedSha256 = '0' * 64
        [IO.File]::WriteAllText($statePath, ($c1FailureState | ConvertTo-Json -Depth 40), [Text.UTF8Encoding]::new($false))
        { & $runnerPath build-commits -RepositoryRoot $fixtureRepo -StatePath $statePath -PassThru } |
            Should -Throw '*C2 index bytes do not match*'
        $recordedC1State = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-TestJson -AsHashtable
        $recordedC1State.evidenceChain.c1Oid | Should -Match '^[0-9a-f]{40}$'
        $recordedC1State.evidenceChain.c2Oid | Should -BeNullOrEmpty
        $recordedC1State.waitingReason | Should -BeNullOrEmpty
        $recordedC1State.buildCommitsRecovery.partialCheckpoint | Should -Be 'c1'
        $recordedC1State.buildCommitsRecovery.recoveryDisposition | Should -Be 'same-run-checkpoint-resume'

        $partialReadmeBytes = [IO.File]::ReadAllBytes($metadataReadmePath)
        [IO.File]::AppendAllText($metadataReadmePath, "`nUnrelated metadata drift", [Text.UTF8Encoding]::new($false))
        { & $runnerPath build-commits -RepositoryRoot $fixtureRepo -StatePath $statePath -PassThru } |
            Should -Throw '*Metadata preview inputs changed after build-commits preflight*'
        $metadataDriftState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-TestJson -AsHashtable
        (& git -C $metadataDriftState.worktreePath rev-parse HEAD).Trim() | Should -Be $recordedC1State.evidenceChain.c1Oid
        [IO.File]::WriteAllBytes($metadataReadmePath, $partialReadmeBytes)

        $metadataDriftState.localizationFiles[0].indexedSha256 = $expectedIndexedSha
        [IO.File]::WriteAllText($statePath, ($metadataDriftState | ConvertTo-Json -Depth 40), [Text.UTF8Encoding]::new($false))

        $gitEvidenceBlocker = Join-Path ([string]$recordedC1State.artifactsRoot) 'git-evidence'
        [IO.File]::WriteAllText($gitEvidenceBlocker, 'block evidence directory creation', [Text.UTF8Encoding]::new($false))
        { & $runnerPath build-commits -RepositoryRoot $fixtureRepo -StatePath $statePath -PassThru } | Should -Throw
        $recordedC3State = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-TestJson -AsHashtable
        $recordedC3State.evidenceChain.c3Oid | Should -Match '^[0-9a-f]{40}$' -Because ([string]$recordedC3State.lastError.error)
        $recordedC3State.evidenceChain.fOid | Should -Match '^[0-9a-f]{40}$' -Because ([string]$recordedC3State.lastError.error)
        $recordedC3State.buildCommitsRecovery.partialCheckpoint | Should -Be 'f'
        $recordedC3State.buildCommitsRecovery.recoveryDisposition | Should -Be 'same-run-checkpoint-resume'
        [IO.File]::Delete($gitEvidenceBlocker)

        $resumedBuild = & $runnerPath build-commits -RepositoryRoot $fixtureRepo -StatePath $statePath -PassThru
        $resumedBuild.result | Should -Be 'passed'
        $resumedBuild.stageTimings.attempts.Count | Should -Be 8
        @($resumedBuild.stageTimings.attempts | Where-Object result -eq 'failed').Count | Should -Be 6
        @($resumedBuild.stageTimings.attempts | Where-Object result -eq 'waiting-input').Count | Should -Be 1
        $resumedBuild.stageTimings.attempts[-1].result | Should -Be 'passed'
        $preGateState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-TestJson -AsHashtable
        $rawEvidenceStart = [Diagnostics.ProcessStartInfo]::new()
        $rawEvidenceStart.FileName = 'git'
        $rawEvidenceStart.UseShellExecute = $false
        $rawEvidenceStart.RedirectStandardInput = $true
        $rawEvidenceStart.RedirectStandardOutput = $true
        $rawEvidenceStart.RedirectStandardError = $true
        foreach ($argument in @(
            '-C', [string]$preGateState.worktreePath, 'diff', '--full-index', '--binary', '--no-ext-diff', '--no-renames',
            "$($preGateState.evidenceChain.c0Oid)..$($preGateState.evidenceChain.c1Oid)"
        )) { $rawEvidenceStart.ArgumentList.Add($argument) }
        $rawEvidenceProcess = [Diagnostics.Process]::new()
        $rawEvidenceProcess.StartInfo = $rawEvidenceStart
        $rawEvidenceMemory = [IO.MemoryStream]::new()
        try {
            $rawEvidenceProcess.Start() | Should -BeTrue
            $rawEvidenceProcess.StandardInput.Close()
            $rawEvidenceCopy = $rawEvidenceProcess.StandardOutput.BaseStream.CopyToAsync($rawEvidenceMemory)
            $rawEvidenceError = $rawEvidenceProcess.StandardError.ReadToEndAsync()
            $rawEvidenceProcess.WaitForExit()
            $rawEvidenceCopy.GetAwaiter().GetResult()
            $rawEvidenceError.GetAwaiter().GetResult() | Should -BeNullOrEmpty
            $rawEvidenceProcess.ExitCode | Should -Be 0
            [IO.File]::ReadAllBytes([string]$preGateState.evidenceDiffs.c0C1Diff.path) |
                Should -Be $rawEvidenceMemory.ToArray()
        }
        finally {
            $rawEvidenceMemory.Dispose()
            $rawEvidenceProcess.Dispose()
        }
        try {
            $appendStream = [IO.File]::Open([string]$preGateState.archive.path, [IO.FileMode]::Append, [IO.FileAccess]::Write, [IO.FileShare]::None)
            try { $appendStream.WriteByte(0) } finally { $appendStream.Dispose() }
            { & $validatorPath -StatePath $statePath -PassThru } | Should -Throw '*claimed-archive*'
            (Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json).candidateGate.status | Should -Be 'rejected'
        }
        finally {
            [IO.File]::Copy($archiveBackupPath, [string]$preGateState.archive.path, $true)
        }
        $validation = & $runnerPath validate -RepositoryRoot $fixtureRepo -StatePath $statePath -PassThru
        $validation.result | Should -Be 'passed'
        $validation.luajitIntegrity | Should -BeExactly 'none (no receipt supplied)'
        $validation.luajitProvenance | Should -BeExactly 'NOT VERIFIED (no independent build witness)'

        $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-TestJson -AsHashtable
        $state.candidateGate.status | Should -Be 'passed'
        $pin = (Get-Content -LiteralPath (Join-Path $skillRoot 'assets/luajit-pin.json') -Raw | ConvertFrom-Json).luajit
        $toolRoot = Join-Path $TestDrive 'candidate-luajit'
        $toolDirectory = Join-Path $toolRoot "luajit/$($pin.commit)"
        $null = [IO.Directory]::CreateDirectory($toolDirectory)
        $toolPath = Join-Path $toolDirectory $(if ($IsWindows) { 'luajit.exe' } else { 'luajit' })
        [IO.File]::WriteAllText($toolPath, 'compiler fixture')
        $toolReceiptPath = Join-Path $toolRoot 'install-receipt.json'
        $toolReceipt = @{ luajit = @{ commit = $pin.commit; version = $pin.expectedVersion; sha256 = (Get-FileHash -LiteralPath $toolPath).Hash.ToLowerInvariant() } }
        [IO.File]::WriteAllText($toolReceiptPath, ($toolReceipt | ConvertTo-Json))
        $toolArguments = @{ LuaJitPath = $toolPath; LuaJitReceiptPath = $toolReceiptPath }
        $cached = & $runnerPath validate -RepositoryRoot $fixtureRepo -StatePath $statePath @toolArguments -PassThru
        $cached.idempotent | Should -BeTrue
        $cached.Contains('luajitIntegrity') | Should -BeFalse -Because 'the returned gate result refers to an earlier invocation'
        (Get-FileHash -LiteralPath $state.candidateGate.validationReportPath).Hash.ToLowerInvariant() |
            Should -BeExactly $state.candidateGate.validationReportSha256
        $state.sourceTuple.contract.acquisitionMethod | Should -Be 'manual-queue'
        $state.sourceTuple.contract.archive.fileName | Should -Be 'ExampleMod.zip'
        $state.metadataPreview.sourceTupleContractSha256 | Should -Be $state.sourceTuple.contractSha256
        $evidenceReceipt = Get-Content -LiteralPath $state.evidenceReceipt.path -Raw | ConvertFrom-TestJson -AsHashtable
        $evidenceReceipt.schemaVersion | Should -Be 2
        $evidenceReceipt.executionMode | Should -Be 'bounded-parallel'
        $evidenceReceipt.maxConcurrency | Should -Be 4
        @($evidenceReceipt.tasks).Count | Should -BeGreaterThan 4
        $evidenceReceipt.coordinatorVerification.result | Should -Be 'passed'
        foreach ($task in @($evidenceReceipt.tasks)) {
            foreach ($field in @('name', 'baseOid', 'headOid', 'treeOid', 'artifact', 'startedAt', 'completedAt')) {
                $task.Contains($field) | Should -BeTrue
            }
            $task.artifact.size | Should -BeGreaterOrEqual 0
            $task.artifact.sha256 | Should -Match '^[0-9a-f]{64}$'
        }
        foreach ($field in @('c0Oid', 'c1Oid', 'c2Oid', 'c3Oid', 'fOid', 'c0TreeOid', 'c1TreeOid', 'c2TreeOid', 'c3TreeOid', 'fTreeOid')) {
            $state.evidenceChain[$field] | Should -Match '^[0-9a-f]{40}$'
        }

        $metadataPreviewBytes = [IO.File]::ReadAllBytes([string]$state.metadataPreview.path)
        $metadataPreviewStateBytes = [IO.File]::ReadAllBytes($statePath)
        try {
            $metadataPreview = Get-Content -LiteralPath $state.metadataPreview.path -Raw | ConvertFrom-TestJson -AsHashtable
            $metadataPreview.files[0].indexedSha256 = '0' * 64
            [IO.File]::WriteAllText([string]$state.metadataPreview.path, ($metadataPreview | ConvertTo-Json -Depth 40), [Text.UTF8Encoding]::new($false))
            $metadataTamperState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-TestJson -AsHashtable
            $metadataTamperState.metadataPreview.sha256 = (Get-FileHash -LiteralPath $metadataTamperState.metadataPreview.path -Algorithm SHA256).Hash.ToLowerInvariant()
            [IO.File]::WriteAllText($statePath, ($metadataTamperState | ConvertTo-Json -Depth 40), [Text.UTF8Encoding]::new($false))
            { & $validatorPath -StatePath $statePath -PassThru } | Should -Throw '*metadata-preview-index*'
        }
        finally {
            [IO.File]::WriteAllBytes([string]$state.metadataPreview.path, $metadataPreviewBytes)
            [IO.File]::WriteAllBytes($statePath, $metadataPreviewStateBytes)
        }

        $evidenceReceiptBytes = [IO.File]::ReadAllBytes([string]$state.evidenceReceipt.path)
        $evidenceReceiptStateBytes = [IO.File]::ReadAllBytes($statePath)
        try {
            $tamperedReceipt = Get-Content -LiteralPath $state.evidenceReceipt.path -Raw | ConvertFrom-TestJson -AsHashtable
            $tamperedReceipt.inputTupleSha256 = '0' * 64
            [IO.File]::WriteAllText([string]$state.evidenceReceipt.path, ($tamperedReceipt | ConvertTo-Json -Depth 40), [Text.UTF8Encoding]::new($false))
            $receiptTamperState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-TestJson -AsHashtable
            $receiptTamperState.evidenceReceipt.sha256 = (Get-FileHash -LiteralPath $receiptTamperState.evidenceReceipt.path -Algorithm SHA256).Hash.ToLowerInvariant()
            [IO.File]::WriteAllText($statePath, ($receiptTamperState | ConvertTo-Json -Depth 40), [Text.UTF8Encoding]::new($false))
            { & $validatorPath -StatePath $statePath -PassThru } | Should -Throw '*evidence-generation-receipt*'
        }
        finally {
            [IO.File]::WriteAllBytes([string]$state.evidenceReceipt.path, $evidenceReceiptBytes)
            [IO.File]::WriteAllBytes($statePath, $evidenceReceiptStateBytes)
        }
        $expectedMerged = $indexedText.Replace('Hello', '你好').Replace('Dynamic', '動態')
        $finalLocalizationPath = Join-Path $state.worktreePath $relativeLocalization
        $finalBytes = [IO.File]::ReadAllBytes($finalLocalizationPath)
        $finalBytes | Should -Be ([Text.Encoding]::UTF8.GetBytes($expectedMerged))
        $finalText = [Text.Encoding]::UTF8.GetString($finalBytes)
        @($finalText -split "`n" | Where-Object { $_ -ceq '' }).Count | Should -Be 22
        $finalText | Should -Match "`n`t`n"
        $finalText.Contains("keep`"`t`n") | Should -Be $true
        $finalText | Should -Match 'dynamic = "動態"'
        $finalText | Should -Not -Match "`r"
        $finalBytes[-1] | Should -Be ([byte][char]'}')
        [IO.File]::ReadAllBytes((Join-Path $state.worktreePath $relativeNewLocalization)) | Should -Be $newIndexedBytes
        Test-Path -LiteralPath (Join-Path $state.worktreePath $relativeRemovedLocalization) | Should -Be $false
        $c1C2NameStatus = Get-Content -LiteralPath $state.evidenceDiffs.c1C2NameStatus.path -Raw
        $c1C2NameStatus | Should -Match "(?m)^A\s+$([regex]::Escape($relativeNewLocalization))\r?$"
        $c1C2NameStatus | Should -Match "(?m)^D\s+$([regex]::Escape($relativeRemovedLocalization))\r?$"
        $state.lastRecovery.reason | Should -Be 'incomplete extract replaced'
        Test-Path -LiteralPath $state.lastRecovery.retainedPath -PathType Container | Should -Be $true
        $newArtifact = Join-Path $state.localizationFiles[0].artifactDirectory 'new.lua'
        [IO.File]::ReadAllBytes($newArtifact) | Should -Be ([Text.Encoding]::UTF8.GetBytes($rawText))
        $decisionsPath = Join-Path $state.localizationFiles[0].artifactDirectory 'decisions.json'
        $decisionsBytes = [IO.File]::ReadAllBytes($decisionsPath)
        [IO.File]::WriteAllText($decisionsPath, '{"approvedSpans":[]}', [Text.UTF8Encoding]::new($false))
        { & $validatorPath -StatePath $statePath -PassThru } | Should -Throw '*decisions artifact SHA-256 changed*'
        [IO.File]::WriteAllBytes($decisionsPath, $decisionsBytes)
        # Inject after preflight, inside the Schema 14 localization scanner's heartbeat.
        $invalidateReceipt = {
            if ((Get-PSCallStack).FunctionName -contains 'Get-LuaLocalizationDocument' -and
                (Get-Item -LiteralPath $toolReceiptPath).Length -gt 1) {
                [IO.File]::WriteAllText($toolReceiptPath, '{')
            }
        }.GetNewClosure()
        $rejected = [Collections.Generic.List[object]]::new()
        { & $validatorPath -StatePath $statePath @toolArguments -HeartbeatAction $invalidateReceipt -PassThru |
            ForEach-Object { $rejected.Add($_) } } | Should -Throw '*localization-byte-boundary*integrity_receipt_invalid_json*'
        $rejected.Count | Should -Be 1
        $report = Get-Content -LiteralPath $rejected[0].validationReportPath -Raw | ConvertFrom-Json -AsHashtable
        $report.checks['luajit-install-integrity'].result | Should -BeExactly 'passed'
        $report.checks['localization-byte-boundary'].result | Should -BeExactly 'rejected'
        $rejected[0].luajitIntegrity | Should -BeExactly 'blocked (receipt verification failed)'
        $rejected[0].luajitIntegrityReason | Should -BeExactly 'integrity_receipt_invalid_json'
        $rejected[0].luajitProvenance | Should -BeExactly 'NOT VERIFIED (no independent build witness)'
        $rejected[0].Contains('luajitReceiptSha256Prefix') | Should -BeFalse

        $missingCompilerReceipt = Join-Path $TestDrive 'missing-luajit-install-receipt.json'
        $phaseMarker = 'not evaluated (phase does not run LuaJIT)'
        $security = & $validatorPath -StatePath $statePath -LuaJitReceiptPath $missingCompilerReceipt -SecurityPayloadOnly -CheckOnly -PassThru
        $security.luajitIntegrity | Should -BeExactly $phaseMarker
        $security.luajitProvenance | Should -BeExactly 'NOT VERIFIED (no independent build witness)'
        $completion = [Collections.Generic.List[object]]::new()
        { & $validatorPath -StatePath $statePath -LuaJitReceiptPath $missingCompilerReceipt -ReviewCompletion -CheckOnly -PassThru |
            ForEach-Object { $completion.Add($_) } } | Should -Throw '*Review completion validation rejected*'
        $completion.Count | Should -Be 1
        $completion[0].luajitIntegrity | Should -BeExactly $phaseMarker
        $completion[0].luajitProvenance | Should -BeExactly 'NOT VERIFIED (no independent build witness)'
        { & $validatorPath -StatePath $statePath -LuaJitReceiptPath $missingCompilerReceipt -PassThru } |
            Should -Throw '*integrity_receipt_unreadable*'
        (Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json).candidateGate.status | Should -Be 'rejected'
        $gate = & $validatorPath -StatePath $statePath -PassThru
        $gate.result | Should -Be 'passed'
        $gate.luajitIntegrity | Should -BeExactly 'none (no receipt supplied)'
        $gate.luajitProvenance | Should -BeExactly 'NOT VERIFIED (no independent build witness)'

        $installManifest = Get-Content -LiteralPath $state.installManifest.path -Raw | ConvertFrom-Json -AsHashtable
        $localizationManifestEntry = @($installManifest.files | Where-Object { $_.path -eq 'scripts/mods/ExampleMod/ExampleMod_localization.lua' })
        $localizationManifestEntry.Count | Should -Be 1
        $localizationManifestEntry[0].sha256 | Should -Be ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($finalBytes)).ToLowerInvariant())

        foreach ($stageName in @('claim', 'verify-source', 'extract', 'install', 'localization', 'build-commits', 'validate')) {
            $state.stageTimings[$stageName].result | Should -Be 'passed'
            $state.stageTimings[$stageName].waitingMilliseconds | Should -BeGreaterOrEqual 0
            ([int64]$state.stageTimings[$stageName].activeMilliseconds + [int64]$state.stageTimings[$stageName].waitingMilliseconds) |
                Should -Be ([int64]$state.stageTimings[$stageName].wallClockMilliseconds)
            $state.stageTimings[$stageName].artifactSha256 | Should -Match '^[0-9a-f]{64}$'
        }
        $headBeforeRerun = (& git -C $state.worktreePath rev-parse HEAD).Trim()
        (& $runnerPath claim -RepositoryRoot $fixtureRepo -StatePath $statePath -PassThru).idempotent | Should -Be $true
        (& $runnerPath install -RepositoryRoot $fixtureRepo -StatePath $statePath -PassThru).idempotent | Should -Be $true
        $rerun = & $runnerPath build-commits -RepositoryRoot $fixtureRepo -StatePath $statePath -PassThru
        $rerun.idempotent | Should -Be $true
        (& git -C $state.worktreePath rev-parse HEAD).Trim() | Should -Be $headBeforeRerun

        $stateBytesBeforePinDrift = [IO.File]::ReadAllBytes($statePath)
        $ownerPath = [string]$state.modLockPath
        $ownerBytesBeforePinDrift = [IO.File]::ReadAllBytes($ownerPath)
        $sourceBytesBeforePinDrift = [IO.File]::ReadAllBytes([string]$state.archive.path)
        $runPinBytes = [IO.File]::ReadAllBytes([string]$state.workflowSourcePinPath)
        try {
            [IO.File]::AppendAllText([string]$state.workflowSourcePinPath, ' ', [Text.UTF8Encoding]::new($false))
            { & $runnerPath build-commits -RepositoryRoot $fixtureRepo -StatePath $statePath -PassThru } |
                Should -Throw '*Skill package drift*'
            [IO.File]::ReadAllBytes($statePath) | Should -Be $stateBytesBeforePinDrift
            [IO.File]::ReadAllBytes($ownerPath) | Should -Be $ownerBytesBeforePinDrift
            [IO.File]::ReadAllBytes([string]$state.archive.path) | Should -Be $sourceBytesBeforePinDrift
        }
        finally {
            [IO.File]::WriteAllBytes([string]$state.workflowSourcePinPath, $runPinBytes)
        }

        $receiptBytes = [IO.File]::ReadAllBytes($state.evidenceReceipt.path)
        Remove-Item -LiteralPath $state.evidenceReceipt.path
        { & $runnerPath build-commits -RepositoryRoot $fixtureRepo -StatePath $statePath -PassThru } |
            Should -Throw '*missing its recorded artifact*'
        [IO.File]::WriteAllBytes($state.evidenceReceipt.path, $receiptBytes)

        $incompleteBuildState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json -AsHashtable
        $incompleteBuildState.published = $false
        $incompleteBuildState.completedStages = @($incompleteBuildState.completedStages | Where-Object { $_ -ne 'build-commits' })
        $incompleteBuildState.Remove('buildCommitsRecovery')
        [IO.File]::WriteAllText($statePath, ($incompleteBuildState | ConvertTo-Json -Depth 40), [Text.UTF8Encoding]::new($false))
        { & $runnerPath build-commits -RepositoryRoot $fixtureRepo -StatePath $statePath -PassThru } |
            Should -Throw '*Recorded partial HEAD is not bound to the saved build-commits recovery evidence*'
        (& git -C $state.worktreePath rev-parse HEAD).Trim() | Should -Be $headBeforeRerun

        & git -C $state.worktreePath update-ref $remoteTrackingRef $headBeforeRerun
        $LASTEXITCODE | Should -Be 0
        $unpublishedState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json -AsHashtable
        $evidenceChainBeforeRepair = $unpublishedState.evidenceChain | ConvertTo-Json -Depth 20 -Compress
        $completedStagesBeforeRepair = @($unpublishedState.completedStages)
        { & $runnerPath build-commits -RepositoryRoot $fixtureRepo -StatePath $statePath -PassThru } |
            Should -Throw '*state said unpublished*remote-tracking branch already exists*'
        $repairedState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json -AsHashtable
        $repairedState.published | Should -BeTrue
        $repairedState.headOid | Should -Be $headBeforeRerun
        ($repairedState.evidenceChain | ConvertTo-Json -Depth 20 -Compress) | Should -Be $evidenceChainBeforeRepair
        @($repairedState.completedStages) | Should -Be $completedStagesBeforeRepair
        { & $runnerPath build-commits -RepositoryRoot $fixtureRepo -StatePath $statePath -PassThru } |
            Should -Throw '*append-only*'

        $baseMismatchState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json -AsHashtable
        $baseMismatchState.baseOid = $baseMismatchState.evidenceChain.c1Oid
        [IO.File]::WriteAllText($statePath, ($baseMismatchState | ConvertTo-Json -Depth 40), [Text.UTF8Encoding]::new($false))
        { & $validatorPath -StatePath $statePath -PassThru } |
            Should -Throw '*base-c0-identity*State base OID differs from C0*'
        (Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json).candidateGate.status | Should -Be 'rejected'

        $tamperState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json -AsHashtable
        $tamperState.baseOid = $tamperState.evidenceChain.c0Oid
        $tamperState.published = $false
        $tamperState.status = 'candidate-committed'
        $tamperState.completedStages = @($tamperState.completedStages + 'build-commits' | Sort-Object -Unique)
        [IO.File]::WriteAllText($statePath, ($tamperState | ConvertTo-Json -Depth 40), [Text.UTF8Encoding]::new($false))
        $tamperedBytes = [IO.File]::ReadAllBytes($finalLocalizationPath)
        $tamperedBytes[0] = $tamperedBytes[0] -bxor 1
        [IO.File]::WriteAllBytes($finalLocalizationPath, $tamperedBytes)
        { & $validatorPath -StatePath $statePath -PassThru } | Should -Throw '*rejected*'
        (Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json).candidateGate.status | Should -Be 'rejected'
    }

    # Scenario: A claimed ZIP uses a traversal path even though its state and identity lock otherwise match.
    # Purpose: Execute the hostile archive boundary and prove verification fails before extraction.
    It 'InterT210_RejectsArchivePathTraversalBeforeExtraction' {
        $runId = [guid]::NewGuid().ToString()
        $short = $runId.Replace('-', '').Substring(0, 8)
        $runRoot = Join-Path $TestDrive "AI Auto Update/In Progress/examplemod-$short"
        $artifactsRoot = Join-Path $runRoot 'artifacts'
        $modRelativePath = 'Warhammer 40,000 DARKTIDE/mods/ExampleMod'
        $lockKey = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($modRelativePath.ToLowerInvariant()))).ToLowerInvariant()
        $lockPath = Join-Path $TestDrive "AI Auto Update/In Progress/.locks/mod/$lockKey.lock"
        New-Item -ItemType Directory -Path $artifactsRoot -Force | Out-Null
        New-Item -ItemType Directory -Path (Split-Path -Parent $lockPath) -Force | Out-Null
        $archivePath = Join-Path $runRoot 'hostile.zip'
        $archiveStream = [IO.File]::Open($archivePath, [IO.FileMode]::CreateNew)
        $archive = [IO.Compression.ZipArchive]::new($archiveStream, [IO.Compression.ZipArchiveMode]::Create, $false)
        try {
            $entry = $archive.CreateEntry('ExampleMod/../../escape.lua')
            $entryStream = $entry.Open()
            try { $entryStream.WriteByte(65) } finally { $entryStream.Dispose() }
        }
        finally { $archive.Dispose(); $archiveStream.Dispose() }
        $statePath = Join-Path $runRoot 'state.json'
        $state = [ordered]@{
            schemaVersion = 14
            runId = $runId
            statePath = $statePath
            repositoryRoot = $TestDrive
            status = 'worktree-ready'
            runRoot = $runRoot
            artifactsRoot = $artifactsRoot
            modLockPath = $lockPath
            modLockKey = $lockKey
            mod = 'ExampleMod'
            repoModDirectory = 'ExampleMod'
            modRelativePath = $modRelativePath
            archive = [ordered]@{
                path = $archivePath
                sha256 = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash.ToLowerInvariant()
            }
            completedStages = @()
            stageTimings = [ordered]@{}
        }
        $null = Set-TestRunSkillSourcePin -State $state -SourcePinPath $script:skillSourcePinPath
        [IO.File]::WriteAllText($statePath, ($state | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
        $owner = [ordered]@{
            schemaVersion = 3; state = 'held'
            runId = $runId; canonicalModRelativePath = $modRelativePath; modLockKey = $lockKey
            plannedStatePath = $statePath; statePath = $statePath
            reservationToken = [guid]::NewGuid().ToString('N'); workerToken = $null
            machineName = $null; workerId = $null; workerProcessStartTicks = $null
            leaseMode = 'reserved'; reservationState = 'between-stages'; heartbeat = [DateTimeOffset]::UtcNow.ToString('o')
            expiresAt = [DateTimeOffset]::UtcNow.AddMinutes(30).ToString('o')
            platform = if ($IsWindows) { 'windows' } elseif ($IsMacOS) { 'macos' } else { 'linux' }
            lockPrimitive = 'dotnet-fileshare-none'
        }
        [IO.File]::WriteAllText($lockPath, ($owner | ConvertTo-Json), [Text.UTF8Encoding]::new($false))

        { & $runnerPath verify-source -RepositoryRoot $TestDrive -StatePath $statePath -PassThru } |
            Should -Throw '*path traversal*'
        $failedState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-TestJson -AsHashtable
        $failedState.status | Should -Be 'waiting-user'
        $failedState.lastError.stage | Should -Be 'verify-source'
        $failedState.stageTimings.'verify-source'.result | Should -Be 'failed'
        $failedState.stageTimings.'verify-source'.attempt | Should -Be 1
        $failedState.stageTimings.'verify-source'.attempts.Count | Should -Be 1
        ([int64]$failedState.stageTimings.'verify-source'.activeMilliseconds +
            [int64]$failedState.stageTimings.'verify-source'.waitingMilliseconds) |
            Should -Be ([int64]$failedState.stageTimings.'verify-source'.wallClockMilliseconds)
        Test-Path -LiteralPath (Join-Path $runRoot 'staging/extracted') | Should -Be $false
    }

    # Scenario: A ZIP has the wrong canonical root, unsafe entry types, reserved names, or file/ancestor collisions.
    # Purpose: Execute identity, link/reparse/special-type, device-path, and normalized collision blocks before extraction.
    It 'InterT220_RejectsInvalidRootSymlinkAndDeviceNameArchives' {
        foreach ($case in @('invalid-root', 'symlink', 'reparse-point', 'unix-special', 'reserved-device', 'file-ancestor-collision')) {
            $runId = [guid]::NewGuid().ToString()
            $short = $runId.Replace('-', '').Substring(0, 8)
            $runRoot = Join-Path $TestDrive "AI Auto Update/In Progress/examplemod-$short"
            $artifactsRoot = Join-Path $runRoot 'artifacts'
            $modRelativePath = 'Warhammer 40,000 DARKTIDE/mods/ExampleMod'
            $lockKey = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($modRelativePath.ToLowerInvariant()))).ToLowerInvariant()
            $lockPath = Join-Path $TestDrive "AI Auto Update/In Progress/.locks/mod/$lockKey.lock"
            New-Item -ItemType Directory -Path $artifactsRoot -Force | Out-Null
            New-Item -ItemType Directory -Path (Split-Path -Parent $lockPath) -Force | Out-Null
            $archivePath = Join-Path $runRoot "$case.zip"
            $archiveStream = [IO.File]::Open($archivePath, [IO.FileMode]::CreateNew)
            $archive = [IO.Compression.ZipArchive]::new($archiveStream, [IO.Compression.ZipArchiveMode]::Create, $false)
            try {
                $entryName = switch ($case) {
                    'invalid-root' { 'OtherMod/file.lua' }
                    'symlink' { 'ExampleMod/link.lua' }
                    'reparse-point' { 'ExampleMod/reparse.lua' }
                    'unix-special' { 'ExampleMod/fifo.lua' }
                    'reserved-device' { 'ExampleMod/NUL' }
                    'file-ancestor-collision' { 'ExampleMod/node' }
                }
                $entry = $archive.CreateEntry($entryName)
                if ($case -eq 'symlink') { $entry.ExternalAttributes = [BitConverter]::ToInt32([BitConverter]::GetBytes([uint32]2684354560), 0) }
                if ($case -eq 'reparse-point') { $entry.ExternalAttributes = [int][IO.FileAttributes]::ReparsePoint }
                if ($case -eq 'unix-special') { $entry.ExternalAttributes = [BitConverter]::ToInt32([BitConverter]::GetBytes([uint32]268435456), 0) }
                $entryStream = $entry.Open()
                try { $entryStream.WriteByte(65) } finally { $entryStream.Dispose() }
                if ($case -eq 'file-ancestor-collision') {
                    $child = $archive.CreateEntry('ExampleMod/node/child.lua')
                    $childStream = $child.Open()
                    try { $childStream.WriteByte(66) } finally { $childStream.Dispose() }
                }
            }
            finally { $archive.Dispose(); $archiveStream.Dispose() }

            $statePath = Join-Path $runRoot 'state.json'
            $state = [ordered]@{
                schemaVersion = 14
                runId = $runId; statePath = $statePath; repositoryRoot = $TestDrive; status = 'worktree-ready'; runRoot = $runRoot
                artifactsRoot = $artifactsRoot; mod = 'ExampleMod'; modLockPath = $lockPath; modLockKey = $lockKey
                repoModDirectory = 'ExampleMod'; modRelativePath = $modRelativePath
                archive = [ordered]@{ path = $archivePath; sha256 = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash.ToLowerInvariant() }
                completedStages = @(); stageTimings = [ordered]@{}
            }
            $null = Set-TestRunSkillSourcePin -State $state -SourcePinPath $script:skillSourcePinPath
            [IO.File]::WriteAllText($statePath, ($state | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
            $owner = [ordered]@{
                schemaVersion = 3; state = 'held'
                runId = $runId; canonicalModRelativePath = $modRelativePath; modLockKey = $lockKey
                plannedStatePath = $statePath; statePath = $statePath
                reservationToken = [guid]::NewGuid().ToString('N'); workerToken = $null
                machineName = $null; workerId = $null; workerProcessStartTicks = $null
                leaseMode = 'reserved'; reservationState = 'between-stages'; heartbeat = [DateTimeOffset]::UtcNow.ToString('o')
                expiresAt = [DateTimeOffset]::UtcNow.AddMinutes(30).ToString('o')
                platform = if ($IsWindows) { 'windows' } elseif ($IsMacOS) { 'macos' } else { 'linux' }
                lockPrimitive = 'dotnet-fileshare-none'
            }
            [IO.File]::WriteAllText($lockPath, ($owner | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
            $expected = switch ($case) {
                'invalid-root' { '*Invalid archive root*' }
                'symlink' { '*symlink rejected*' }
                'reparse-point' { '*reparse point rejected*' }
                'unix-special' { '*special entry type rejected*' }
                'reserved-device' { '*reserved Windows device name*' }
                'file-ancestor-collision' { '*file/ancestor archive path collision rejected*' }
            }
            { & $runnerPath verify-source -RepositoryRoot $TestDrive -StatePath $statePath -PassThru } | Should -Throw $expected
            Test-Path -LiteralPath (Join-Path $runRoot 'staging/extracted') | Should -Be $false
        }
    }

    # Scenario: A ZIP or SDK-backed RAR fixture introduces a DLL that did not exist at C0.
    # Purpose: Require one exact archive/path/file-SHA approval and record that disposition in extraction evidence.
    It 'InterT221_RequiresAnExactApprovalForAChangedRiskyPayload_<format>' -ForEach @(@{format='zip'},@{format='rar'}) {
        $pinPath = $script:skillSourcePinPath
        $repository = Join-Path $TestDrive "payload-security-$format"
        $runId = '56565656-6666-4777-8888-999999999999'
        $modRelativePath = 'Warhammer 40,000 DARKTIDE/mods/ExampleMod'
        $lockKey = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($modRelativePath.ToLowerInvariant()))).ToLowerInvariant()
        $runRoot = Join-Path $repository 'AI Auto Update/In Progress/examplemod-56565656'
        $artifactsRoot = Join-Path $runRoot 'artifacts'
        $lockPath = Join-Path $repository "AI Auto Update/In Progress/.locks/mod/$lockKey.lock"
        New-Item -ItemType Directory -Path $artifactsRoot, (Split-Path -Parent $lockPath), (Join-Path $runRoot 'source'), (Join-Path $repository $modRelativePath) -Force | Out-Null
        & git -C $repository init --quiet --initial-branch=main
        & git -C $repository config user.name 'Fixture User'
        & git -C $repository config user.email 'fixture@example.invalid'
        [IO.File]::WriteAllText((Join-Path $repository $modRelativePath 'existing.lua'), "return {}`n", [Text.UTF8Encoding]::new($false))
        & git -C $repository add -- $modRelativePath
        & git -C $repository commit --quiet -m 'base'
        $c0 = (& git -C $repository rev-parse HEAD).Trim()

        $archivePath = Join-Path $runRoot "source/payload.$format"
        $payloadBytes = [byte[]](0x4D, 0x5A, 0x01, 0x02)
        if ($format -eq 'rar') {
            $fixture = Join-Path $TestDrive 'rar-skill'
            Copy-Item -LiteralPath $skillRoot -Destination $fixture -Recurse
            $fixtureScripts = Join-Path $fixture 'scripts'
            Rename-Item -LiteralPath (Join-Path $fixtureScripts 'rar_reader.py') -NewName 'reader_under_test.py'
            Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'support/rar_sdk_fixture.py') -Destination (Join-Path $fixtureScripts 'rar_reader.py')
            $pinPath = New-TestSkillSourcePin -SkillRoot $fixture -RepositorySkillPath 'skills/auto-update-darktide-mod' -OutputPath (Join-Path $TestDrive 'rar-pin.json')
            $runnerPath = Join-Path $fixtureScripts 'mod-update.ps1'
            $validatorPath = Join-Path $fixtureScripts 'Test-ModUpdateCandidate.ps1'
            $header = [byte[]](82,97,114,33,26,7,1,0)
            $json = ConvertTo-Json -InputObject @(@{name='ExampleMod/payload.dll'; size=4; data=[Text.Encoding]::ASCII.GetString($payloadBytes)})
            [IO.File]::WriteAllBytes($archivePath, [byte[]]($header + [Text.Encoding]::UTF8.GetBytes($json)))
        } else {
            $archive = [IO.Compression.ZipFile]::Open($archivePath, 'Create')
            try {
                $entry = $archive.CreateEntry('ExampleMod/payload.dll')
                $entryStream = $entry.Open()
                try { $entryStream.Write($payloadBytes, 0, $payloadBytes.Length) } finally { $entryStream.Dispose() }
            } finally { $archive.Dispose() }
        }
        $archiveSha = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash.ToLowerInvariant()
        $payloadSha = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($payloadBytes)).ToLowerInvariant()
        $statePath = Join-Path $runRoot 'state.json'
        $state = [ordered]@{
            schemaVersion = 15; workflowSchemaVersion = 15; runId = $runId; statePath = $statePath
            repositoryRoot = $repository; status = 'worktree-ready'; runRoot = $runRoot; artifactsRoot = $artifactsRoot
            worktreePath = $repository; mod = 'ExampleMod'; repoModDirectory = 'ExampleMod'; modRelativePath = $modRelativePath
            modLockPath = $lockPath; modLockKey = $lockKey; baseOid = $c0
            evidenceChain = [ordered]@{ c0Oid = $c0 }
            archive = [ordered]@{ path = $archivePath; filename = "payload.$format"; size = (Get-Item -LiteralPath $archivePath).Length; sha256 = $archiveSha }
            securityOverrides = @(); completedStages = @(); stageTimings = [ordered]@{}
        }
        if ($format -eq 'rar') { $state.archive.format = $format }
        $null = Set-TestRunSkillSourcePin -State $state -SourcePinPath $pinPath
        [IO.File]::WriteAllText($statePath, ($state | ConvertTo-Json -Depth 20), [Text.UTF8Encoding]::new($false))
        [ordered]@{
            schemaVersion = 3; state = 'held'; runId = $runId; canonicalModRelativePath = $modRelativePath; modLockKey = $lockKey
            plannedStatePath = $statePath; statePath = $statePath; reservationToken = [guid]::NewGuid().ToString('N')
            workerToken = $null; machineName = $null; workerId = $null; workerProcessStartTicks = $null
            leaseMode = 'reserved'; reservationState = 'between-stages'; heartbeat = [DateTimeOffset]::UtcNow.ToString('o')
            expiresAt = [DateTimeOffset]::UtcNow.AddMinutes(30).ToString('o')
            platform = if ($IsWindows) { 'windows' } elseif ($IsMacOS) { 'macos' } else { 'linux' }
            lockPrimitive = 'dotnet-fileshare-none'
        } | ConvertTo-Json | Set-Content -LiteralPath $lockPath -NoNewline

        try {
            (& $runnerPath verify-source -RepositoryRoot $repository -StatePath $statePath -PassThru).result | Should -Be 'passed'
            { & $runnerPath extract -RepositoryRoot $repository -StatePath $statePath -PassThru } |
                Should -Throw '*Security approval required for changed risky archive payload*'
            (Get-Content -LiteralPath $statePath -Raw | ConvertFrom-TestJson -AsHashtable).status | Should -Be 'waiting-user'

            $approvalPath = Join-Path $TestDrive 'payload-approval.json'
            [IO.File]::WriteAllText($approvalPath, ([ordered]@{
                schemaVersion = 1; runId = $runId; archiveSha256 = $archiveSha
                approvals = @([ordered]@{ relativePath = 'ExampleMod/payload.dll'; fileSha256 = $payloadSha })
            } | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
            (& $runnerPath extract -RepositoryRoot $repository -StatePath $statePath -SecurityOverridePath $approvalPath -PassThru).result | Should -Be 'passed'
            $finalState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-TestJson -AsHashtable
            (Get-FileHash -LiteralPath $finalState.securityOverrideReceipt.path -Algorithm SHA256).Hash.ToLowerInvariant() |
                Should -Be $finalState.securityOverrideReceipt.sha256
            $manifest = Get-Content -LiteralPath $finalState.extractionManifest.path -Raw | ConvertFrom-TestJson -AsHashtable
            $payload = @($manifest.files | Where-Object path -eq 'ExampleMod/payload.dll')[0]
            $payload.securityDisposition.result | Should -Be 'approved-exact-tuple'
            $payload.securityDisposition.archiveSha256 | Should -Be $archiveSha
            $payload.securityDisposition.fileSha256 | Should -Be $payloadSha
            (& $validatorPath -StatePath $statePath -SecurityPayloadOnly -PassThru).result | Should -Be 'passed'

            $approvalArtifact = Get-Content -LiteralPath $finalState.securityOverrideReceipt.path -Raw | ConvertFrom-TestJson -AsHashtable
            $approvalArtifact.approvals[0].fileSha256 = ('0' * 64)
            [IO.File]::WriteAllText($finalState.securityOverrideReceipt.path, ($approvalArtifact | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
            { & $validatorPath -StatePath $statePath -SecurityPayloadOnly -PassThru } |
                Should -Throw '*Security override receipt SHA-256 changed*'
        } finally {
            if ($format -eq 'rar') {
                # The copied Skill imports its own modules into this Pester host.
                $fixtureModuleRoot = [IO.Path]::GetFullPath($fixtureScripts)
                Get-Module -All | Where-Object {
                    $_.Path -and [IO.Path]::GetDirectoryName($_.Path) -eq $fixtureModuleRoot
                } | Remove-Module -Force
            }
        }
    }

    # Scenario: A valid-looking state keeps the canonical reservation path string, but that directory is replaced by a junction.
    # Purpose: Reject the physical reservation boundary before reading or writing owner.json outside the repository.
    It 'InterT225_RejectsAReparseModReservationBeforeReadingItsOwner' {
        $repository = Join-Path $TestDrive 'reservation-reparse-repository'
        $runId = '57575757-6666-4777-8888-999999999999'
        $modRelativePath = 'Warhammer 40,000 DARKTIDE/mods/ExampleMod'
        $lockKeyBytes = [Text.Encoding]::UTF8.GetBytes($modRelativePath.ToLowerInvariant())
        $lockKey = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($lockKeyBytes)).ToLowerInvariant()
        $runRoot = Join-Path $repository 'AI Auto Update/In Progress/examplemod-57575757'
        $artifactsRoot = Join-Path $runRoot 'artifacts'
        $lockParent = Join-Path $repository 'AI Auto Update/In Progress/.locks/mod'
        $lockPath = Join-Path $lockParent "$lockKey.lock"
        $outside = Join-Path $TestDrive 'reservation-reparse-outside'
        New-Item -ItemType Directory -Path $artifactsRoot, $lockParent, $outside -Force | Out-Null

        $archivePath = Join-Path $runRoot 'hostile.zip'
        $archiveStream = [IO.File]::Open($archivePath, [IO.FileMode]::CreateNew)
        $archive = [IO.Compression.ZipArchive]::new($archiveStream, [IO.Compression.ZipArchiveMode]::Create, $false)
        try {
            $entry = $archive.CreateEntry('ExampleMod/../../escape.lua')
            $entryStream = $entry.Open()
            try { $entryStream.WriteByte(65) } finally { $entryStream.Dispose() }
        }
        finally { $archive.Dispose(); $archiveStream.Dispose() }

        $statePath = Join-Path $runRoot 'state.json'
        $state = [ordered]@{
            schemaVersion = 15; workflowSchemaVersion = 15; runId = $runId; statePath = $statePath
            repositoryRoot = $repository; status = 'worktree-ready'; runRoot = $runRoot; artifactsRoot = $artifactsRoot
            mod = 'ExampleMod'; repoModDirectory = 'ExampleMod'; modRelativePath = $modRelativePath
            modLockPath = $lockPath; modLockKey = $lockKey
            archive = [ordered]@{ path = $archivePath; sha256 = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash.ToLowerInvariant() }
            completedStages = @(); stageTimings = [ordered]@{}
        }
        $null = Set-TestRunSkillSourcePin -State $state -SourcePinPath $script:skillSourcePinPath
        [IO.File]::WriteAllText($statePath, ($state | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
        $owner = [ordered]@{
            schemaVersion = 2
            runId = $runId; canonicalModRelativePath = $modRelativePath; modLockKey = $lockKey
            plannedStatePath = $statePath; statePath = $statePath
            reservationToken = [guid]::NewGuid().ToString('N'); workerToken = $null
            machineName = $null; workerId = $null; workerProcessStartTicks = $null
            leaseMode = 'reserved'; reservationState = 'between-stages'; heartbeat = [DateTimeOffset]::UtcNow.ToString('o')
        }
        $ownerPath = Join-Path $outside 'owner.json'
        [IO.File]::WriteAllText($ownerPath, ($owner | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
        $ownerBefore = [IO.File]::ReadAllBytes($ownerPath)
        New-TestReparsePoint -Path $lockPath -Target $outside | Out-Null

        { & $runnerPath verify-source -RepositoryRoot $repository -StatePath $statePath -PassThru } |
            Should -Throw '*reparse*'
        [Convert]::ToHexString([IO.File]::ReadAllBytes($ownerPath)) | Should -Be ([Convert]::ToHexString($ownerBefore))
        Test-Path -LiteralPath (Join-Path $runRoot 'staging/extracted') | Should -Be $false
    }

    # Scenario: State retains the canonical lock key and owner while changing the MOD path protected by that reservation.
    # Purpose: Bind every resume to the exact canonical MOD path, fixed run root, and planned state path instead of trusting the lock key alone.
    It 'InterT226_RejectsAStateThatChangesTheCanonicalReservationTuple' {
        $repository = Join-Path $TestDrive 'reservation-tuple-repository'
        $runId = '58585858-6666-4777-8888-999999999999'
        $modRelativePath = 'Warhammer 40,000 DARKTIDE/mods/ExampleMod'
        $lockKey = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($modRelativePath.ToLowerInvariant()))).ToLowerInvariant()
        $runRoot = Join-Path $repository 'AI Auto Update/In Progress/examplemod-58585858'
        $artifactsRoot = Join-Path $runRoot 'artifacts'
        $lockPath = Join-Path $repository "AI Auto Update/In Progress/.locks/mod/$lockKey.lock"
        New-Item -ItemType Directory -Path $artifactsRoot, (Split-Path -Parent $lockPath) -Force | Out-Null
        $archivePath = Join-Path $runRoot 'hostile.zip'
        $archiveStream = [IO.File]::Open($archivePath, [IO.FileMode]::CreateNew)
        $archive = [IO.Compression.ZipArchive]::new($archiveStream, [IO.Compression.ZipArchiveMode]::Create, $false)
        try {
            $entry = $archive.CreateEntry('ExampleMod/../../escape.lua')
            $entryStream = $entry.Open()
            try { $entryStream.WriteByte(65) } finally { $entryStream.Dispose() }
        }
        finally { $archive.Dispose(); $archiveStream.Dispose() }

        $statePath = Join-Path $runRoot 'state.json'
        $state = [ordered]@{
            schemaVersion = 15; workflowSchemaVersion = 15; runId = $runId; statePath = $statePath
            repositoryRoot = $repository; status = 'worktree-ready'; runRoot = $runRoot; artifactsRoot = $artifactsRoot
            mod = 'ExampleMod'; repoModDirectory = 'ExampleMod'
            modRelativePath = 'Warhammer 40,000 DARKTIDE/mods/OtherMod'
            modLockPath = $lockPath; modLockKey = $lockKey
            archive = [ordered]@{ path = $archivePath; sha256 = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash.ToLowerInvariant() }
            completedStages = @(); stageTimings = [ordered]@{}
        }
        $null = Set-TestRunSkillSourcePin -State $state -SourcePinPath $script:skillSourcePinPath
        [IO.File]::WriteAllText($statePath, ($state | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
        [ordered]@{
            schemaVersion = 3; state = 'held'
            runId = $runId; canonicalModRelativePath = $modRelativePath; modLockKey = $lockKey
            plannedStatePath = $statePath; statePath = $statePath
            reservationToken = [guid]::NewGuid().ToString('N'); workerToken = $null
            machineName = $null; workerId = $null; workerProcessStartTicks = $null
            leaseMode = 'reserved'; reservationState = 'between-stages'; heartbeat = [DateTimeOffset]::UtcNow.ToString('o')
            expiresAt = [DateTimeOffset]::UtcNow.AddMinutes(30).ToString('o')
            platform = if ($IsWindows) { 'windows' } elseif ($IsMacOS) { 'macos' } else { 'linux' }
            lockPrimitive = 'dotnet-fileshare-none'
        } | ConvertTo-Json | Set-Content -LiteralPath $lockPath -NoNewline

        { & $runnerPath verify-source -RepositoryRoot $repository -StatePath $statePath -PassThru } |
            Should -Throw '*canonical reservation tuple*'
        Test-Path -LiteralPath (Join-Path $runRoot 'staging/extracted') | Should -Be $false
    }
}
