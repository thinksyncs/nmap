# Install the loopback demos from their matching Windows x64 release archive.
[CmdletBinding()]
param(
    [string]$InstallDirectory,
    [string]$ArchivePath,
    [switch]$WithSsh,
    [string]$Wheelhouse
)

$ErrorActionPreference = 'Stop'
$expected = '__ARCHIVE_SHA256__'

function Get-FullFilesystemPath([string]$Path) {
    $provider = $null
    $drive = $null
    $resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath(
        $Path, [ref]$provider, [ref]$drive
    )
    if ($provider.Name -ne 'FileSystem') {
        throw "Use a filesystem path: $Path"
    }
    [IO.Path]::GetFullPath($resolved)
}

function Find-Python([int]$MinimumMinor) {
    $candidates = @(
        @{ Name = 'py.exe'; Prefix = @('-3'); Display = 'py -3' }
        @{ Name = 'python.exe'; Prefix = @(); Display = 'python' }
    )
    foreach ($candidate in $candidates) {
        $command = Get-Command $candidate.Name -CommandType Application -ErrorAction SilentlyContinue |
            Select-Object -First 1
        if ($command) {
            $arguments = $candidate.Prefix + @(
                '-I', '-c', "import sys; sys.exit(sys.implementation.name != 'cpython' or sys.version_info[:2] < (3, $MinimumMinor))"
            )
            try {
                & $command.Path @arguments 2>$null | Out-Null
                if ($LASTEXITCODE -eq 0) {
                    return @{ Path = $command.Path; Prefix = $candidate.Prefix; Display = $candidate.Display }
                }
            } catch {
                Write-Verbose "$($candidate.Name) did not provide Python 3.$MinimumMinor or newer."
            }
        }
    }
    throw "Install Python 3.$MinimumMinor or newer so py.exe or python.exe is available, then try again."
}

function Invoke-Checked([string]$Program, [string[]]$Arguments, [string]$Action) {
    & $Program @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$Action exited with code $LASTEXITCODE."
    }
}

