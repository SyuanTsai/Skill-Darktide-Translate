# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0

Describe 'Manual LuaJIT installer' {
    BeforeAll {
        Set-StrictMode -Version Latest
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $repoRoot = Split-Path -Parent $PSScriptRoot
        $fixtureRoot = Resolve-TestPhysicalPath $TestDrive
        $fixtureRepo = Join-Path $fixtureRoot 'repo'
        $checkout = Join-Path $fixtureRoot 'source checkout'
        $sourceFiles = Join-Path $checkout 'src'
        $jitDirectory = Join-Path $sourceFiles 'jit'
        New-Item -ItemType Directory -Path $jitDirectory -Force | Out-Null
        & git -C $checkout init -q
        if ($LASTEXITCODE -ne 0) { throw 'Could not initialize offline LuaJIT fixture.' }
        & git -C $checkout -c user.name=Fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false `
            commit --allow-empty -qm 'Offline LuaJIT source fixture'
        if ($LASTEXITCODE -ne 0) { throw 'Could not commit offline LuaJIT fixture.' }
        $sourceCommit = (& git -C $checkout rev-parse HEAD).Trim()
        if ($LASTEXITCODE -ne 0) { throw 'Could not resolve offline LuaJIT fixture HEAD.' }

        $exeName = if ($IsWindows) { 'luajit.exe' } else { 'luajit' }
        $buildArtifact = Join-Path $sourceFiles $exeName
        [IO.File]::WriteAllText($buildArtifact, 'fake LuaJIT executable')
        [IO.File]::WriteAllText((Join-Path $jitDirectory 'vmdef.lua'), 'fake jit module')
        [void][IO.Directory]::CreateDirectory((Join-Path $jitDirectory 'nested'))
        [IO.File]::WriteAllText((Join-Path $jitDirectory 'nested/helper.lua'), 'fake nested jit module')
        if ($IsWindows) { [IO.File]::WriteAllText((Join-Path $sourceFiles 'lua51.dll'), 'fake DLL') }

        $pinRelative = 'skills/auto-update-darktide-mod/assets/luajit-pin.json'
        $originalPin = Join-Path $repoRoot $pinRelative
        $pin = Get-Content -LiteralPath $originalPin -Raw | ConvertFrom-Json -AsHashtable
        $pin['luajit']['commit'] = $sourceCommit
        $versionPrefix = [string]$pin['luajit']['expectedVersion']
        $versionBanner = "$versionPrefix -- fixture"
        $versionProbe = { param($Executable) $versionBanner }.GetNewClosure()
        $buildCommand = { param($SourcePath) Join-Path $SourcePath "src/$exeName" }.GetNewClosure()
        $fixturePin = Join-Path $fixtureRepo $pinRelative
        New-Item -ItemType Directory -Path (Split-Path -Parent $fixturePin) -Force | Out-Null
        $pin | ConvertTo-Json | Set-Content -LiteralPath $fixturePin
        $installerRelative = 'scripts/Install-LuaJit.ps1'
        $installer = Join-Path $fixtureRepo $installerRelative
        foreach ($relative in @($installerRelative, 'config/test-environment.json', 'skills/auto-update-darktide-mod/scripts/PathSafety.psm1')) {
            $target = Join-Path $fixtureRepo $relative
            New-Item -ItemType Directory -Path (Split-Path -Parent $target) -Force | Out-Null
            $source = Join-Path $repoRoot $relative
            if (Test-Path -LiteralPath $source -PathType Leaf) { Copy-Item -LiteralPath $source -Destination $target }
        }

        $priorReceipt = '{"schemaVersion":1,"pester":{"version":"6.2.0","installedAtUtc":"2026-11-28T10:59:36.8212406+05:45"},"powerShell":{"version":"7.7.0"},"other":[1,2]}'
        $testPwsh = Get-TestPowerShellExecutablePath
        $childInstaller = Join-Path $fixtureRoot 'Invoke-LuaJitFixture.ps1'
        @'
param($Installer, $ToolRoot, $Checkout, $ExecutableName, $Version, $NativePath, $Mode, [string] $CrashPhase, [string] $TempRoot)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (Get-Variable -Name LASTEXITCODE -ErrorAction SilentlyContinue) { throw 'LASTEXITCODE already exists in the discovery fixture.' }
$arguments = @{
    ToolRoot = $ToolRoot
    BuildCommandForTest = { param($SourcePath) Join-Path $SourcePath "src/$ExecutableName" }
    VersionProbeForTest = { param($Path) $Version }
}
if ($Checkout -cne '-') { $arguments.SourceDirectory = $Checkout }
if ($Mode -eq 'Discovery') {
    $arguments.NativeCommandsForTest = @{ VsWhere = @((Get-Process -Id $PID).Path, '-NoProfile', '-File', $NativePath) }
}
if ($CrashPhase) {
    # Simulate a killed process: Environment.Exit skips every catch and finally block in the installer.
    $arguments.TransactionHookForTest = { param($Phase) if ($Phase -ceq $CrashPhase) { [Environment]::Exit(86) } }.GetNewClosure()
}
if ($TempRoot) {
    foreach ($name in @('TMP', 'TEMP', 'TMPDIR')) { [Environment]::SetEnvironmentVariable($name, $TempRoot) }
    # Any clone attempt fails locally instead of reaching the network.
    $env:GIT_ALLOW_PROTOCOL = 'file'
}
& $Installer @arguments
'@ | Set-Content -LiteralPath $childInstaller -Encoding utf8

        function Invoke-CrashedLuaJitInstall([string] $Phase) {
            $message = & $testPwsh -NoProfile -File $childInstaller $installer $toolRoot $checkout $exeName $versionBanner unused Crash -CrashPhase $Phase 2>&1
            $LASTEXITCODE | Should -Be 86 -Because ($message -join "`n")
        }

        function New-FakeVsWhere {
            $installation = Join-Path $toolRoot 'Visual Studio fixture'
            $vcvarsPath = Join-Path $installation 'VC/Auxiliary/Build/vcvars64.bat'
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $vcvarsPath))
            [IO.File]::WriteAllText($vcvarsPath, 'fixture only; never executed')
            $fakeVsWhere = Join-Path $toolRoot 'fake vswhere.ps1'
            @'
