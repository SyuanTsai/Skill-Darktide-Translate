# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.5

<#
.SYNOPSIS
Build and install the Skill's pinned LuaJIT for local use.

.DESCRIPTION
Run this script explicitly from a PowerShell 7.5 or later session. The consumer gate,
test runner, and coverage tooling never invoke it. Pass the absolute path it
prints explicitly as -LuaJitPath. The receipt SHA-256 is machine/build-specific
evidence. The Skill pin specifies the source commit and expected version.

The receipt only verifies integrity since installation. A short gap between
hashing and process launch (TOCTOU) remains. Location binding uses the platform's
case rule for the whole path. Mixed case-sensitivity directory trees are
unsupported. The receipt carries no MOD #439 build provenance.

The LuaJIT installer holds a lock beside install-receipt.json.
Install-TestEnvironment.ps1 does not take that lock. Run the two installers separately.

.PARAMETER ToolRoot
Absolute install root. An explicit value takes precedence over the test
environment configuration and its tool-root environment override.

.PARAMETER SourceDirectory
Test only. Use an existing Git checkout at the pinned HEAD in place of cloning.

.PARAMETER BuildCommandForTest
Test only. Replace compiler checks and the build. Receives the source directory
and returns the built executable path.

.PARAMETER VersionProbeForTest
Test only. Replace the native version probe. Receives the executable path and
returns its version banner.