if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
    throw 'Run this installer from PowerShell on Windows x64.'
}
$architecture = $env:PROCESSOR_ARCHITECTURE
if ($env:PROCESSOR_ARCHITEW6432) {
    $architecture = $env:PROCESSOR_ARCHITEW6432
}
if ($architecture -ne 'AMD64') {
    throw 'This archive contains Windows x64 binaries.'
}
if ($expected -notmatch '^[0-9a-f]{64}$') {
    throw 'Use install.ps1 from the same Windows release bundle as basehttp-demo-windows-x64.zip.'
}
if ($Wheelhouse -and -not $WithSsh) {
    throw '-Wheelhouse requires -WithSsh.'
}
if ($Wheelhouse) {
    $Wheelhouse = Get-FullFilesystemPath $Wheelhouse
    if (-not [IO.Directory]::Exists($Wheelhouse)) {
        throw "Wheel directory does not exist: $Wheelhouse"
    }
}
if (-not $InstallDirectory) {
    $InstallDirectory = Join-Path $env:LOCALAPPDATA 'basehttp-demo'
}
$target = Get-FullFilesystemPath $InstallDirectory
$target = $target.TrimEnd([char[]]@('\', '/'))
$parent = [IO.Path]::GetDirectoryName($target)
if (-not $parent -or [IO.Path]::GetPathRoot($target) -eq $target) {
    throw 'Choose a new installation directory within your user profile.'
}
if ([IO.File]::Exists($target) -or [IO.Directory]::Exists($target)) {
    throw "Installation path already exists: $target"
}
if (-not $ArchivePath) {
    $ArchivePath = Join-Path $PSScriptRoot 'basehttp-demo-windows-x64.zip'
}
$sourceArchive = Get-FullFilesystemPath $ArchivePath
if (-not [IO.File]::Exists($sourceArchive)) {
    throw "Windows demo ZIP was not found: $sourceArchive"
}
$minimumMinor = if ($WithSsh) { 10 } else { 9 }
$python = Find-Python $minimumMinor

[void][IO.Directory]::CreateDirectory($parent)
$stage = Join-Path $parent ('.basehttp-install-' + [Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($stage)
$published = $false
$completed = $false
try {
    # Hash and extract the same staged copy even if the source file changes.
    $archive = Join-Path $stage 'demo.zip'
    [IO.File]::Copy($sourceArchive, $archive)
    if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ine $expected) {
        throw 'The ZIP checksum does not match this installer. Use both files from the same Windows release.'
    }
    if (-not ('System.IO.Compression.ZipFile' -as [type])) {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
    }
    [IO.Compression.ZipFile]::ExtractToDirectory($archive, $stage)
    $demo = Join-Path $stage 'basehttp-demo'
    $requiredFiles = @(
        'README.md', 'README-ja.md',
        'camouflage/reference_app.py', 'camouflage/adapter.py',
        'camouflage/lua/decide.lua', 'camouflage/lua/dionaea_sip.lua',
        'camouflage/tests/test_profile.lua', 'liblua/lua.exe',
        'nginx/nginx.exe', 'nginx-windows.conf', 'prepare-https.ps1',
        'ftp-demo/bin/proftpd.exe', 'ftp-demo/check.py', 'ftp-demo/foreground.sh',
        'ftp-demo/proftpd.conf', 'ftp-demo/proftpd-normal.conf', 'ftp-demo/proftpd-nepenthes.conf'
    )
    if ($WithSsh) {
        $requiredFiles += @(
            'camouflage/requirements-ssh.txt', 'camouflage/ssh_service.py',
            'camouflage/windows_sample.py'
        )
    }
    foreach ($file in $requiredFiles) {
        if (-not [IO.File]::Exists((Join-Path $demo $file))) {
            throw "The Windows demo ZIP is missing $file."
        }
    }
    $lua = Join-Path $demo 'liblua\lua.exe'
    $profile = Join-Path $demo 'camouflage\tests\test_profile.lua'
    Invoke-Checked $lua @('-E', $profile) 'Lua profile self-test'

    # Moving a directory refuses an existing target and keeps publication on
    # the same volume. Build the venv at its final path for Windows launchers.
    [IO.Directory]::Move($demo, $target)
    $published = $true
    if ($WithSsh) {
        $venv = Join-Path $target '.ssh-venv'
        $venvArgs = $python.Prefix + @('-I', '-m', 'venv', $venv)
        Invoke-Checked $python.Path $venvArgs 'Virtual environment creation'
        $venvPython = Join-Path $venv 'Scripts\python.exe'
        $requirements = Join-Path $target 'camouflage\requirements-ssh.txt'
        $pipArgs = @(
            '-I', '-m', 'pip', '--isolated', '--require-virtualenv', '--disable-pip-version-check',
            '--no-input', '--no-cache-dir', 'install', '--only-binary=:all:', '-r', $requirements
        )
        if ($Wheelhouse) {
            $pipArgs += @('--no-index', '--find-links', $Wheelhouse)
        } else {
            $pipArgs += @('--index-url', 'https://pypi.org/simple')
        }
        # Disable pip configuration files, including global find-links.
        $previousPipConfig = [Environment]::GetEnvironmentVariable('PIP_CONFIG_FILE', 'Process')
        try {
            [Environment]::SetEnvironmentVariable('PIP_CONFIG_FILE', 'nul', 'Process')
            Invoke-Checked $venvPython $pipArgs 'SSH dependency installation'
        } finally {
            [Environment]::SetEnvironmentVariable('PIP_CONFIG_FILE', $previousPipConfig, 'Process')
        }
        $ssh = Join-Path $target 'camouflage\ssh_service.py'
        Invoke-Checked $venvPython @('-E', '-s', '-B', $ssh, '--help') 'SSH demo self-test' | Out-Null
    }
    $completed = $true
} finally {
    if ($published -and -not $completed) {
        try {
            [IO.Directory]::Delete($target, $true)
        } catch {
            Write-Warning "Could not remove the incomplete installation at $target. $($_.Exception.Message)"
        }
    }
    try {
        [IO.Directory]::Delete($stage, $true)
    } catch {
        Write-Warning "Could not clean up installer files at $stage. $($_.Exception.Message)"
    }
}

Write-Host "Installed in $target"
Write-Host "Python command: $($python.Display)"
Write-Host "Lua executable: $(Join-Path $target 'liblua\lua.exe')"
if ($WithSsh) {
    Write-Host "SSH Python executable: $venvPython"
}
Write-Host "Setup and launch instructions: $(Join-Path $target 'README.md')"