[Console]::Out.Write((Join-Path $PSScriptRoot 'Visual Studio fixture') + [Environment]::NewLine)
exit 0
'@ | Set-Content -LiteralPath $fakeVsWhere -Encoding utf8
            $fakeVsWhere
        }

        function New-PreviousLuaJitInstall {
            [void][IO.Directory]::CreateDirectory($installDirectory)
            [IO.File]::WriteAllText($installedExecutable, 'previous LuaJIT executable')
            [IO.File]::WriteAllText($receiptPath, $priorReceipt)
        }

        function Test-LuaJitTestLinkEntry([IO.FileSystemInfo] $Entry) {
            ($Entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0 -or
                (-not [string]::IsNullOrWhiteSpace([string]$Entry.LinkType) -and [string]$Entry.LinkType -cne 'HardLink')
        }

        function New-LuaJitTestJunction([string] $Path, [string] $Target) {
            # Precondition for SYP-943: the link must exist, point at the target, and carry both a directory and a file
            # written through it. Some Windows hosts silently drop directory creation through junctions under %TEMP%,
            # so these fixtures live under the repo-local .test-tmp root and fail explicitly instead of skipping.
            $linkFull = [IO.Path]::GetFullPath($Path)
            $targetFull = [IO.Path]::GetFullPath($Target)
            $precondition = "Test precondition failed: junction could not be created under $(Split-Path -Parent $linkFull) (link '$linkFull' -> '$targetFull')"
            $linkType = if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }
            try { $null = New-Item -ItemType $linkType -Path $linkFull -Target $targetFull -ErrorAction Stop }
            catch { throw "${precondition}: $($_.Exception.Message)" }
            $item = Get-Item -LiteralPath $linkFull -Force -ErrorAction SilentlyContinue
            if ($null -eq $item -or [string]$item.LinkType -cne $linkType) { throw "${precondition}: expected a $linkType." }
            $separators = [char[]]@([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
            if (-not [IO.Path]::GetFullPath([string]$item.LinkTarget).TrimEnd($separators).Equals($targetFull.TrimEnd($separators), [StringComparison]::OrdinalIgnoreCase)) {
                throw "${precondition}: it points at '$($item.LinkTarget)'."
            }
            $probeLeaf = '.junction-probe-' + [guid]::NewGuid().ToString('N')
            $probeAtTarget = Join-Path $targetFull $probeLeaf
            try {
                try {
                    [void][IO.Directory]::CreateDirectory((Join-Path $linkFull $probeLeaf))
                    [IO.File]::WriteAllText((Join-Path (Join-Path $linkFull $probeLeaf) 'probe.txt'), $probeLeaf)
                }
                catch { throw "${precondition}: writing through it failed: $($_.Exception.Message)" }
                $probeFile = Join-Path $probeAtTarget 'probe.txt'
                if (-not ([IO.File]::Exists($probeFile) -and [IO.File]::ReadAllText($probeFile) -ceq $probeLeaf)) {
                    throw "${precondition}: a directory and file written through it did not reach the target."
                }
            }
            finally {
                if ([IO.File]::Exists((Join-Path $probeAtTarget 'probe.txt'))) { [IO.File]::Delete((Join-Path $probeAtTarget 'probe.txt')) }
                if ([IO.Directory]::Exists($probeAtTarget)) { [IO.Directory]::Delete($probeAtTarget, $false) }
            }
        }

        function Remove-LuaJitTestScratch([string] $Path) {
            # Remove fixture trees without ever following a link: links are unlinked as entries.
            if (-not [IO.Directory]::Exists($Path)) { return }
            foreach ($entry in @(Get-ChildItem -LiteralPath $Path -Force)) {
                if (Test-LuaJitTestLinkEntry $entry) {
                    if ($entry.PSIsContainer -and $IsWindows) { [IO.Directory]::Delete($entry.FullName, $false) }
                    else { [IO.File]::Delete($entry.FullName) }
                }
                elseif ($entry.PSIsContainer) { Remove-LuaJitTestScratch $entry.FullName }
                else {
                    $entry.Attributes = $entry.Attributes -band -bnot [IO.FileAttributes]::ReadOnly
                    [IO.File]::Delete($entry.FullName)
                }
            }
            [IO.Directory]::Delete($Path, $false)
        }

        function Invoke-LuaJitCloneInstall([string] $TemporaryRoot, [scriptblock] $Hook, [string] $WarningActionValue = 'SilentlyContinue') {
            # Exercise the default path that clones into luajit-install-<id> under the temporary directory. Git rewrites
            # the pinned upstream URL to the offline fixture checkout and refuses every non-file protocol.
            $names = @('TMP', 'TEMP', 'TMPDIR', 'GIT_ALLOW_PROTOCOL', 'GIT_CONFIG_COUNT', 'GIT_CONFIG_KEY_0', 'GIT_CONFIG_VALUE_0',
                'GIT_CONFIG_KEY_1', 'GIT_CONFIG_VALUE_1')
            $saved = @{}
            foreach ($name in $names) { $saved[$name] = [Environment]::GetEnvironmentVariable($name) }
            $fixtureExeName = $exeName
            $arguments = @{
                ToolRoot = $toolRoot
                VersionProbeForTest = $versionProbe
                BuildCommandForTest = {
                    param($SourcePath)
                    $src = Join-Path $SourcePath 'src'
                    [void][IO.Directory]::CreateDirectory((Join-Path $src 'jit'))
                    [IO.File]::WriteAllText((Join-Path $src $fixtureExeName), 'fake LuaJIT executable')
                    [IO.File]::WriteAllText((Join-Path $src 'jit/vmdef.lua'), 'fake jit module')
                    if ($IsWindows) { [IO.File]::WriteAllText((Join-Path $src 'lua51.dll'), 'fake DLL') }
                    Join-Path $src $fixtureExeName
                }.GetNewClosure()
            }
            if ($null -ne $Hook) { $arguments.TransactionHookForTest = $Hook }
            try {
                foreach ($name in @('TMP', 'TEMP', 'TMPDIR')) { [Environment]::SetEnvironmentVariable($name, $TemporaryRoot) }
                [Environment]::SetEnvironmentVariable('GIT_ALLOW_PROTOCOL', 'file')
                [Environment]::SetEnvironmentVariable('GIT_CONFIG_COUNT', '2')
                # A file:// URL takes the normal transport, so the clone holds its own objects rather than hard links.
                $checkoutUrl = 'file://' + $(if ($IsWindows) { '/' } else { '' }) + [IO.Path]::GetFullPath($checkout).Replace('\', '/')
                [Environment]::SetEnvironmentVariable('GIT_CONFIG_KEY_0', "url.$checkoutUrl.insteadOf")
                [Environment]::SetEnvironmentVariable('GIT_CONFIG_VALUE_0', 'https://github.com/LuaJIT/LuaJIT.git')
                # CI checkouts sit deep under the runner's work directory; the clone's pack paths exceed MAX_PATH there.
                [Environment]::SetEnvironmentVariable('GIT_CONFIG_KEY_1', 'core.longpaths')
                [Environment]::SetEnvironmentVariable('GIT_CONFIG_VALUE_1', 'true')
                $warnings = $null
                $output = @(& $installer @arguments -WarningVariable warnings -WarningAction $WarningActionValue 6>$null)
                [pscustomobject]@{ Output = $output; Warnings = @($warnings | ForEach-Object { [string]$_ }) }
            }
            finally {
                foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
            }
        }
    }

    BeforeEach {
        $toolRoot = Join-Path $fixtureRoot ('tool root ' + [guid]::NewGuid().ToString('N'))
        $installParent = Join-Path $toolRoot 'luajit'
        $installDirectory = Join-Path $installParent $sourceCommit
        $installedExecutable = Join-Path $installDirectory $exeName
        $receiptPath = Join-Path $toolRoot 'install-receipt.json'
        $transactionMarker = Join-Path $toolRoot '.luajit-install-transaction.json'
        $installArguments = @{
            ToolRoot = $toolRoot
            SourceDirectory = $checkout
            BuildCommandForTest = $buildCommand
            VersionProbeForTest = $versionProbe
        }
    }

    # Scenario: The tool root already contains a receipt for Pester and PowerShell.
    # Purpose: Publish all LuaJIT artifacts and merge the MOD #439 receipt fields.
    It 'InterT10_InstallsLuaJitAndPreservesOtherReceiptEntries' {
        [void][IO.Directory]::CreateDirectory($toolRoot)
        [IO.File]::WriteAllText($receiptPath, $priorReceipt)

        $output = @(& $installer @installArguments 6>&1)

        $output | Should -Contain $installedExecutable
        ($output -join "`n") | Should -Match 'pass .* explicitly as -LuaJitPath'
        ($output -join "`n") | Should -Match 'machine/build-specific'
        Get-Content -LiteralPath $installedExecutable -Raw | Should -BeExactly 'fake LuaJIT executable'
        Test-Path -LiteralPath (Join-Path $installDirectory 'jit/vmdef.lua') -PathType Leaf | Should -BeTrue
        if ($IsWindows) { Test-Path -LiteralPath (Join-Path $installDirectory 'lua51.dll') -PathType Leaf | Should -BeTrue }
        $receipt = Get-Content -LiteralPath $receiptPath -Raw | ConvertFrom-Json -AsHashtable -DateKind String
        ($receipt['luajit'].Keys -join ',') | Should -BeExactly 'commit,version,sha256,installedAtUtc,files'
        $receipt['luajit']['commit'] | Should -BeExactly $sourceCommit
        $receipt['luajit']['version'] | Should -BeExactly $versionBanner
        $receipt['luajit']['sha256'] | Should -BeExactly (Get-FileHash -LiteralPath $installedExecutable).Hash.ToLowerInvariant()
        [DateTimeOffset]::Parse($receipt['luajit']['installedAtUtc']).Offset | Should -Be ([TimeSpan]::Zero)
        $companions = @('jit/vmdef.lua', 'jit/nested/helper.lua')
        if ($IsWindows) { $companions += 'lua51.dll' }
        $receipt['luajit']['files'].Count | Should -Be $companions.Count
        foreach ($relativePath in $companions) {
            $receipt['luajit']['files'][$relativePath] | Should -BeExactly (Get-FileHash -LiteralPath (Join-Path $installDirectory $relativePath)).Hash.ToLowerInvariant()
        }
        $receipt.Remove('luajit')
        ($receipt | ConvertTo-Json -Compress) | Should -BeExactly $priorReceipt
    }

    # Scenario: A one-element receipt array contains a valid-looking object.
    # Purpose: Reject the array without rewriting it or calling the builder.
    It 'InterT12_RejectsArrayReceiptAndPreservesBytes' {
        [void][IO.Directory]::CreateDirectory($toolRoot)
        [IO.File]::WriteAllText($receiptPath, "[`n$priorReceipt`n]")
        $hash = (Get-FileHash -LiteralPath $receiptPath).Hash
        $installArguments['BuildCommandForTest'] = { throw 'Build must not run on an invalid receipt.' }

        { & $installer @installArguments } | Should -Throw '*Install receipt must be a JSON object*'

        (Get-FileHash -LiteralPath $receiptPath).Hash | Should -BeExactly $hash
        Test-Path -LiteralPath $installDirectory | Should -BeFalse
    }

    # Scenario: Another process holds the adjacent receipt lock.
    # Purpose: Fail within a bounded wait with a receipt-lock error.
    It 'InterT15_BoundsTheReceiptLockWaitAcrossProcesses' {
        [void][IO.Directory]::CreateDirectory($toolRoot)
        $lockPath = Join-Path $toolRoot '.luajit-install.lock'
        $lock = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
        try {
            $message = & $testPwsh -NoProfile -File $childInstaller $installer $toolRoot $checkout $exeName $versionBanner unused Lock 2>&1
            $childExitCode = $LASTEXITCODE
        }
        finally { $lock.Dispose() }

        $childExitCode | Should -Not -Be 0
        ($message -join "`n") | Should -Match 'Unable to acquire the LuaJIT install receipt lock within [1-9][0-9]* milliseconds'
        Test-Path -LiteralPath $receiptPath | Should -BeFalse
    }

    # Scenario: A prior run was killed after moving the current install to its recorded backup.
    # Purpose: Restore the old executable before attempting a build and remove only that transaction's files.
    It 'InterT17_RecoversInterruptedReplacementBeforeRetryingTheBuild' {
        & $installer @installArguments | Out-Null
        [IO.File]::WriteAllText($installedExecutable, 'previous LuaJIT executable')
        $oldReceipt = Get-Content -LiteralPath $receiptPath -Raw
        Invoke-CrashedLuaJitInstall 'BackedUp'
        Test-Path -LiteralPath $installDirectory | Should -BeFalse
        Test-Path -LiteralPath $transactionMarker | Should -BeTrue
        @(Get-ChildItem -LiteralPath $installParent -Filter "$sourceCommit.staging-*").Count | Should -Be 1
        @(Get-ChildItem -LiteralPath $toolRoot -Filter 'install-receipt.*.tmp').Count | Should -Be 1
        $installArguments['BuildCommandForTest'] = {
            if ([IO.File]::ReadAllText($installedExecutable) -cne 'previous LuaJIT executable') { throw 'Previous executable was not restored before building.' }
            throw 'simulated build failure after recovery'
        }.GetNewClosure()

        { & $installer @installArguments } | Should -Throw '*simulated build failure after recovery*'

        [IO.File]::ReadAllText($installedExecutable) | Should -BeExactly 'previous LuaJIT executable'
        [IO.File]::ReadAllText($receiptPath) | Should -BeExactly $oldReceipt
        @(Get-ChildItem -LiteralPath $installParent -Force).Name | Should -BeExactly $sourceCommit
        @(Get-ChildItem -LiteralPath $toolRoot -Filter 'install-receipt.*.tmp' -Force).Count | Should -Be 0
        Test-Path -LiteralPath $transactionMarker | Should -BeFalse
        $installArguments['BuildCommandForTest'] = $buildCommand
        & $installer @installArguments | Out-Null
        [IO.File]::ReadAllText($installedExecutable) | Should -BeExactly 'fake LuaJIT executable'
        @(Get-ChildItem -LiteralPath $installParent -Force).Name | Should -BeExactly $sourceCommit
    }

    # Scenario: An old backup from an unknown run is left, a companion of the current install changes, and the rebuild fails.
    # Purpose: Never swap in or delete a backup that no transaction marker owns; keep the current install and report the backup.
    It 'InterT18_KeepsUnrecordedBackupWhenTheRebuildFails' {
        & $installer @installArguments | Out-Null
        $receiptBefore = [IO.File]::ReadAllText($receiptPath)
        $staleBackup = "$installDirectory.backup-$([guid]::NewGuid().ToString('N'))"
        [void][IO.Directory]::CreateDirectory($staleBackup)
        [IO.File]::WriteAllText((Join-Path $staleBackup $exeName), 'old LuaJIT executable')
        $vmdef = Join-Path $installDirectory 'jit/vmdef.lua'
        [IO.File]::WriteAllText($vmdef, 'locally modified jit module')
        $installArguments['BuildCommandForTest'] = { throw 'simulated build failure' }
        $recoveryWarnings = $null
        $failure = $null

        try { & $installer @installArguments -WarningVariable recoveryWarnings -WarningAction SilentlyContinue | Out-Null }
        catch { $failure = $_ }

        "$failure" | Should -BeLike '*simulated build failure*'
        [IO.File]::ReadAllText($installedExecutable) | Should -BeExactly 'fake LuaJIT executable'
        [IO.File]::ReadAllText($vmdef) | Should -BeExactly 'locally modified jit module'
        [IO.File]::ReadAllText((Join-Path $staleBackup $exeName)) | Should -BeExactly 'old LuaJIT executable'
        [IO.File]::ReadAllText($receiptPath) | Should -BeExactly $receiptBefore
        ($recoveryWarnings -join "`n") | Should -BeLike "*$staleBackup*"
    }

    # Scenario: A replacement was killed after its backup, and the backup bytes changed afterwards.
    # Purpose: Refuse to restore a backup whose content differs from the recorded previous install, and delete nothing.
    It 'InterT19_RefusesTransactionBackupWhoseContentChanged' {
        & $installer @installArguments | Out-Null
        [IO.File]::WriteAllText($installedExecutable, 'previous LuaJIT executable')
        Invoke-CrashedLuaJitInstall 'BackedUp'
        $backup = @(Get-ChildItem -LiteralPath $installParent -Filter "$sourceCommit.backup-*" -Directory)
        $backup.Count | Should -Be 1
        [IO.File]::WriteAllText((Join-Path $backup[0].FullName $exeName), 'tampered LuaJIT executable')
        $markerBefore = [IO.File]::ReadAllText($transactionMarker)
        $installArguments['BuildCommandForTest'] = { throw 'Build must not run while the transaction is unresolved.' }

        { & $installer @installArguments } | Should -Throw '*cannot be recovered automatically*no longer matches the recorded previous install*'

        [IO.File]::ReadAllText((Join-Path $backup[0].FullName $exeName)) | Should -BeExactly 'tampered LuaJIT executable'
        [IO.File]::ReadAllText($transactionMarker) | Should -BeExactly $markerBefore
        Test-Path -LiteralPath $installDirectory | Should -BeFalse
    }

    # Scenario: A first install was killed after the directory was published and before the receipt was written.
    # Purpose: Complete the recorded publication on retry so the executable never stays without a receipt.
    It 'InterT21_CompletesFirstInstallInterruptedBeforeTheReceipt' {
        Invoke-CrashedLuaJitInstall 'Published'
        Test-Path -LiteralPath $installedExecutable -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath $receiptPath | Should -BeFalse
        Test-Path -LiteralPath $transactionMarker | Should -BeTrue
        $installArguments['BuildCommandForTest'] = { throw 'Build must not run after a recorded publication.' }

        $output = @(& $installer @installArguments 6>&1)

        ($output -join "`n") | Should -Match 'Completed the interrupted LuaJIT install transaction'
        ($output -join "`n") | Should -Match 'already installed and matches its receipt'
        $receipt = [IO.File]::ReadAllText($receiptPath) | ConvertFrom-Json -AsHashtable
        $receipt['luajit']['sha256'] | Should -BeExactly (Get-FileHash -LiteralPath $installedExecutable).Hash.ToLowerInvariant()
        Test-Path -LiteralPath $transactionMarker | Should -BeFalse
        @(Get-ChildItem -LiteralPath $toolRoot -Filter 'install-receipt.*.tmp' -Force).Count | Should -Be 0
        @(Get-ChildItem -LiteralPath $installParent -Force).Name | Should -BeExactly $sourceCommit
    }

    # Scenario: A first install was killed after the marker was written and before any install path changed.
    # Purpose: Discard the transaction's staging files and build again.
    It 'InterT21_DiscardsFirstInstallInterruptedBeforePublication' {
        Invoke-CrashedLuaJitInstall 'Prepared'
        Test-Path -LiteralPath $installDirectory | Should -BeFalse

        & $installer @installArguments | Should -BeExactly $installedExecutable

        Test-Path -LiteralPath $transactionMarker | Should -BeFalse
        @(Get-ChildItem -LiteralPath $installParent -Force).Name | Should -BeExactly $sourceCommit
        @(Get-ChildItem -LiteralPath $toolRoot -Filter '*.tmp' -Force).Count | Should -Be 0
    }

    # Scenario: A second invocation finds the same executable, version and receipt digest.
    # Purpose: Preserve the existing receipt and return the path without starting a build.
    It 'InterT20_ReusesVerifiedInstallWithoutRebuilding' {
        & $installer @installArguments | Out-Null
        $previous = Get-Content -LiteralPath $receiptPath -Raw
        $installArguments['BuildCommandForTest'] = { throw 'Build must not run on verified re-install.' }

        $output = @(& $installer @installArguments 6>&1)

        $output | Should -Contain $installedExecutable
        ($output -join "`n") | Should -Match 'already installed and matches its receipt'
        Get-Content -LiteralPath $receiptPath -Raw | Should -BeExactly $previous
    }

    # Scenario: A replacement was killed after its receipt was published, and unrelated residue sits beside it.
    # Purpose: Clean only the recorded transaction's files on the idempotent path and report residue no marker owns.
    It 'InterT22_CleansRecordedResidueAndKeepsUnownedResidue' {
        & $installer @installArguments | Out-Null
        [IO.File]::WriteAllText($installedExecutable, 'previous LuaJIT executable')
        Invoke-CrashedLuaJitInstall 'Committed'
        @(Get-ChildItem -LiteralPath $installParent -Filter "$sourceCommit.backup-*").Count | Should -Be 1
        $previous = [IO.File]::ReadAllText($receiptPath)
        $staging = "$installDirectory.staging-$([guid]::NewGuid().ToString('N'))"
        $temporary = Join-Path $toolRoot ('install-receipt.' + [guid]::NewGuid().ToString('N') + '.tmp')
        [void][IO.Directory]::CreateDirectory($staging)
        [IO.File]::WriteAllText($temporary, 'receipt from another tool')
        $installArguments['BuildCommandForTest'] = { throw 'Build must not run after successful publication.' }

        & $installer @installArguments -WarningVariable residueWarnings -WarningAction SilentlyContinue | Should -BeExactly $installedExecutable

        [IO.File]::ReadAllText($installedExecutable) | Should -BeExactly 'fake LuaJIT executable'
        [IO.File]::ReadAllText($receiptPath) | Should -BeExactly $previous
        @(Get-ChildItem -LiteralPath $installParent -Filter "$sourceCommit.backup-*").Count | Should -Be 0
        Test-Path -LiteralPath $transactionMarker | Should -BeFalse
        Test-Path -LiteralPath $staging | Should -BeTrue
        [IO.File]::ReadAllText($temporary) | Should -BeExactly 'receipt from another tool'
        ($residueWarnings -join "`n") | Should -BeLike "*$staging*"
        ($residueWarnings -join "`n") | Should -BeLike "*$temporary*"
    }

    # Scenario: A replacement was killed while deleting its backup, after part of the backup was already gone.
    # Purpose: Finish the cleanup on retry instead of treating the partly deleted backup as tampered (Codex 4932631954).
    It 'InterT23_FinishesBackupCleanupInterruptedPartway' {
        & $installer @installArguments | Out-Null
        [IO.File]::WriteAllText($installedExecutable, 'previous LuaJIT executable')
        Invoke-CrashedLuaJitInstall 'Discarding'
        @(Get-ChildItem -LiteralPath $installParent -Filter "$sourceCommit.backup-*").Count | Should -Be 0
        $discard = @(Get-ChildItem -LiteralPath $installParent -Filter "$sourceCommit.discard-*" -Directory)
        $discard.Count | Should -Be 1
        Test-Path -LiteralPath $transactionMarker | Should -BeTrue
        # Simulate a delete that removed some files before the process stopped.
        Remove-Item -LiteralPath (Join-Path $discard[0].FullName $exeName) -Force
        $receipt = [IO.File]::ReadAllText($receiptPath)
        $installArguments['BuildCommandForTest'] = { throw 'Build must not run after a committed publication.' }

        & $installer @installArguments | Should -BeExactly $installedExecutable

        [IO.File]::ReadAllText($installedExecutable) | Should -BeExactly 'fake LuaJIT executable'
        [IO.File]::ReadAllText($receiptPath) | Should -BeExactly $receipt
        Test-Path -LiteralPath $transactionMarker | Should -BeFalse
        @(Get-ChildItem -LiteralPath $installParent -Force).Name | Should -BeExactly $sourceCommit
    }

    # Scenario: A transaction's discard directory exists but the install directory is not the recorded new build.
    # Purpose: Stop without deleting anything, because the discarded previous install may be the only good copy.
    It 'InterT24_RefusesDiscardBesideAnUnrecordedInstall' {
        & $installer @installArguments | Out-Null
        [IO.File]::WriteAllText($installedExecutable, 'previous LuaJIT executable')
        Invoke-CrashedLuaJitInstall 'Discarding'
        $discard = @(Get-ChildItem -LiteralPath $installParent -Filter "$sourceCommit.discard-*" -Directory)
        [IO.File]::WriteAllText($installedExecutable, 'tampered LuaJIT executable')
        $installArguments['BuildCommandForTest'] = { throw 'Build must not run while the transaction is unresolved.' }

        { & $installer @installArguments } | Should -Throw '*cannot be recovered automatically*is not the recorded new build*'

        Test-Path -LiteralPath $discard[0].FullName | Should -BeTrue
        Test-Path -LiteralPath $transactionMarker | Should -BeTrue
        [IO.File]::ReadAllText($installedExecutable) | Should -BeExactly 'tampered LuaJIT executable'
    }

    # Scenario: Installed bytes or the full reported version diverge from the receipt.
    # Purpose: Rebuild an invalid install even when its version prefix is still correct.
    It 'InterT25_RebuildsAfter<Change>Mismatch' -ForEach @(@{ Change = 'Hash' }, @{ Change = 'Version' }) {
        & $installer @installArguments | Out-Null
        if ($Change -eq 'Hash') {
            # Keep the timestamp so only the hash comparison can reject the install.
            $stamp = [IO.File]::GetLastWriteTimeUtc($installedExecutable)
            [IO.File]::WriteAllText($installedExecutable, 'stale executable')
            [IO.File]::SetLastWriteTimeUtc($installedExecutable, $stamp)
        }
        else {
            $previous = Get-Content -LiteralPath $receiptPath -Raw
            [IO.File]::WriteAllText($receiptPath, $previous.Replace($versionBanner, "$versionPrefix -- stale"))
        }

        & $installer @installArguments | Out-Null

        Get-Content -LiteralPath $installedExecutable -Raw | Should -BeExactly 'fake LuaJIT executable'
        $receipt = Get-Content -LiteralPath $receiptPath -Raw | ConvertFrom-Json -AsHashtable
        $receipt['luajit']['version'] | Should -BeExactly $versionBanner
        $receipt['luajit']['sha256'] | Should -BeExactly (Get-FileHash -LiteralPath $installedExecutable).Hash.ToLowerInvariant()
    }

    # Scenario: The executable has been published more recently than the receipt with identical bytes.
    # Purpose: Treat an interrupted publication as uninstalled even if file hashes match.
    It 'InterT26_RebuildsWhenExecutableIsNewerThanReceipt' {
        & $installer @installArguments | Out-Null
        [IO.File]::SetLastWriteTimeUtc($installedExecutable, [IO.File]::GetLastWriteTimeUtc($receiptPath).AddMinutes(1))

        $output = @(& $installer @installArguments 6>&1)

        ($output -join "`n") | Should -Match 'LuaJIT installation completed'
        ([IO.File]::GetLastWriteTimeUtc($installedExecutable) -le [IO.File]::GetLastWriteTimeUtc($receiptPath)) | Should -BeTrue
    }

    # Scenario: The installed companions are missing or their bytes changed.
    # Purpose: Repair the required runtime files and verify other nested JIT modules by hash.
    It 'InterT27_Repairs<Change>CompanionFiles' -ForEach @(@{ Change = 'Missing' }, @{ Change = 'Modified' }) {
        & $installer @installArguments | Out-Null
        $vmdef = Join-Path $installDirectory 'jit/vmdef.lua'
        $helper = Join-Path $installDirectory 'jit/nested/helper.lua'
        $dll = Join-Path $installDirectory 'lua51.dll'
        if ($Change -eq 'Missing') {
            [IO.File]::Delete($vmdef)
            if ($IsWindows) { [IO.File]::Delete($dll) }
        }
        else { [IO.File]::WriteAllText($helper, 'changed jit module') }

        & $installer @installArguments | Out-Null

        [IO.File]::ReadAllText($vmdef) | Should -BeExactly 'fake jit module'
        [IO.File]::ReadAllText($helper) | Should -BeExactly 'fake nested jit module'
        if ($IsWindows) { [IO.File]::ReadAllText($dll) | Should -BeExactly 'fake DLL' }
    }

    # Scenario: An installation receipt predates the companion hash map.
    # Purpose: Rebuild the install once to record the hashes while retaining existing receipt data.
    It 'InterT28_UpgradesReceiptWithoutCompanionHashes' {
        & $installer @installArguments | Out-Null
        $receipt = [IO.File]::ReadAllText($receiptPath) | ConvertFrom-Json -AsHashtable -DateKind String
        $receipt['luajit'].Remove('files')
        [IO.File]::WriteAllText($receiptPath, ($receipt | ConvertTo-Json -Depth 100))

        & $installer @installArguments | Out-Null

        $updated = [IO.File]::ReadAllText($receiptPath) | ConvertFrom-Json -AsHashtable -DateKind String
        $updated['luajit'].Contains('files') | Should -BeTrue
    }

    # Scenario: A file the receipt does not list appears in the install directory, at the top level or below jit/.
    # Purpose: Require the published file list to equal the receipt exactly before taking the verified fast path.
    It 'InterT29_RebuildsWhenAnUnlistedFileAppears<Location>' -ForEach @(
        @{ Location = 'BesideTheExecutable'; Relative = 'jit.lua' }, @{ Location = 'BelowJit'; Relative = 'jit/extra.lua' }
    ) {
        & $installer @installArguments | Out-Null
        $extra = Join-Path $installDirectory $Relative
        [IO.File]::WriteAllText($extra, 'unlisted module')
        $installArguments['BuildCommandForTest'] = { throw 'rebuild requested' }

        { & $installer @installArguments } | Should -Throw '*rebuild requested*'

        $installArguments['BuildCommandForTest'] = $buildCommand
        & $installer @installArguments | Out-Null
        Test-Path -LiteralPath $extra | Should -BeFalse
        $receipt = [IO.File]::ReadAllText($receiptPath) | ConvertFrom-Json -AsHashtable
        $receipt['luajit']['files'].Contains($Relative) | Should -BeFalse
        $receipt['luajit']['files'].Contains($exeName) | Should -BeFalse
    }

    # Scenario: The build or staged artifact produces a different version banner.
    # Purpose: Reject either artifact before changing the install or receipt.
    It 'InterT30_RejectsVersionMismatchAt<Phase>' -ForEach @(
        @{ Phase = 'Build'; PhaseError = 'Built LuaJIT version mismatch' },
        @{ Phase = 'Staging'; PhaseError = 'Staged LuaJIT version mismatch' }
    ) {
        $fixtureArtifact = $buildArtifact
        $fixtureBanner = $versionBanner
        $installArguments['VersionProbeForTest'] = {
            param($Executable)
            if ($Phase -eq 'Build' -or $Executable -ne $fixtureArtifact) { 'LuaJIT unexpected version' }
            else { $fixtureBanner }
        }.GetNewClosure()

        { & $installer @installArguments } | Should -Throw "*$PhaseError*"

        Test-Path -LiteralPath $installDirectory | Should -BeFalse
        Test-Path -LiteralPath $receiptPath | Should -BeFalse
        @(Get-ChildItem -LiteralPath $installParent -ErrorAction SilentlyContinue).Count | Should -Be 0
    }

    # Scenario: The banner starts with the pinned version but appends another digit.
    # Purpose: Require a version token boundary on both the built and staged probes.
    It 'InterT32_RejectsLongerVersionTokenAt<Phase>' -ForEach @(
        @{ Phase = 'Build'; PhaseError = 'Built LuaJIT version mismatch' },
        @{ Phase = 'Staging'; PhaseError = 'Staged LuaJIT version mismatch' }
    ) {
        $fixtureArtifact = $buildArtifact
        $fixtureBanner = $versionBanner
        $longerVersion = "${versionPrefix}0"
        $installArguments['VersionProbeForTest'] = {
            param($Executable)
            if ($Phase -eq 'Build' -or $Executable -ne $fixtureArtifact) { $longerVersion }
            else { $fixtureBanner }
        }.GetNewClosure()

        { & $installer @installArguments } | Should -Throw "*$PhaseError*$longerVersion*"

        Test-Path -LiteralPath $receiptPath | Should -BeFalse
    }

    # Scenario: The installed executable and receipt both report a longer version token.
    # Purpose: Disallow the idempotent path even when the stored and probed banners agree.
    It 'InterT33_RejectsLongerVersionTokenOnIdempotentPath' {
        & $installer @installArguments | Out-Null
        $previous = Get-Content -LiteralPath $receiptPath -Raw
        $longerVersion = "${versionPrefix}0"
        $fixtureBanner = $versionBanner
        $fixtureInstall = $installedExecutable
        [IO.File]::WriteAllText($receiptPath, $previous.Replace($versionBanner, $longerVersion))
        $installArguments['VersionProbeForTest'] = {
            param($Executable)
            if ($Executable -eq $fixtureInstall) { $longerVersion }
            else { $fixtureBanner }
        }.GetNewClosure()

        & $installer @installArguments | Out-Null

        $updated = [IO.File]::ReadAllText($receiptPath) | ConvertFrom-Json -AsHashtable -DateKind String
        $updated['luajit']['version'] | Should -BeExactly $versionBanner
    }

    # Scenario: A fake native executable reports its received version switches on stderr.
    # Purpose: Exercise the real subprocess probe with startup hooks disabled on both invocations.
    It 'InterT34_UsesProtectedNativeProbeForBuiltAndStagedExecutables' {
        $fakeProbe = Join-Path $toolRoot 'fake probe.ps1'
        $probeLog = Join-Path $toolRoot 'probe.log'
        [void][IO.Directory]::CreateDirectory($toolRoot)
        @'
param($Banner, $Log)
if (($args -join ' ') -cne '-E -v') { throw "Unexpected native probe arguments: $args" }
[IO.File]::AppendAllText($Log, "probe`n")
[Console]::Error.WriteLine($Banner)
'@ | Set-Content -LiteralPath $fakeProbe -Encoding utf8
        $installArguments.Remove('VersionProbeForTest')
        $installArguments.NativeCommandsForTest = @{ VersionProbe = @($testPwsh, '-NoProfile', '-File', $fakeProbe, $versionBanner, $probeLog) }

        & $installer @installArguments | Should -BeExactly $installedExecutable

        [IO.File]::ReadAllLines($probeLog).Count | Should -Be 2
    }

    # Scenario: A fake native probe outlives the version check deadline.
    # Purpose: Terminate the process and release the installer lock before a retry.
    It 'InterT35_KillsHungNativeProbeAfterFiveSeconds' {
        $fakeProbe = Join-Path $toolRoot 'hung probe.ps1'
        $probePidFile = Join-Path $toolRoot 'probe.pid'
        [void][IO.Directory]::CreateDirectory($toolRoot)
        @'
param($PidFile)
[IO.File]::WriteAllText($PidFile, [string]$PID)
Start-Sleep -Seconds 30
'@ | Set-Content -LiteralPath $fakeProbe -Encoding utf8
        $installArguments.Remove('VersionProbeForTest')
        $installArguments.NativeCommandsForTest = @{ VersionProbe = @($testPwsh, '-NoProfile', '-File', $fakeProbe, $probePidFile) }

        $clock = [Diagnostics.Stopwatch]::StartNew()
        { & $installer @installArguments } | Should -Throw '*LuaJIT version probe timed out*'
        $clock.Elapsed.TotalSeconds | Should -BeLessThan 20
        $probePid = [int][IO.File]::ReadAllText($probePidFile)
        $probe = Get-Process -Id $probePid -ErrorAction SilentlyContinue
        if ($null -ne $probe) { $probe.WaitForExit(2000) | Should -BeTrue }
        $installArguments.Remove('NativeCommandsForTest')
        $installArguments.VersionProbeForTest = $versionProbe
        & $installer @installArguments | Should -BeExactly $installedExecutable
    }

    # Scenario: Fresh PowerShell runs a fake native vswhere with a UTF-8 non-ASCII path and two output lines.
    # Purpose: Select the first path only after the process exits successfully and preserve its Unicode spelling.
    It 'InterT37_UsesUtf8VsWhereOutputAndNativeExitStatus<Outcome>' -ForEach @(
        @{ Outcome = 'Success'; NativeExitCode = 0 }, @{ Outcome = 'Failure'; NativeExitCode = 7 }
    ) {
        [void][IO.Directory]::CreateDirectory($toolRoot)
        $installation = Join-Path $toolRoot ('Visual Studio ' + [char]0x6E2C + [char]0x8A66)
        $vcvarsPath = Join-Path $installation 'VC/Auxiliary/Build/vcvars64.bat'
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $vcvarsPath))
        [IO.File]::WriteAllText($vcvarsPath, 'fixture only; never executed')
        $fakeVsWhere = Join-Path $toolRoot 'fake vswhere.ps1'
        @'
if ('-utf8' -cnotin $args -or ($args -join ' ') -cnotmatch '-property installationPath') {
    throw "Unexpected vswhere arguments: $args"
}
$encoding = [Text.UTF8Encoding]::new($false)
$installation = Join-Path $PSScriptRoot ('Visual Studio ' + [char]0x6E2C + [char]0x8A66)
$output = $encoding.GetBytes("$installation`r`nunused second path`r`n")
[Console]::OpenStandardOutput().Write($output, 0, $output.Length)
exit REPLACE_EXIT_CODE
'@.Replace('REPLACE_EXIT_CODE', [string]$NativeExitCode) | Set-Content -LiteralPath $fakeVsWhere -Encoding utf8

        $message = & $testPwsh -NoProfile -File $childInstaller $installer $toolRoot $checkout $exeName $versionBanner $fakeVsWhere Discovery 2>&1
        $childExitCode = $LASTEXITCODE

        if ($NativeExitCode -eq 0) {
            $childExitCode | Should -Be 0 -Because ($message -join "`n")
            $message | Should -Contain $installedExecutable
        }
        else {
            $childExitCode | Should -Not -Be 0
            ($message -join "`n") | Should -Match 'MSVC x64 tools were not found by vswhere.exe'
            Test-Path -LiteralPath $receiptPath | Should -BeFalse
        }
    }

    # Scenario: The cmd.exe build would run from a UNC or caret source path, or from a caret temporary clone path.
    # Purpose: Reject the path with a path-specific error before cloning or building.
    It 'InterT38_RejectsCmdUnsafe<Case>BeforeBuilding' -ForEach @(
        @{ Case = 'CaretSource'; Expected = "*source directory contains '^'*" },
        @{ Case = 'UncSource'; Expected = '*source directory is a UNC path*' },
        @{ Case = 'CaretTemporary'; Expected = "*temporary directory contains '^'*" }
    ) {
        [void][IO.Directory]::CreateDirectory($toolRoot)
        $fakeVsWhere = New-FakeVsWhere
        $source = $checkout
        $temporaryRoot = ''
        if ($Case -eq 'CaretSource') {
            $source = Join-Path $toolRoot 'caret^checkout'
            & git clone -q --no-hardlinks $checkout $source
            if ($LASTEXITCODE -ne 0) { throw 'Could not clone the offline fixture.' }
        }
        elseif ($Case -eq 'UncSource') { $source = '\\localhost\luajit-missing-share\checkout' }
        else {
            $source = '-'
            $temporaryRoot = Join-Path $toolRoot 'temp^root'
            [void][IO.Directory]::CreateDirectory($temporaryRoot)
        }

        $message = & $testPwsh -NoProfile -File $childInstaller $installer $toolRoot $source $exeName $versionBanner $fakeVsWhere Discovery -TempRoot $temporaryRoot 2>&1
        $childExitCode = $LASTEXITCODE

        $childExitCode | Should -Not -Be 0
        ($message -join "`n") | Should -BeLike $Expected
        Test-Path -LiteralPath $installDirectory | Should -BeFalse
        Test-Path -LiteralPath $receiptPath | Should -BeFalse
    }

    # Scenario: The supplied checkout points at a different commit.
    # Purpose: Refuse unpinned sources before building or publishing.
    It 'InterT40_RejectsSourceCommitMismatchBeforeBuilding' {
        $wrongCheckout = Join-Path $fixtureRoot 'wrong checkout'
        & git clone -q --no-hardlinks $checkout $wrongCheckout
        if ($LASTEXITCODE -ne 0) { throw 'Could not clone the offline fixture.' }
        & git -C $wrongCheckout -c user.name=Fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false `
            commit --allow-empty -qm 'Wrong commit'
        if ($LASTEXITCODE -ne 0) { throw 'Could not create the wrong fixture commit.' }
        $installArguments['SourceDirectory'] = $wrongCheckout
        $installArguments['BuildCommandForTest'] = { throw 'Build must not run for an unpinned checkout.' }

        { & $installer @installArguments } | Should -Throw '*Source commit verification failed*'

        Test-Path -LiteralPath $installDirectory | Should -BeFalse
        Test-Path -LiteralPath $receiptPath | Should -BeFalse
    }

    # Scenario: A different receipt component is updated while the fake build runs.
    # Purpose: Merge LuaJIT into the latest receipt and preserve unrelated changes and date strings.
    It 'InterT45_PreservesReceiptUpdatesMadeDuringTheBuild' {
        [void][IO.Directory]::CreateDirectory($toolRoot)
        [IO.File]::WriteAllText($receiptPath, $priorReceipt)
        $updatedReceipt = $priorReceipt.Replace('"version":"7.7.0"', '"version":"7.8.0","installedAtUtc":"2026-11-29T12:34:56-03:30"')
        $fixtureReceipt = $receiptPath
        $fixtureArtifact = $buildArtifact
        $installArguments['BuildCommandForTest'] = {
            [IO.File]::WriteAllText($fixtureReceipt, $updatedReceipt)
            $fixtureArtifact
        }.GetNewClosure()

        & $installer @installArguments | Out-Null

        $receipt = [IO.File]::ReadAllText($receiptPath) | ConvertFrom-Json -AsHashtable -DateKind String
        $receipt['luajit']['commit'] | Should -BeExactly $sourceCommit
        $receipt.Remove('luajit')
        ($receipt | ConvertTo-Json -Compress) | Should -BeExactly $updatedReceipt
    }

    # Scenario: Another receipt component records numbers that a double cannot represent exactly.
    # Purpose: Merge the LuaJIT entry without rewriting the JSON tokens of unrelated fields.
    It 'InterT46_PreservesHighPrecisionNumbersInOtherReceiptFields' {
        [void][IO.Directory]::CreateDirectory($toolRoot)
        $tokens = @('0.10000000000000001234', '123456789012345678901234567890', '1.5E+300', '-0.0')
        [IO.File]::WriteAllText($receiptPath, '{"schemaVersion":1,"pester":{"version":"6.2.0"},"precision":[' + ($tokens -join ',') + ']}')

        & $installer @installArguments | Out-Null

        $text = [IO.File]::ReadAllText($receiptPath)
        foreach ($token in $tokens) { $text | Should -Match ([regex]::Escape($token) + '(?=\s*[,\]])') }
        ($text | ConvertFrom-Json -AsHashtable)['luajit']['commit'] | Should -BeExactly $sourceCommit
    }

    # Scenario: The build or staged probe redirects the install parent or destination.
    # Purpose: Revalidate paths before staging and before publishing without touching the link target.
    It 'InterT47_Rejects<Redirect>LinkIntroducedAt<Phase>' -ForEach @(
        @{ Redirect = 'Parent'; Phase = 'Build' },
        @{ Redirect = 'Destination'; Phase = 'Build' },
        @{ Redirect = 'Destination'; Phase = 'Staging' }
    ) {
        $redirectedPath = if ($Redirect -eq 'Parent') { $installParent } else { $installDirectory }
        $outside = "$toolRoot-outside"
        [void][IO.Directory]::CreateDirectory($outside)
        if ($Redirect -eq 'Destination') { [void][IO.Directory]::CreateDirectory($installParent) }
        $linkType = if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }
        $createLink = {
            try { New-Item -ItemType $linkType -Path $redirectedPath -Target $outside -ErrorAction Stop | Out-Null }
            catch { throw "Could not create the $linkType required for this test: $_" }
        }.GetNewClosure()
        $fixtureArtifact = $buildArtifact
        $fixtureBanner = $versionBanner
        if ($Phase -eq 'Build') {
            $installArguments['BuildCommandForTest'] = {
                & $createLink
                $fixtureArtifact
            }.GetNewClosure()
        }
        else {
            $installArguments['VersionProbeForTest'] = {
                param($Executable)
                if ($Executable -ne $fixtureArtifact) { & $createLink }
                $fixtureBanner
            }.GetNewClosure()
        }

        { & $installer @installArguments } | Should -Throw '*reparse points or symbolic links*'

        (Get-Item -LiteralPath $redirectedPath -Force).LinkType | Should -BeExactly $linkType
        @(Get-ChildItem -LiteralPath $outside -Force).Count | Should -Be 0
        Test-Path -LiteralPath $receiptPath | Should -BeFalse
    }

    # Scenario: Renaming the staged directory fails after the previous directory was backed up.
    # Purpose: Restore the prior executable and keep its receipt unchanged.
    It 'InterT50_RestoresPreviousInstallWhenDirectoryPublicationFails' {
        New-PreviousLuaJitInstall
        Mock Rename-Item { [IO.Directory]::Move($LiteralPath, (Join-Path (Split-Path -Parent $LiteralPath) $NewName)) }
        Mock Rename-Item { throw 'simulated directory publication failure' } -ParameterFilter { $LiteralPath -like '*.staging-*' }

        { & $installer @installArguments } | Should -Throw '*simulated directory publication failure*'

        Get-Content -LiteralPath $installedExecutable -Raw | Should -BeExactly 'previous LuaJIT executable'
        Get-Content -LiteralPath $receiptPath -Raw | Should -BeExactly $priorReceipt
        @(Get-ChildItem -LiteralPath $installParent).Count | Should -Be 1
        @(Get-ChildItem -LiteralPath $toolRoot -Filter 'install-receipt.*.tmp').Count | Should -Be 0
    }

    # Scenario: The new receipt is staged and its rename fails after executable publication.
    # Purpose: Show the complete new JSON exists beside the old receipt and rollback keeps the old bytes.
    It 'InterT60_StagesReceiptBesideTargetAndRollsBackOnAtomicPublishFailure' {
        New-PreviousLuaJitInstall
        Mock Rename-Item { [IO.Directory]::Move($LiteralPath, (Join-Path (Split-Path -Parent $LiteralPath) $NewName)) }
        Mock Rename-Item {
            $root = Split-Path -Parent (Split-Path -Parent $LiteralPath)
            $oldReceipt = Join-Path $root 'install-receipt.json'
            $temporary = @(Get-ChildItem -LiteralPath $root -Filter 'install-receipt.*.tmp')
            $temporary.Count | Should -Be 1
            $stagedReceipt = Get-Content -LiteralPath $temporary[0].FullName -Raw | ConvertFrom-Json -AsHashtable
            $stagedReceipt['luajit']['sha256'] | Should -Match '^[0-9a-f]{64}$'
            (Get-Content -LiteralPath $oldReceipt -Raw | ConvertFrom-Json -AsHashtable).Contains('luajit') | Should -BeFalse
            [IO.Directory]::Move($LiteralPath, (Join-Path (Split-Path -Parent $LiteralPath) $NewName))
            [IO.File]::Delete($temporary[0].FullName)
        } -ParameterFilter { $LiteralPath -like '*.staging-*' }

        { & $installer @installArguments } | Should -Throw '*install-receipt.*.tmp*'

        Get-Content -LiteralPath $installedExecutable -Raw | Should -BeExactly 'previous LuaJIT executable'
        Get-Content -LiteralPath $receiptPath -Raw | Should -BeExactly $priorReceipt
        @(Get-ChildItem -LiteralPath $installParent).Count | Should -Be 1
        @(Get-ChildItem -LiteralPath $toolRoot -Filter 'install-receipt.*.tmp').Count | Should -Be 0
    }

    # Scenario: The published directory is replaced with a junction or symlink before the receipt can be committed.
    # Purpose: Refuse the receipt write and keep the previous receipt and backup recoverable.
    It 'InterT65_RejectsDestinationRedirectBeforeCommittingReceipt' {
        New-PreviousLuaJitInstall
        $outside = "$toolRoot-outside"
        [void][IO.Directory]::CreateDirectory($outside)
        Mock Rename-Item { [IO.Directory]::Move($LiteralPath, (Join-Path (Split-Path -Parent $LiteralPath) $NewName)) }
        Mock Rename-Item {
            $publishedPath = Join-Path (Split-Path -Parent $LiteralPath) $NewName
            [IO.Directory]::Move($LiteralPath, "$publishedPath-displaced")
            try { New-TestReparsePoint -Path $publishedPath -Target $outside | Out-Null }
            catch { throw "Could not create the destination link required for this test: $_" }
        } -ParameterFilter { $LiteralPath -like '*.staging-*' }

        { & $installer @installArguments } | Should -Throw '*reparse points or symbolic links*'

        [IO.File]::ReadAllText($receiptPath) | Should -BeExactly $priorReceipt
        $backup = Get-ChildItem -LiteralPath $installParent -Filter "$sourceCommit.backup-*" -Directory
        [IO.File]::ReadAllText((Join-Path $backup.FullName $exeName)) | Should -BeExactly 'previous LuaJIT executable'
        @(Get-ChildItem -LiteralPath $outside -Force).Count | Should -Be 0
    }

    # Scenario: Git cannot be resolved on PATH when a build is needed.
    # Purpose: Fail offline with clear prerequisite remediation.
    It 'InterT70_ReportsHowToInstallMissingGit' {
        Mock Get-Command {} -ParameterFilter { $Name -eq 'git' }

        { & $installer @installArguments } | Should -Throw '*Install Git and ensure git is on PATH*'

        Test-Path -LiteralPath $installDirectory | Should -BeFalse
        Test-Path -LiteralPath $receiptPath | Should -BeFalse
    }

    # Scenario: The configured override is unusable and an explicit absolute path is supplied.
    # Purpose: Keep explicit tool root selection ahead of the environment default.
    It 'InterT75_UsesExplicitToolRootBeforeEnvironmentOverride' {
        $overrideName = (Get-Content -LiteralPath (Join-Path $repoRoot 'config/test-environment.json') -Raw | ConvertFrom-Json).toolRoot.environmentOverride
        $previousOverride = [Environment]::GetEnvironmentVariable($overrideName)
        try {
            [Environment]::SetEnvironmentVariable($overrideName, 'relative-override')
            & $installer @installArguments | Should -BeExactly $installedExecutable
        }
        finally { [Environment]::SetEnvironmentVariable($overrideName, $previousOverride) }
    }

    # Scenario: ToolRoot is a relative path or redirects through a filesystem link.
    # Purpose: Keep publication inside the selected absolute physical directory.
    It 'InterT80_RejectsUnsafeToolRoots' {
        $installArguments['ToolRoot'] = 'relative-tool-root'
        { & $installer @installArguments } | Should -Throw '*ToolRoot must be an absolute path*'

        [void][IO.Directory]::CreateDirectory($toolRoot)
        $link = "$toolRoot-link"
        New-TestReparsePoint -Path $link -Target $toolRoot | Out-Null
        $installArguments['ToolRoot'] = $link
        { & $installer @installArguments } | Should -Throw '*reparse points or symbolic links*'
        @(Get-ChildItem -LiteralPath $toolRoot -Force).Count | Should -Be 0
    }

    # Scenario: Repository scripts and workflows are inspected without running them.
    # Purpose: Keep the installer out of consumer and test automation.
    It 'UnitT90_InstallerIsAbsentFromOtherScriptsAndWorkflows' {
        # The gate validates an immutable candidate snapshot without a .git directory, so enumerate by file system.
        $patterns = @('*.ps1', '*.psm1', '*.psd1', '*.py', '*.sh', '*.cmd', '*.bat', '*.yml', '*.yaml')
        $candidates = @(Get-ChildItem -LiteralPath $repoRoot -Recurse -File -Force -ErrorAction Stop |
                Where-Object { $name = $_.Name; @($patterns | Where-Object { $name -like $_ }).Count -gt 0 } |
                Where-Object { $_.FullName -notmatch '[\\/](\.git|node_modules)[\\/]' } |
                ForEach-Object { [IO.Path]::GetRelativePath($repoRoot, $_.FullName).Replace('\', '/') } |
                Where-Object { $_ -notlike '.github/*' -or $_ -like '.github/workflows/*' })
        if ($candidates.Count -eq 0) { throw 'Could not enumerate repository scripts for the manual-only contract.' }
        $otherScripts = @($candidates | Where-Object { $_ -notin @($installerRelative, 'tests/LuaJitInstaller.Tests.ps1') })
        $references = @(foreach ($path in $otherScripts) {
            Select-String -LiteralPath (Join-Path $repoRoot $path) -Pattern '(?<!test_env[/\\])Install-LuaJit' |
                Where-Object { $path -ne 'tests/RepositoryContract.Tests.ps1' -or $_.Line.Trim() -ne "'scripts/Install-LuaJit.ps1'," }
        })
        $references.Count | Should -Be 0 -Because ($references -join "`n")
    }

    # Scenario: A successful install reads the fixture pin, and the packaged pin is compared with its bytes before the run.
    # Purpose: Protect both pin files from writes and keep the portable SHA-256 unset.
    It 'InterT95_PreservesPinBytesAndLeavesPortableHashUnset' {
        $before = (Get-FileHash -LiteralPath $fixturePin).Hash
        $packagedBefore = (Get-FileHash -LiteralPath $originalPin).Hash
        $packagedPin = Get-Content -LiteralPath $originalPin -Raw | ConvertFrom-Json -AsHashtable
        $packagedPin['luajit'].Contains('expectedSha256') | Should -BeTrue
        ($null -eq $packagedPin['luajit']['expectedSha256']) | Should -BeTrue

        & $installer @installArguments | Out-Null

        (Get-FileHash -LiteralPath $fixturePin).Hash | Should -BeExactly $before
        # The packaged pin must be unchanged by an install run and keep its documented shape (no portable hash).
        (Get-FileHash -LiteralPath $originalPin).Hash | Should -BeExactly $packagedBefore
        $packagedAfter = Get-Content -LiteralPath $originalPin -Raw | ConvertFrom-Json -AsHashtable
        $packagedAfter['luajit']['commit'] | Should -BeExactly $packagedPin['luajit']['commit']
        ($null -eq $packagedAfter['luajit']['expectedSha256']) | Should -BeTrue
    }

    Context 'Temporary clone directory cleanup (SYP-943)' {
        BeforeEach {
            # Junction fixtures live under a git-ignored repo-local root, never under TestDrive or %TEMP%.
            # Short names keep the clone's nested git paths within MAX_PATH under deep CI checkouts.
            $scratchRoot = Join-Path (Join-Path $repoRoot '.test-tmp') ([guid]::NewGuid().ToString('N').Substring(0, 8))
            $temporaryRoot = Join-Path $scratchRoot 't'
            $linkTarget = Join-Path $scratchRoot 'link target'
            $sentinel = Join-Path $linkTarget 'sentinel.txt'
            [void][IO.Directory]::CreateDirectory($temporaryRoot)
            [void][IO.Directory]::CreateDirectory($linkTarget)
            [IO.File]::WriteAllText($sentinel, 'link target sentinel')
            $keptWarningPattern = 'LuaJIT installer temporary path was kept: *'
        }

        AfterEach { Remove-LuaJitTestScratch $scratchRoot }

        # Scenario: A default install clones into a plain temporary directory and succeeds.
        # Purpose: Remove the temporary clone directory as before, without a kept-path warning.
        It 'InterT943_RemovesPlainTemporaryCloneDirectory' {
            $result = Invoke-LuaJitCloneInstall $temporaryRoot $null

            $result.Output | Should -Contain $installedExecutable
            [IO.File]::ReadAllText($installedExecutable) | Should -BeExactly 'fake LuaJIT executable'
            @(Get-ChildItem -LiteralPath $temporaryRoot -Force).Count | Should -Be 0
            @($result.Warnings | Where-Object { $_ -like $keptWarningPattern }).Count | Should -Be 0
        }

        # Scenario: The temporary clone directory is replaced with a junction to a directory holding a sentinel before cleanup.
        # Purpose: Never delete through the junction, keep the install successful, and warn with the exact leftover path.
        It 'InterT943_KeepsTemporaryDirectoryReplacedByJunctionAndWarns' {
            $displaced = Join-Path $scratchRoot 'displaced clone'
            $newJunction = ${function:New-LuaJitTestJunction}
            $fixtureTemporaryRoot = $temporaryRoot
            $fixtureLinkTarget = $linkTarget
            $hook = {
                param($Phase)
                if ($Phase -cne 'Committed') { return }
                $work = @(Get-ChildItem -LiteralPath $fixtureTemporaryRoot -Directory -Filter 'luajit-install-*' -Force)
                if ($work.Count -ne 1) { throw "Expected one temporary clone directory, found $($work.Count)." }
                [IO.Directory]::Move($work[0].FullName, $displaced)
                & $newJunction $work[0].FullName $fixtureLinkTarget
            }.GetNewClosure()

            $result = Invoke-LuaJitCloneInstall $temporaryRoot $hook

            $result.Output | Should -Contain $installedExecutable
            [IO.File]::ReadAllText($receiptPath) | ConvertFrom-Json -AsHashtable | ForEach-Object { $_['luajit']['commit'] } | Should -BeExactly $sourceCommit
            [IO.File]::ReadAllText($sentinel) | Should -BeExactly 'link target sentinel'
            $leftover = @(Get-ChildItem -LiteralPath $temporaryRoot -Directory -Filter 'luajit-install-*' -Force)
            $leftover.Count | Should -Be 1
            [string]$leftover[0].LinkType | Should -Not -BeNullOrEmpty
            $kept = @($result.Warnings | Where-Object { $_ -like $keptWarningPattern })
            $kept.Count | Should -Be 1
            $kept[0] | Should -BeLike "*kept: $($leftover[0].FullName) (*junction or symbolic link*"
            $kept[0] | Should -BeLike "*Delete '$($leftover[0].FullName)' manually*"
        }

        # Scenario: The caller runs the installer with -WarningAction Stop and the temporary clone is replaced by a junction.
        # Purpose: The kept-path diagnostic never terminates a successful install or the remaining cleanup.
        It 'InterT943_KeptPathWarningDoesNotFailInstallUnderWarningActionStop' {
            $displaced = Join-Path $scratchRoot 'displaced clone'
            $newJunction = ${function:New-LuaJitTestJunction}
            $fixtureTemporaryRoot = $temporaryRoot
            $fixtureLinkTarget = $linkTarget
            $hook = {
                param($Phase)
                if ($Phase -cne 'Committed') { return }
                $work = @(Get-ChildItem -LiteralPath $fixtureTemporaryRoot -Directory -Filter 'luajit-install-*' -Force)
                if ($work.Count -ne 1) { throw "Expected one temporary clone directory, found $($work.Count)." }
                [IO.Directory]::Move($work[0].FullName, $displaced)
                & $newJunction $work[0].FullName $fixtureLinkTarget
            }.GetNewClosure()

            $result = Invoke-LuaJitCloneInstall $temporaryRoot $hook 'Stop'

            $result.Output | Should -Contain $installedExecutable
            [IO.File]::ReadAllText($receiptPath) | ConvertFrom-Json -AsHashtable | ForEach-Object { $_['luajit']['commit'] } | Should -BeExactly $sourceCommit
            [IO.File]::ReadAllText($sentinel) | Should -BeExactly 'link target sentinel'
            $leftover = @(Get-ChildItem -LiteralPath $temporaryRoot -Directory -Filter 'luajit-install-*' -Force)
            $leftover.Count | Should -Be 1
            [string]$leftover[0].LinkType | Should -Not -BeNullOrEmpty
        }

        # Scenario: The temporary directory sits below a junction (the temporary root itself is a link).
        # Purpose: Keep the directory instead of deleting through the parent link, and name it in the warning.
        It 'InterT943_KeepsTemporaryDirectoryBelowJunctionAndWarns' {
            $realTemporaryRoot = Join-Path $scratchRoot 'temp real'
            [void][IO.Directory]::CreateDirectory($realTemporaryRoot)
            $linkedTemporaryRoot = Join-Path $scratchRoot 'temp link'
            New-LuaJitTestJunction $linkedTemporaryRoot $realTemporaryRoot

            $result = Invoke-LuaJitCloneInstall $linkedTemporaryRoot $null

            $result.Output | Should -Contain $installedExecutable
            $leftover = @(Get-ChildItem -LiteralPath $realTemporaryRoot -Directory -Filter 'luajit-install-*' -Force)
            $leftover.Count | Should -Be 1
            $leftoverThroughLink = Join-Path $linkedTemporaryRoot $leftover[0].Name
            $kept = @($result.Warnings | Where-Object { $_ -like $keptWarningPattern })
            $kept.Count | Should -Be 1
            $kept[0] | Should -BeLike "*kept: $leftoverThroughLink (*junction or symbolic link*"
        }

        # Scenario: A junction to a directory holding a sentinel appears inside the temporary clone directory before cleanup.
        # Purpose: Unlink the nested junction without following it and still remove the temporary directory.
        It 'InterT943_DoesNotFollowNestedJunctionInsideTemporaryDirectory' {
            $newJunction = ${function:New-LuaJitTestJunction}
            $fixtureTemporaryRoot = $temporaryRoot
            $fixtureLinkTarget = $linkTarget
            $hook = {
                param($Phase)
                if ($Phase -cne 'Committed') { return }
                $work = @(Get-ChildItem -LiteralPath $fixtureTemporaryRoot -Directory -Filter 'luajit-install-*' -Force)
                if ($work.Count -ne 1) { throw "Expected one temporary clone directory, found $($work.Count)." }
                & $newJunction (Join-Path $work[0].FullName 'source/nested link') $fixtureLinkTarget
            }.GetNewClosure()

            $result = Invoke-LuaJitCloneInstall $temporaryRoot $hook

            $result.Output | Should -Contain $installedExecutable
            [IO.File]::ReadAllText($sentinel) | Should -BeExactly 'link target sentinel'
            @(Get-ChildItem -LiteralPath $linkTarget -Force).Name | Should -BeExactly 'sentinel.txt'
            @(Get-ChildItem -LiteralPath $temporaryRoot -Force).Count | Should -Be 0
            @($result.Warnings | Where-Object { $_ -like $keptWarningPattern }).Count | Should -Be 0
        }
    }
}
