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

The LuaJIT installer holds the lock file .luajit-install.lock beside
install-receipt.json for its whole run. Install-TestEnvironment.ps1 takes the
same lock to re-read the receipt, replace only its pester or powerShell entry,
and write the receipt atomically, so neither installer overwrites the other's
entry. Either installer waits up to five seconds for the lock and then stops
with "Unable to acquire the ... lock within 5000 milliseconds."

Each publication first writes .luajit-install-transaction.json beside the
receipt. It records the transaction id, its backup name, the previous install's
file hashes, the new install's file hashes, and the pending receipt. While the
marker exists, the install directory may be briefly missing or replaced and the
receipt may lag the executable; treat the install as busy. The next run
completes a published transaction or restores this transaction's verified
backup.

If the marker is not valid JSON, is incomplete, or no longer matches the
backup or install it names, the install stops with "The interrupted LuaJIT
install transaction in '<marker>' cannot be recovered automatically: <reason>
Nothing was restored or deleted. Inspect the marker and the backup it names,
then remove the marker to continue." To recover: keep the directory under
luajit/ that holds the install you want (luajit/<commit>, or rename
luajit/<commit>.backup-<id> back to luajit/<commit>), delete
.luajit-install-transaction.json, and run the installer again. The next run
verifies the install against the receipt and rebuilds it if they differ.

A backup, staging directory, or temporary file that no marker owns, for
example one left by an older installer version, is reported with a warning
and kept, never restored or deleted. Once you no longer need it, delete it
manually. The warned paths match these patterns:
  luajit/<commit>.backup-*      (may hold the only copy of a previous install)
  luajit/<commit>.staging-*
  luajit/<commit>.discard-*
  install-receipt.*.tmp
  .luajit-install-transaction.*.tmp

At the end of each run the installer removes the temporary clone directory
(luajit-install-<id> under the system temporary directory), staging directory,
and temporary files it created. It never deletes through a junction or
symbolic link: a link nested inside one of them is removed as a link without
touching its target, and a temporary path that is itself a link, or sits below
one, is kept. A kept or unremovable temporary path is reported with the warning
"LuaJIT installer temporary path was kept: <path> (<reason>)." and does not
change the install result. Delete that path manually; if it is a link, remove
only the link.

The receipt files table lists every published file except the executable. A
missing or extra file, including a top-level one, forces a rebuild.

The Windows build runs through cmd.exe, so it rejects a UNC or '^' source or
temporary path before building.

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

.PARAMETER TransactionHookForTest
Test only. Receives each publication phase name: Prepared, BackedUp, Published,
Committed, and Discarding (the backup was moved aside and is about to be deleted).
#>
[CmdletBinding()]
param(
    [string] $ToolRoot,
    [string] $SourceDirectory,
    [scriptblock] $BuildCommandForTest,
    [scriptblock] $VersionProbeForTest,
    [hashtable] $NativeCommandsForTest = @{},
    [scriptblock] $TransactionHookForTest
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
$transactionMarkerPath = Join-Path $ToolRoot '.luajit-install-transaction.json'
$lockName = '.luajit-install.lock'
$versionPattern = '\A' + [regex]::Escape($expectedVersion) + '(?:\s|\z)'

function Assert-LuaJitPaths([string[]] $AdditionalPaths = @()) {
    # The executable and receipt checks also walk the install directory, install parent, and tool root.
    foreach ($path in @($installedExecutable, $receiptPath, $transactionMarkerPath) + $AdditionalPaths) {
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

function Get-LuaJitTextSha256([string] $Text) {
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Text))).ToLowerInvariant()
}

