# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.0

<#
.SYNOPSIS
Build and install the Skill's pinned LuaJIT for local use.

.DESCRIPTION
Run this script explicitly from a PowerShell 7 session. The consumer gate,
test runner, and coverage tooling never invoke it. Pass the absolute path it
prints explicitly as -LuaJitPath. The receipt SHA-256 is machine/build-specific
evidence. The Skill pin specifies the source commit and expected version.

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
#>
[CmdletBinding()]
param(
    [string] $ToolRoot,
    [string] $SourceDirectory,
    [scriptblock] $BuildCommandForTest,
    [scriptblock] $VersionProbeForTest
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

foreach ($path in @($installedExecutable, $receiptPath, (Join-Path $ToolRoot $lockName))) {
    if (Test-PortableReparseItem -Path $path) { throw "LuaJIT install paths cannot contain reparse points or symbolic links: $path" }
}

function Get-LuaJitVersion([string] $Executable) {
    if (-not (Test-Path -LiteralPath $Executable -PathType Leaf)) { throw "LuaJIT executable is missing: $Executable" }
    if ($null -ne $VersionProbeForTest) { return ([string](& $VersionProbeForTest $Executable)).Trim() }

    $output = & $Executable -v 2>&1
    if ($LASTEXITCODE -ne 0) { throw "LuaJIT version check failed (exit $LASTEXITCODE): $output" }
    ([string]($output | Select-Object -First 1)).Trim()
}

function Get-LuaJitSha256([string] $Executable) {
    (Get-FileHash -LiteralPath $Executable -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Write-LuaJitInstallResult([string] $Status, [string] $Version) {
    Write-Host ('{0}: {1}' -f $Status, $Version)
    Write-Host 'Pass the absolute executable path explicitly as -LuaJitPath.'
    Write-Host 'The receipt SHA-256 is machine/build-specific evidence. The portable pin is the source commit and expected version.'
    $installedExecutable
}

[void][IO.Directory]::CreateDirectory($ToolRoot)
$lock = Enter-PortableFileLock -Root $ToolRoot -Leaf $lockName -TimeoutMilliseconds 0 -Label 'LuaJIT install'
try {
    $receipt = if (Test-Path -LiteralPath $receiptPath) {
        $jsonOptions = @{ AsHashtable = $true }
        if ($PSVersionTable.PSVersion -ge [version]'7.5') { $jsonOptions['DateKind'] = 'String' }
        Get-Content -LiteralPath $receiptPath -Raw | ConvertFrom-Json @jsonOptions
    }
    else { [ordered]@{ schemaVersion = 1; pester = $null; powerShell = $null } }
    if ($receipt -isnot [Collections.IDictionary]) { throw "Install receipt must be a JSON object: $receiptPath" }
    $existing = $receipt['luajit']
    if ($existing -is [Collections.IDictionary] -and $existing['commit'] -ceq $commit -and
        ([string]$existing['version']).StartsWith($expectedVersion, [StringComparison]::Ordinal) -and
        (Test-Path -LiteralPath $installedExecutable -PathType Leaf) -and
        (Get-LuaJitSha256 $installedExecutable) -ceq $existing['sha256']) {
        $installedVersion = try { Get-LuaJitVersion $installedExecutable } catch { $null }
        if ($installedVersion -ceq $existing['version']) {
            Write-LuaJitInstallResult 'LuaJIT is already installed and matches its receipt' $installedVersion
            return
        }
    }

    $git = Get-Command -Name git -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $git) { throw 'Git was not found. Install Git and ensure git is on PATH.' }
    if ($null -eq $BuildCommandForTest) {
        if ($IsWindows) {
            $remediation = 'Install Visual Studio Build Tools with Desktop development with C++ and MSVC x64/x86 build tools.'
            $programFilesX86 = [Environment]::GetFolderPath('ProgramFilesX86')
            $vswhere = [IO.Path]::Combine($programFilesX86, 'Microsoft Visual Studio', 'Installer', 'vswhere.exe')
            if (-not (Test-Path -LiteralPath $vswhere -PathType Leaf)) { throw "vswhere.exe was not found. $remediation" }
            $installationPath = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath |
                Select-Object -First 1
            if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($installationPath)) {
                throw "MSVC x64 tools were not found by vswhere.exe. $remediation"
            }
            $vcvars = Join-Path $installationPath 'VC/Auxiliary/Build/vcvars64.bat'
            if (-not (Test-Path -LiteralPath $vcvars -PathType Leaf)) { throw "vcvars64.bat was not found at '$vcvars'. $remediation" }
            if ($vcvars.Contains('%')) { throw "The Visual Studio path contains a percent sign that cmd.exe would expand: $vcvars" }
            $cmd = Get-Command -Name cmd.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($null -eq $cmd) { throw 'cmd.exe was not found. Restore cmd.exe on PATH to run the MSVC build.' }
        }
        else {
            $make = Get-Command -Name make -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($null -eq $make) { throw 'make was not found. Install make and a C toolchain for your platform and ensure make is on PATH.' }
        }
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
        if (-not $builtVersion.StartsWith($expectedVersion, [StringComparison]::Ordinal)) {
            throw "LuaJIT version mismatch: expected prefix '$expectedVersion', got '$builtVersion'."
        }
        [void][IO.Directory]::CreateDirectory($stagingDirectory)
        $stagedExecutable = Join-Path $stagingDirectory $executableName
        Copy-Item -LiteralPath $builtExecutable -Destination $stagedExecutable
        Copy-Item -LiteralPath (Join-Path $sourceFiles 'jit') -Destination $stagingDirectory -Recurse
        if ($IsWindows) { Copy-Item -LiteralPath (Join-Path $sourceFiles 'lua51.dll') -Destination $stagingDirectory }
        $stagedVersion = Get-LuaJitVersion $stagedExecutable
        if (-not $stagedVersion.StartsWith($expectedVersion, [StringComparison]::Ordinal)) {
            throw "Staged LuaJIT version mismatch: expected prefix '$expectedVersion', got '$stagedVersion'."
        }

        $receipt['luajit'] = [ordered]@{
            commit = $commit
            version = $stagedVersion
            sha256 = Get-LuaJitSha256 $stagedExecutable
            installedAtUtc = [DateTime]::UtcNow.ToString('o')
        }
        $receiptJson = ConvertTo-Json -InputObject $receipt -Depth 100 -WarningAction Stop
        [IO.File]::WriteAllText($receiptTemporary, $receiptJson + [char]10)

        $backedUp = $false
        $published = $false
        try {
            if (Test-Path -LiteralPath $installDirectory) {
                Rename-Item -LiteralPath $installDirectory -NewName (Split-Path -Leaf $backupDirectory)
                $backedUp = $true
            }
            Rename-Item -LiteralPath $stagingDirectory -NewName $commit
            $published = $true
            [IO.File]::Move($receiptTemporary, $receiptPath, $true)
        }
        catch {
            $publicationError = $_
            try {
                if ($published) { Rename-Item -LiteralPath $installDirectory -NewName (Split-Path -Leaf $stagingDirectory) }
                if ($backedUp) { Rename-Item -LiteralPath $backupDirectory -NewName $commit }
            }
            catch { throw "LuaJIT publication failed: $publicationError. Rollback failed: $_. Check '$installDirectory' and '$backupDirectory'." }
            throw
        }
        if ($backedUp) { Remove-Item -LiteralPath $backupDirectory -Recurse -Force -ErrorAction Continue }
        Write-LuaJitInstallResult 'LuaJIT installation completed' $stagedVersion
    }
    finally {
        if ([IO.File]::Exists($receiptTemporary)) { Remove-Item -LiteralPath $receiptTemporary -Force -ErrorAction Continue }
        foreach ($directory in @($stagingDirectory, $workDirectory)) {
            if ($null -ne $directory -and [IO.Directory]::Exists($directory)) {
                Remove-Item -LiteralPath $directory -Recurse -Force -ErrorAction Continue
            }
        }
    }
}
finally { $lock.Dispose() }