.PARAMETER NativeCommandsForTest
Test only. Override VsWhere or VersionProbe with an executable followed by its
leading arguments. The installer appends the usual native arguments.
#>
[CmdletBinding()]
param(
    [string] $ToolRoot,
    [string] $SourceDirectory,
    [scriptblock] $BuildCommandForTest,
    [scriptblock] $VersionProbeForTest,
    [hashtable] $NativeCommandsForTest = @{}
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$repositoryRoot = Split-Path -Parent $PSScriptRoot
$skillRoot = Join-Path $repositoryRoot 'skills/auto-update-darktide-mod'
Import-Module (Join-Path $skillRoot 'scripts/PathSafety.psm1')
$sourceRepository = 'https://github.com/LuaJIT/LuaJIT.git'
$config = Get-Content -LiteralPath (Join-Path $repositoryRoot 'config/test-environment.json') -Raw | ConvertFrom-Json
$pin = (Get-Content -LiteralPath (Join-Path $skillRoot 'assets/luajit-pin.json') -Raw | ConvertFrom-Json -AsHashtable)['luajit']
$commit = [string]$pin['commit']
$expectedVersion = [string]$pin['expectedVersion']
if ($commit -cnotmatch '\A[0-9a-f]{40}\z' -or [string]::IsNullOrWhiteSpace($expectedVersion)) {
    throw 'The LuaJIT pin must contain a full Git commit and an expectedVersion.'
}

if ([string]::IsNullOrWhiteSpace($ToolRoot)) {
    $override = [Environment]::GetEnvironmentVariable([string]$config.toolRoot.environmentOverride)
    if (-not [string]::IsNullOrWhiteSpace($override)) { $ToolRoot = $override }
    elseif ($IsWindows) { $ToolRoot = [string]$config.toolRoot.windows }
    else { $ToolRoot = Join-Path ([Environment]::GetFolderPath('UserProfile')) '.local/share/ai-test-env' }
}
if (-not [IO.Path]::IsPathFullyQualified($ToolRoot)) { throw "ToolRoot must be an absolute path: $ToolRoot" }
$ToolRoot = [IO.Path]::GetFullPath($ToolRoot)
$executableName = if ($IsWindows) { 'luajit.exe' } else { 'luajit' }
$installParent = Join-Path $ToolRoot 'luajit'
$installDirectory = Join-Path $installParent $commit
$installedExecutable = Join-Path $installDirectory $executableName
$receiptPath = Join-Path $ToolRoot 'install-receipt.json'
$lockName = '.luajit-install.lock'
$versionPattern = '\A' + [regex]::Escape($expectedVersion) + '(?:\s|\z)'

function Assert-LuaJitPaths([string[]] $AdditionalPaths = @()) {
    # The executable and receipt checks also walk the install directory, install parent, and tool root.
    foreach ($path in @($installedExecutable, $receiptPath) + $AdditionalPaths) {
        if (Test-PortableReparseItem -Path $path) {
            throw "LuaJIT install paths cannot contain reparse points or symbolic links: $path"
        }
    }
}

function Invoke-LuaJitNativeProbe {
    param(
        [string[]] $Command,
        [string[]] $Arguments,
        [string] $WorkingDirectory,
        [string] $Label,
        [int] $TimeoutMilliseconds = 5000
    )

    $start = [Diagnostics.ProcessStartInfo]::new($Command[0])
    $start.WorkingDirectory = $WorkingDirectory
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = [Text.Encoding]::UTF8
    $start.StandardErrorEncoding = [Text.Encoding]::UTF8
    foreach ($argument in @($Command | Select-Object -Skip 1) + $Arguments) { $start.ArgumentList.Add($argument) }

    $clock = [Diagnostics.Stopwatch]::StartNew()
    $process = [Diagnostics.Process]::Start($start)
    try {
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        $remaining = [Math]::Max(0, $TimeoutMilliseconds - $clock.ElapsedMilliseconds)
        if (-not $process.WaitForExit([int]$remaining)) { throw "$Label timed out." }
        $remaining = [Math]::Max(0, $TimeoutMilliseconds - $clock.ElapsedMilliseconds)
        if (-not [Threading.Tasks.Task]::WaitAll(@($stdout, $stderr), [int]$remaining)) { throw "$Label timed out." }
        [pscustomobject]@{
            ExitCode = $process.ExitCode
            StdOut = $stdout.GetAwaiter().GetResult()
            StdErr = $stderr.GetAwaiter().GetResult()
        }
    }
    finally {
        try { if (-not $process.HasExited) { $process.Kill($true) } }
        finally { $process.Dispose() }
    }
}

function Get-LuaJitVersion([string] $Executable) {
    if (-not (Test-Path -LiteralPath $Executable -PathType Leaf)) { throw "LuaJIT executable is missing: $Executable" }
    if ($null -ne $VersionProbeForTest) { return ([string](& $VersionProbeForTest $Executable)).Trim() }

    $command = if ($NativeCommandsForTest.ContainsKey('VersionProbe')) { $NativeCommandsForTest['VersionProbe'] } else { @($Executable) }
    $probe = Invoke-LuaJitNativeProbe -Command $command -Arguments @('-E', '-v') `
        -WorkingDirectory (Split-Path -Parent $Executable) -Label 'LuaJIT version probe'
    $banner = ($probe.StdOut + $probe.StdErr).Trim()
    if ($probe.ExitCode -ne 0) { throw "LuaJIT version check failed (exit $($probe.ExitCode)): $banner" }
    $banner
}

function Get-LuaJitSha256([string] $Path) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Get-LuaJitCompanionHashes([string] $Directory) {
    $jitDirectory = Join-Path $Directory 'jit'
    $requiredFiles = @((Join-Path $jitDirectory 'vmdef.lua'))
    if ($IsWindows) { $requiredFiles += Join-Path $Directory 'lua51.dll' }
    foreach ($path in $requiredFiles) {
        if (-not [IO.File]::Exists($path)) { throw "Required LuaJIT companion file is missing: $path" }
    }
    Assert-LuaJitPaths (@($jitDirectory) + $requiredFiles)

    $entries = @(Get-ChildItem -LiteralPath $jitDirectory -Recurse -Force)
    $files = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    foreach ($entry in $entries) {
        if (($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "LuaJIT companion files cannot contain reparse points or symbolic links: $($entry.FullName)"
        }
        if ($entry.PSIsContainer) { continue }
        $relativePath = [IO.Path]::GetRelativePath($Directory, $entry.FullName).Replace([IO.Path]::DirectorySeparatorChar, '/')
        $files[$relativePath] = Get-LuaJitSha256 $entry.FullName
    }
    if ($IsWindows) { $files['lua51.dll'] = Get-LuaJitSha256 $requiredFiles[1] }
    $files
}

function Read-LuaJitInstallReceipt {
    Assert-LuaJitPaths
    if (-not (Test-Path -LiteralPath $receiptPath)) {
        return [ordered]@{ schemaVersion = 1; pester = $null; powerShell = $null }
    }
    $current = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($receiptPath)) -AsHashtable -NoEnumerate -DateKind String
    if ($current -isnot [Collections.IDictionary]) { throw "Install receipt must be a JSON object: $receiptPath" }
    $current
}

function Get-VerifiedLuaJitVersion($Entry) {
    if ($Entry -isnot [Collections.IDictionary] -or $Entry['commit'] -cne $commit -or
        $Entry['version'] -cnotmatch $versionPattern -or $Entry['files'] -isnot [Collections.IDictionary] -or
        -not [IO.File]::Exists($installedExecutable) -or
        [IO.File]::GetLastWriteTimeUtc($installedExecutable) -gt [IO.File]::GetLastWriteTimeUtc($receiptPath)) {
        return
    }
    try {
        if ((Get-LuaJitSha256 $installedExecutable) -cne $Entry['sha256']) { return }
        $files = Get-LuaJitCompanionHashes $installDirectory
        if ($files.Count -ne $Entry['files'].Count) { return }
        foreach ($relativePath in $files.Keys) {
            if ($files[$relativePath] -cne $Entry['files'][$relativePath]) { return }
        }
        $version = Get-LuaJitVersion $installedExecutable
        if ($version -ceq $Entry['version']) { $version }
    }
    catch { return }
}

function Repair-LuaJitInterruptedInstall($Entry) {
    Assert-LuaJitPaths
    if ([IO.Directory]::Exists($installParent)) {
        foreach ($stale in Get-ChildItem -LiteralPath $installParent -Filter "$commit.staging-*" -Force) {
            Assert-LuaJitPaths @($stale.FullName)
            Remove-Item -LiteralPath $stale.FullName -Recurse -Force
        }
    }
    foreach ($stale in Get-ChildItem -LiteralPath $ToolRoot -Filter 'install-receipt.*.tmp' -File -Force) {
        Assert-LuaJitPaths @($stale.FullName)
        Remove-Item -LiteralPath $stale.FullName -Force
    }
    $backups = @(if ([IO.Directory]::Exists($installParent)) {
        Get-ChildItem -LiteralPath $installParent -Filter "$commit.backup-*" -Directory -Force
    })
    $installedVersion = Get-VerifiedLuaJitVersion $Entry
    if ($installedVersion) {
        foreach ($backup in $backups) {
            Assert-LuaJitPaths @($backup.FullName)
            Remove-Item -LiteralPath $backup.FullName -Recurse -Force
        }
        return $installedVersion
    }
    if ($backups.Count -gt 1) {
        throw "Multiple recoverable LuaJIT backups exist in '$installParent'. Inspect them and retain the previous install before retrying."
    }
    if ($backups.Count -eq 1) {
        $backupPath = $backups[0].FullName
        $displacedPath = "$installDirectory.staging-$([guid]::NewGuid().ToString('N'))"
        Assert-LuaJitPaths @($backupPath, $displacedPath)
        $displaced = Test-Path -LiteralPath $installDirectory
        if ($displaced) { Rename-Item -LiteralPath $installDirectory -NewName (Split-Path -Leaf $displacedPath) }
        try {
            Assert-LuaJitPaths @($backupPath)
            Rename-Item -LiteralPath $backupPath -NewName $commit
        }
        catch {
            if ($displaced) {
                Assert-LuaJitPaths @($displacedPath)
                Rename-Item -LiteralPath $displacedPath -NewName $commit
            }
            throw
        }
        if ($displaced) {
            Assert-LuaJitPaths @($displacedPath)
            Remove-Item -LiteralPath $displacedPath -Recurse -Force
        }
        Get-VerifiedLuaJitVersion $Entry
    }
}

function Write-LuaJitInstallResult([string] $Status, [string] $Version) {
    Write-Host ('{0}: {1}' -f $Status, $Version)
    Write-Host 'Pass the absolute executable path explicitly as -LuaJitPath.'
    Write-Host "For post-install integrity, pass the receipt with -LuaJitReceiptPath: $receiptPath"
    Write-Host 'The receipt SHA-256 is machine/build-specific evidence. The portable pin is the source commit and expected version.'
    $installedExecutable
}

Assert-LuaJitPaths @((Join-Path $ToolRoot $lockName))
[void][IO.Directory]::CreateDirectory($ToolRoot)
$lock = Enter-PortableFileLock -Root $ToolRoot -Leaf $lockName -TimeoutMilliseconds 5000 -Label 'LuaJIT install receipt'
try {
    $receipt = Read-LuaJitInstallReceipt
    $installedVersion = Repair-LuaJitInterruptedInstall $receipt['luajit']
    if ($installedVersion) {
        Assert-LuaJitPaths
        Write-LuaJitInstallResult 'LuaJIT is already installed and matches its receipt' $installedVersion
        return
    }

    $git = Get-Command -Name git -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $git) { throw 'Git was not found. Install Git and ensure git is on PATH.' }
    if (($IsWindows -and $null -eq $BuildCommandForTest) -or $NativeCommandsForTest.ContainsKey('VsWhere')) {
        $remediation = 'Install Visual Studio Build Tools with Desktop development with C++ and MSVC x64/x86 build tools.'
        $vswhereCommand = if ($NativeCommandsForTest.ContainsKey('VsWhere')) { $NativeCommandsForTest['VsWhere'] }
        else {
            $programFilesX86 = [Environment]::GetFolderPath('ProgramFilesX86')
            $vswhere = [IO.Path]::Combine($programFilesX86, 'Microsoft Visual Studio', 'Installer', 'vswhere.exe')
            if (-not (Test-Path -LiteralPath $vswhere -PathType Leaf)) { throw "vswhere.exe was not found. $remediation" }
            @($vswhere)
        }
        $vswhereArguments = @('-latest', '-products', '*', '-requires', 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64', '-property', 'installationPath', '-utf8')
        $discovery = Invoke-LuaJitNativeProbe -Command $vswhereCommand -Arguments $vswhereArguments -Label 'vswhere.exe' -TimeoutMilliseconds 15000
        $installationPath = ($discovery.StdOut -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -First 1)
        if ($discovery.ExitCode -ne 0 -or [string]::IsNullOrWhiteSpace($installationPath)) {
            throw "MSVC x64 tools were not found by vswhere.exe. $remediation"
        }
        $vcvars = Join-Path $installationPath 'VC/Auxiliary/Build/vcvars64.bat'
        if (-not (Test-Path -LiteralPath $vcvars -PathType Leaf)) { throw "vcvars64.bat was not found at '$vcvars'. $remediation" }
        if ($vcvars.Contains('%')) { throw "The Visual Studio path contains a percent sign that cmd.exe would expand: $vcvars" }
        if ($null -eq $BuildCommandForTest) {
            $cmd = Get-Command -Name cmd.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($null -eq $cmd) { throw 'cmd.exe was not found. Restore cmd.exe on PATH to run the MSVC build.' }
        }
    }
    elseif ($null -eq $BuildCommandForTest) {
        $make = Get-Command -Name make -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -eq $make) { throw 'make was not found. Install make and a C toolchain for your platform and ensure make is on PATH.' }
    }

    $id = [guid]::NewGuid().ToString('N')
    $workDirectory = $null
    $stagingDirectory = "$installDirectory.staging-$id"
    $backupDirectory = "$installDirectory.backup-$id"
    $receiptTemporary = Join-Path $ToolRoot "install-receipt.$id.tmp"
    try {
        if ([string]::IsNullOrWhiteSpace($SourceDirectory)) {
            $workDirectory = Join-Path ([IO.Path]::GetTempPath()) "luajit-install-$id"
            [void][IO.Directory]::CreateDirectory($workDirectory)
            $SourceDirectory = Join-Path $workDirectory 'source'
            & $git.Path clone --filter=blob:none --no-checkout $sourceRepository $SourceDirectory | Out-Host
            if ($LASTEXITCODE -ne 0) { throw "LuaJIT git clone failed (exit $LASTEXITCODE)." }
            & $git.Path -C $SourceDirectory checkout --detach $commit | Out-Host
            if ($LASTEXITCODE -ne 0) { throw "LuaJIT git checkout failed (exit $LASTEXITCODE)." }
        }
        else { $SourceDirectory = (Resolve-Path -LiteralPath $SourceDirectory).ProviderPath }
        $actualCommit = ([string](& $git.Path -C $SourceDirectory rev-parse HEAD)).Trim()
        if ($LASTEXITCODE -ne 0 -or $actualCommit -cne $commit) {
            throw "Source commit verification failed: expected $commit, got '$actualCommit'."
        }

        $sourceFiles = Join-Path $SourceDirectory 'src'
        $builtExecutable = Join-Path $sourceFiles $executableName
        if ($null -ne $BuildCommandForTest) { $builtExecutable = [string](& $BuildCommandForTest $SourceDirectory) }
        elseif ($IsWindows) {
            $start = [Diagnostics.ProcessStartInfo]::new($cmd.Path)
            $start.UseShellExecute = $false
            $start.WorkingDirectory = $sourceFiles
            # The upstream batch runs the generated minilua and buildvm by name.
            $start.Environment['PATH'] += ";$sourceFiles"
            $start.Arguments = '/d /v:off /s /c "call "{0}" && where cl.exe >nul && call ".\msvcbuild.bat""' -f $vcvars
            $process = [Diagnostics.Process]::Start($start)
            try {
                $process.WaitForExit()
                if ($process.ExitCode -ne 0) { throw "LuaJIT MSVC setup or msvcbuild.bat failed (exit $($process.ExitCode)). $remediation" }
            }
            finally { $process.Dispose() }
        }
        else {
            & $make.Path -C $SourceDirectory | Out-Host
            if ($LASTEXITCODE -ne 0) { throw "LuaJIT make failed (exit $LASTEXITCODE). Check the make output and the local C toolchain." }
        }

        $builtVersion = Get-LuaJitVersion $builtExecutable
        if ($builtVersion -cnotmatch $versionPattern) {
            throw "Built LuaJIT version mismatch: expected version '$expectedVersion', got '$builtVersion'."
        }
        Assert-LuaJitPaths @($stagingDirectory)
        [void][IO.Directory]::CreateDirectory($stagingDirectory)
        $stagedExecutable = Join-Path $stagingDirectory $executableName
        Copy-Item -LiteralPath $builtExecutable -Destination $stagedExecutable
        Copy-Item -LiteralPath (Join-Path $sourceFiles 'jit') -Destination $stagingDirectory -Recurse
        if ($IsWindows) { Copy-Item -LiteralPath (Join-Path $sourceFiles 'lua51.dll') -Destination $stagingDirectory }
        $companionHashes = Get-LuaJitCompanionHashes $stagingDirectory
        $stagedVersion = Get-LuaJitVersion $stagedExecutable
        if ($stagedVersion -cnotmatch $versionPattern) {
            throw "Staged LuaJIT version mismatch: expected version '$expectedVersion', got '$stagedVersion'."
        }

        Assert-LuaJitPaths @($stagedExecutable, $receiptTemporary)
        # Give this publication its own timestamp, even when Copy-Item preserves the build's mtime.
        [IO.File]::SetLastWriteTimeUtc($stagedExecutable, [DateTime]::UtcNow)
        $stagedHash = Get-LuaJitSha256 $stagedExecutable
        $receipt = Read-LuaJitInstallReceipt
        $receipt['luajit'] = [ordered]@{
            commit = $commit
            version = $stagedVersion
            sha256 = $stagedHash
            installedAtUtc = [DateTime]::UtcNow.ToString('o')
            files = $companionHashes
        }
        $receiptJson = ConvertTo-Json -InputObject $receipt -Depth 100 -WarningAction Stop
        $receiptBytes = [Text.Encoding]::UTF8.GetBytes($receiptJson + [char]10)
        Assert-LuaJitPaths @($receiptTemporary)
        $temporaryStream = [IO.File]::Open($receiptTemporary, 'CreateNew', 'Write', 'None')
        try {
            $temporaryStream.Write($receiptBytes, 0, $receiptBytes.Length)
            $temporaryStream.Flush($true)
        }
        finally { $temporaryStream.Dispose() }

        $backedUp = $false
        $published = $false
        try {
            Assert-LuaJitPaths @($backupDirectory)
            if (Test-Path -LiteralPath $installDirectory) {
                Rename-Item -LiteralPath $installDirectory -NewName (Split-Path -Leaf $backupDirectory)
                $backedUp = $true
            }
            Assert-LuaJitPaths @($stagedExecutable)
            Rename-Item -LiteralPath $stagingDirectory -NewName $commit
            $published = $true
            Assert-LuaJitPaths @($receiptTemporary)
            [IO.File]::Move($receiptTemporary, $receiptPath, $true)
        }
        catch {
            $publicationError = $_
            try {
                Assert-LuaJitPaths @($stagingDirectory, $backupDirectory)
                if ($published) { Rename-Item -LiteralPath $installDirectory -NewName (Split-Path -Leaf $stagingDirectory) }
                if ($backedUp) {
                    Assert-LuaJitPaths @($backupDirectory)
                    Rename-Item -LiteralPath $backupDirectory -NewName $commit
                }
            }
            catch { throw "LuaJIT publication failed: $publicationError. Rollback failed: $_. Check '$installDirectory' and '$backupDirectory'." }
            throw
        }
        if ($backedUp -and -not (Test-PortableReparseItem -Path $backupDirectory)) {
            Remove-Item -LiteralPath $backupDirectory -Recurse -Force -ErrorAction Continue
        }
        Write-LuaJitInstallResult 'LuaJIT installation completed' $stagedVersion
    }
    finally {
        if ([IO.File]::Exists($receiptTemporary) -and -not (Test-PortableReparseItem -Path $receiptTemporary)) {
            Remove-Item -LiteralPath $receiptTemporary -Force -ErrorAction Continue
        }
        foreach ($directory in @($stagingDirectory, $workDirectory)) {
            if ($null -ne $directory -and [IO.Directory]::Exists($directory) -and -not (Test-PortableReparseItem -Path $directory)) {
                Remove-Item -LiteralPath $directory -Recurse -Force -ErrorAction Continue
            }
        }
    }
}
finally { $lock.Dispose() }