function Get-LuaJitDirectoryInventory([string] $Directory) {
    # Every file below the directory, top level included, keyed by its '/' relative path.
    Assert-LuaJitPaths @($Directory)
    $paths = [Collections.Generic.SortedDictionary[string, string]]::new([StringComparer]::Ordinal)
    foreach ($entry in @(Get-ChildItem -LiteralPath $Directory -Recurse -Force)) {
        if (($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0 -or $entry.LinkType) {
            throw "LuaJIT install files cannot contain reparse points or symbolic links: $($entry.FullName)"
        }
        if ($entry.PSIsContainer) { continue }
        $relativePath = [IO.Path]::GetRelativePath($Directory, $entry.FullName).Replace([IO.Path]::DirectorySeparatorChar, '/')
        $paths[$relativePath] = $entry.FullName
    }
    $files = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    foreach ($relativePath in $paths.Keys) { $files[$relativePath] = Get-LuaJitSha256 $paths[$relativePath] }
    $files
}

function Test-LuaJitInventoryEqual($Actual, $Expected) {
    if ($Actual -isnot [Collections.IDictionary] -or $Expected -isnot [Collections.IDictionary] -or $Actual.Count -ne $Expected.Count) {
        return $false
    }
    foreach ($relativePath in $Actual.Keys) {
        if (-not $Expected.Contains($relativePath) -or [string]$Expected[$relativePath] -cne [string]$Actual[$relativePath]) { return $false }
    }
    $true
}

function Get-LuaJitCompanionHashes([string] $Directory) {
    # The receipt files table lists every published file except the executable, which the sha256 field covers.
    $jitDirectory = Join-Path $Directory 'jit'
    $requiredFiles = @((Join-Path $jitDirectory 'vmdef.lua'))
    if ($IsWindows) { $requiredFiles += Join-Path $Directory 'lua51.dll' }
    foreach ($path in $requiredFiles) {
        if (-not [IO.File]::Exists($path)) { throw "Required LuaJIT companion file is missing: $path" }
    }
    Assert-LuaJitPaths (@($jitDirectory) + $requiredFiles)
    $files = Get-LuaJitDirectoryInventory $Directory
    $files.Remove($executableName)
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

function New-LuaJitReceiptText([Collections.IDictionary] $Entry) {
    # Replace only the luajit member. Other members keep their JSON tokens, including high-precision numbers.
    [void](Read-LuaJitInstallReceipt)
    $text = if ([IO.File]::Exists($receiptPath)) { [IO.File]::ReadAllText($receiptPath) }
    else { '{"schemaVersion":1,"pester":null,"powerShell":null}' }
    $documentOptions = [Text.Json.JsonDocumentOptions]::new()
    $documentOptions.MaxDepth = 128
    $root = [Text.Json.Nodes.JsonNode]::Parse($text, $null, $documentOptions)
    if ($root -isnot [Text.Json.Nodes.JsonObject]) { throw "Install receipt must be a JSON object: $receiptPath" }
    $entryJson = ConvertTo-Json -InputObject $Entry -Depth 20 -Compress -WarningAction Stop
    [void]$root.Remove('luajit')
    $root.Add('luajit', [Text.Json.Nodes.JsonNode]::Parse($entryJson))
    $options = [Text.Json.JsonSerializerOptions]::new()
    $options.WriteIndented = $true
    $options.Encoder = [Text.Encodings.Web.JavaScriptEncoder]::UnsafeRelaxedJsonEscaping
    $root.ToJsonString($options) + [char]10
}

function Write-LuaJitNewFile([string] $Path, [string] $Text) {
    Assert-LuaJitPaths @($Path)
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes($Text)
    $stream = [IO.File]::Open($Path, 'CreateNew', 'Write', 'None')
    try {
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush($true)
    }
    finally { $stream.Dispose() }
}

function Write-LuaJitAtomicFile([string] $Path, [string] $Temporary, [string] $Text) {
    Write-LuaJitNewFile $Temporary $Text
    Assert-LuaJitPaths @($Temporary, $Path)
    [IO.File]::Move($Temporary, $Path, $true)
}

function Remove-LuaJitOwnedItem([string] $Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return }
    if (Test-PortableReparseItem -Path $Path) { throw "LuaJIT install paths cannot contain reparse points or symbolic links: $Path" }
    Remove-Item -LiteralPath $Path -Recurse -Force
}

function Test-LuaJitLinkEntry([IO.FileSystemInfo] $Entry) {
    # A junction, symbolic link, or other reparse point. A hard link is an ordinary file entry: deleting it never
    # reaches another directory.
    ($Entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0 -or
        (-not [string]::IsNullOrWhiteSpace([string]$Entry.LinkType) -and [string]$Entry.LinkType -cne 'HardLink')
}

function Remove-LuaJitTemporaryTree([string] $Directory) {
    # Delete a directory tree this run created without following any link inside it. A nested junction or
    # symbolic link is unlinked as an entry and never enumerated, so the files it points to are untouched.
    $self = Get-Item -LiteralPath $Directory -Force
    if (Test-LuaJitLinkEntry $self) { throw "'$Directory' became a junction or symbolic link during cleanup." }
    foreach ($entry in @(Get-ChildItem -LiteralPath $Directory -Force)) {
        if (Test-LuaJitLinkEntry $entry) {
            if ($entry.PSIsContainer -and $IsWindows) { [IO.Directory]::Delete($entry.FullName, $false) }
            else { [IO.File]::Delete($entry.FullName) }
        }
        elseif ($entry.PSIsContainer) { Remove-LuaJitTemporaryTree $entry.FullName }
        else {
            # Git object files are read-only; clear that bit on this plain file only.
            $entry.Attributes = $entry.Attributes -band -bnot [IO.FileAttributes]::ReadOnly
            [IO.File]::Delete($entry.FullName)
        }
    }
    [IO.Directory]::Delete($Directory, $false)
}

function Remove-LuaJitRunTemporaryItem([string] $Path) {
    # Clean a temporary path this run created. Never delete through a junction or symbolic link: when the path
    # itself or a parent directory is one, or removal fails, keep it and name it so it can be deleted manually.
    # A kept temporary path never changes the install result.
    if ([string]::IsNullOrEmpty($Path)) { return }
    try {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
        if ($null -eq $item) { return }
        if (Test-PortableReparseItem -Path $Path) {
            $reason = 'it or a parent directory is a junction or symbolic link, so it was not deleted through the link'
        }
        else {
            if ($item.PSIsContainer) { Remove-LuaJitTemporaryTree $Path }
            else {
                $item.Attributes = $item.Attributes -band -bnot [IO.FileAttributes]::ReadOnly
                [IO.File]::Delete($Path)
            }
            return
        }
    }
    catch { $reason = "removal failed: $($_.Exception.Message)" }
    $message = "LuaJIT installer temporary path was kept: $Path ($reason). Nothing was deleted through a junction or symbolic link, and the install result is unchanged. Delete '$Path' manually once it is no longer needed; if it is a link, remove only the link."
    # The warning is diagnostic only. A caller's -WarningAction Stop or $WarningPreference = 'Stop' must not turn it
    # into a failure or stop the remaining cleanup, so a terminated warning is written to stderr instead.
    try { Write-Warning $message }
    catch { [Console]::Error.WriteLine("WARNING: $message") }
}

function Invoke-LuaJitTransactionHook([string] $Phase) {
    if ($null -ne $TransactionHookForTest) { & $TransactionHookForTest $Phase }
}

function Remove-LuaJitTransactionBackup([string] $Backup, [string] $Discard) {
    # Move the verified backup to a cleanup-only name first. An interrupted or partial delete then leaves a
    # directory that the next run deletes without restoring, instead of a damaged backup that blocks recovery.
    Assert-LuaJitPaths @($Backup, $Discard)
    if (Test-Path -LiteralPath $Backup) { Rename-Item -LiteralPath $Backup -NewName (Split-Path -Leaf $Discard) }
    Invoke-LuaJitTransactionHook 'Discarding'
    Remove-LuaJitOwnedItem $Discard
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
        # The published directory must hold exactly the recorded files: an extra or missing file forces a rebuild.
        if (-not (Test-LuaJitInventoryEqual (Get-LuaJitCompanionHashes $installDirectory) $Entry['files'])) { return }
        $version = Get-LuaJitVersion $installedExecutable
        if ($version -ceq $Entry['version']) { $version }
    }
    catch { return }
}

function Read-LuaJitTransactionMarker {
    $fail = { param($Reason) throw "The interrupted LuaJIT install transaction in '$transactionMarkerPath' cannot be recovered automatically: $Reason Nothing was restored or deleted. Inspect the marker and the backup it names, then remove the marker to continue." }
    try { $marker = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($transactionMarkerPath)) -AsHashtable -NoEnumerate -DateKind String }
    catch { & $fail 'the marker is not valid JSON.' }
    if ($marker -isnot [Collections.IDictionary] -or $marker['schemaVersion'] -ne 1 -or
        [string]$marker['id'] -cnotmatch '\A[0-9a-f]{32}\z' -or [string]$marker['commit'] -cnotmatch '\A[0-9a-f]{40}\z' -or
        [string]$marker['backup'] -cne ('{0}.backup-{1}' -f $marker['commit'], $marker['id']) -or
        $marker['publishedFiles'] -isnot [Collections.IDictionary] -or $marker['publishedFiles'].Count -eq 0 -or
        ($null -ne $marker['previousFiles'] -and $marker['previousFiles'] -isnot [Collections.IDictionary]) -or
        $marker['pendingReceipt'] -isnot [string] -or
        (Get-LuaJitTextSha256 $marker['pendingReceipt']) -cne [string]$marker['pendingReceiptSha256']) {
        & $fail 'the marker is incomplete or its pending receipt hash does not match.'
    }
    $previousSha256 = if ($null -eq $marker['previousFiles']) { $null } else { $marker['previousFiles'][$executableName] }
    if ([string]$previousSha256 -cne [string]$marker['previousSha256']) { & $fail 'the recorded previous SHA-256 does not match the recorded previous files.' }
    $pending = ConvertFrom-Json -InputObject $marker['pendingReceipt'] -AsHashtable -NoEnumerate -DateKind String
    if ($pending -isnot [Collections.IDictionary] -or $pending['luajit'] -isnot [Collections.IDictionary] -or
        $pending['luajit']['commit'] -cne $marker['commit']) {
        & $fail 'the pending receipt does not describe the transaction commit.'
    }
    [pscustomobject]@{ Marker = $marker; Entry = $pending['luajit']; Fail = $fail }
}

function Resolve-LuaJitInterruptedTransaction {
    $transaction = Read-LuaJitTransactionMarker
    $marker = $transaction.Marker
    $fail = $transaction.Fail
    $id = [string]$marker['id']
    $target = Join-Path $installParent ([string]$marker['commit'])
    $backup = Join-Path $installParent ([string]$marker['backup'])
    $staging = "$target.staging-$id"
    $discard = "$target.discard-$id"
    $ownedFiles = @((Join-Path $ToolRoot "install-receipt.$id.tmp"), (Join-Path $ToolRoot ".luajit-install-transaction.$id.tmp"))
    Assert-LuaJitPaths (@($target, $backup, $staging, $discard) + $ownedFiles)

    $targetExists = Test-Path -LiteralPath $target
    $published = $targetExists -and (Test-LuaJitInventoryEqual (Get-LuaJitDirectoryInventory $target) $marker['publishedFiles'])
    $hasBackup = Test-Path -LiteralPath $backup
    $hasDiscard = Test-Path -LiteralPath $discard
    # A discard directory exists only after the new build was published and the receipt committed.
    if ($hasDiscard -and -not $published) { & $fail "'$discard' exists but '$target' is not the recorded new build." }
    if ($hasBackup) {
        # Use a backup only when it is this transaction's backup and still holds the recorded previous install.
        if ($null -eq $marker['previousFiles']) { & $fail "backup '$backup' exists but the transaction recorded no previous install." }
        if (-not (Test-LuaJitInventoryEqual (Get-LuaJitDirectoryInventory $backup) $marker['previousFiles'])) {
            & $fail "backup '$backup' no longer matches the recorded previous install (executable SHA-256 $($marker['previousSha256']))."
        }
    }

    foreach ($path in $ownedFiles) { Remove-LuaJitOwnedItem $path }
    if ($published) {
        $current = (Read-LuaJitInstallReceipt)['luajit']
        $committed = $current -is [Collections.IDictionary] -and
            (ConvertTo-Json -InputObject $current -Depth 20 -Compress) -ceq (ConvertTo-Json -InputObject $transaction.Entry -Depth 20 -Compress)
        if (-not $committed) { Write-LuaJitAtomicFile $receiptPath $ownedFiles[0] (New-LuaJitReceiptText $transaction.Entry) }
        Remove-LuaJitTransactionBackup $backup $discard
        Write-Host "Completed the interrupted LuaJIT install transaction $id."
    }
    elseif ($hasBackup) {
        if ($targetExists) { & $fail "'$target' exists beside its backup but is not the recorded new build." }
        Rename-Item -LiteralPath $backup -NewName (Split-Path -Leaf $target)
        Write-Host "Restored the previous LuaJIT install from the interrupted transaction $id."
    }
    Remove-LuaJitOwnedItem $staging
    Remove-LuaJitOwnedItem $transactionMarkerPath
}

function Repair-LuaJitInterruptedInstall {
    Assert-LuaJitPaths
    if (Test-Path -LiteralPath $transactionMarkerPath) { Resolve-LuaJitInterruptedTransaction }
    # Residue that no transaction marker owns may hold the only copy of a previous install: report it, never use or delete it.
    $residue = @(
        if ([IO.Directory]::Exists($installParent)) {
            Get-ChildItem -LiteralPath $installParent -Filter "$commit.backup-*" -Force
            Get-ChildItem -LiteralPath $installParent -Filter "$commit.staging-*" -Force
            Get-ChildItem -LiteralPath $installParent -Filter "$commit.discard-*" -Force
        }
        Get-ChildItem -LiteralPath $ToolRoot -Filter 'install-receipt.*.tmp' -Force
        Get-ChildItem -LiteralPath $ToolRoot -Filter '.luajit-install-transaction.*.tmp' -Force
    )
    foreach ($item in $residue) {
        Write-Warning "LuaJIT install residue is not part of a recorded transaction and was kept for inspection: $($item.FullName). Remove it manually once it is no longer needed."
    }
}

function Assert-LuaJitCmdPath([string] $Path, [string] $Label) {
    # cmd.exe cannot use a UNC working directory and 'call' re-parses carets.
    if ($Path.StartsWith('\\', [StringComparison]::Ordinal) -or $Path.StartsWith('//', [StringComparison]::Ordinal)) {
        throw "The LuaJIT $Label is a UNC path that cmd.exe cannot use as its working directory: $Path. Use a local or mapped drive path."
    }
    if ($Path.Contains('^')) {
        throw "The LuaJIT $Label contains '^', which cmd.exe 'call' would misparse: $Path. Use a path without '^'."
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
    Repair-LuaJitInterruptedInstall
    $installedVersion = Get-VerifiedLuaJitVersion (Read-LuaJitInstallReceipt)['luajit']
    if ($installedVersion) {
        Assert-LuaJitPaths
        Write-LuaJitInstallResult 'LuaJIT is already installed and matches its receipt' $installedVersion
        return
    }

    $git = Get-Command -Name git -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $git) { throw 'Git was not found. Install Git and ensure git is on PATH.' }
    $useMsvc = ($IsWindows -and $null -eq $BuildCommandForTest) -or $NativeCommandsForTest.ContainsKey('VsWhere')
    if ($useMsvc) {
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
        if ($vcvars.Contains('^')) { throw "The Visual Studio path contains '^', which cmd.exe 'call' would misparse: $vcvars" }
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
    $discardDirectory = "$installDirectory.discard-$id"
    $receiptTemporary = Join-Path $ToolRoot "install-receipt.$id.tmp"
    $markerTemporary = Join-Path $ToolRoot ".luajit-install-transaction.$id.tmp"
    if ($useMsvc) {
        # Reject paths that the cmd.exe build cannot use before cloning or building anything.
        if ([string]::IsNullOrWhiteSpace($SourceDirectory)) {
            Assert-LuaJitCmdPath (Join-Path ([IO.Path]::GetTempPath()) "luajit-install-$id") 'temporary directory'
        }
        else { Assert-LuaJitCmdPath $SourceDirectory 'source directory' }
    }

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
        if ($useMsvc) { Assert-LuaJitCmdPath $SourceDirectory 'source directory' }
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
        $stagedVersion = Get-LuaJitVersion $stagedExecutable
        if ($stagedVersion -cnotmatch $versionPattern) {
            throw "Staged LuaJIT version mismatch: expected version '$expectedVersion', got '$stagedVersion'."
        }

        Assert-LuaJitPaths @($stagedExecutable, $receiptTemporary, $markerTemporary)
        # Give this publication its own timestamp, even when Copy-Item preserves the build's mtime.
        [IO.File]::SetLastWriteTimeUtc($stagedExecutable, [DateTime]::UtcNow)
        $companionHashes = Get-LuaJitCompanionHashes $stagingDirectory
        $publishedFiles = Get-LuaJitDirectoryInventory $stagingDirectory
        $previousFiles = $null
        if (Test-Path -LiteralPath $installDirectory) {
            if (-not [IO.Directory]::Exists($installDirectory)) { throw "The LuaJIT install path is not a directory: $installDirectory" }
            $previousFiles = Get-LuaJitDirectoryInventory $installDirectory
        }
        $receiptText = New-LuaJitReceiptText ([ordered]@{
                commit = $commit
                version = $stagedVersion
                sha256 = $publishedFiles[$executableName]
                installedAtUtc = [DateTime]::UtcNow.ToString('o')
                files = $companionHashes
            })

        # The marker records the transaction before any install path changes. It also tells readers that the
        # install directory may be briefly missing or replaced and that the receipt may lag the executable.
        $marker = [ordered]@{
            schemaVersion = 1
            id = $id
            commit = $commit
            backup = Split-Path -Leaf $backupDirectory
            previousSha256 = if ($null -eq $previousFiles) { $null } else { $previousFiles[$executableName] }
            previousFiles = $previousFiles
            publishedFiles = $publishedFiles
            pendingReceiptSha256 = Get-LuaJitTextSha256 $receiptText
            pendingReceipt = $receiptText
        }
        Write-LuaJitAtomicFile $transactionMarkerPath $markerTemporary (ConvertTo-Json -InputObject $marker -Depth 20 -WarningAction Stop)
        Invoke-LuaJitTransactionHook 'Prepared'
        Write-LuaJitNewFile $receiptTemporary $receiptText

        $backedUp = $false
        $published = $false
        try {
            Assert-LuaJitPaths @($backupDirectory)
            if ($null -ne $previousFiles) {
                Rename-Item -LiteralPath $installDirectory -NewName (Split-Path -Leaf $backupDirectory)
                $backedUp = $true
                Invoke-LuaJitTransactionHook 'BackedUp'
            }
            Assert-LuaJitPaths @($stagedExecutable)
            Rename-Item -LiteralPath $stagingDirectory -NewName $commit
            $published = $true
            Invoke-LuaJitTransactionHook 'Published'
            Assert-LuaJitPaths @($receiptTemporary)
            [IO.File]::Move($receiptTemporary, $receiptPath, $true)
            Invoke-LuaJitTransactionHook 'Committed'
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
            catch { throw "LuaJIT publication failed: $publicationError. Rollback failed: $_. Check '$installDirectory', '$backupDirectory' and '$transactionMarkerPath'; the next run recovers them." }
            Remove-LuaJitOwnedItem $transactionMarkerPath
            throw
        }
        try {
            if ($backedUp) { Remove-LuaJitTransactionBackup $backupDirectory $discardDirectory }
            Remove-LuaJitOwnedItem $transactionMarkerPath
        }
        catch { Write-Warning "LuaJIT was installed, but transaction cleanup failed: $_. The next run completes it." }
        Write-LuaJitInstallResult 'LuaJIT installation completed' $stagedVersion
    }
    finally {
        foreach ($path in @($receiptTemporary, $markerTemporary, $stagingDirectory, $workDirectory)) { Remove-LuaJitRunTemporaryItem $path }
    }
}
finally { $lock.Dispose() }
