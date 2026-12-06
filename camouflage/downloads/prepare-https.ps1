# Copy the bundled nginx into a path the Windows nginx worker can open.
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$Directory
)

$ErrorActionPreference = 'Stop'
$provider = $null
$drive = $null
$resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath(
    $Directory, [ref]$provider, [ref]$drive
)
if ($provider.Name -ne 'FileSystem') {
    throw 'Choose a filesystem directory for HTTPS.'
}
$target = [IO.Path]::GetFullPath($resolved).TrimEnd([char[]]@('\', '/'))
$parent = [IO.Path]::GetDirectoryName($target)
if (-not $parent -or $target -match '[^\x20-\x7e]') {
    throw 'Choose a new HTTPS directory whose full path uses only printable ASCII characters.'
}
if ([IO.File]::Exists($target) -or [IO.Directory]::Exists($target)) {
    throw "The HTTPS directory already exists at $target."
}

$nginx = Join-Path $PSScriptRoot 'nginx'
$configuration = Join-Path $PSScriptRoot 'nginx-windows.conf'
if (-not [IO.File]::Exists((Join-Path $nginx 'nginx.exe')) -or -not [IO.File]::Exists($configuration)) {
    throw 'Install the Windows demo bundle before preparing HTTPS.'
}

[void][IO.Directory]::CreateDirectory($parent)
$stage = Join-Path $parent ('.demo-https-' + [Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($stage)
try {
    foreach ($item in (Get-ChildItem -LiteralPath $nginx -Force)) {
        if ($item.Name -notin @('leaf.pem', 'leaf-key.pem')) {
            Copy-Item -LiteralPath $item.FullName -Destination $stage -Recurse -Force
        }
    }
    [IO.File]::Copy($configuration, (Join-Path $stage 'nginx-windows.conf'))
    [void][IO.Directory]::CreateDirectory((Join-Path $stage 'logs'))
    [IO.Directory]::Move($stage, $target)
} finally {
    if ([IO.Directory]::Exists($stage)) {
        [IO.Directory]::Delete($stage, $true)
    }
}

Write-Host "Prepared HTTPS in $target"
Write-Host 'Place leaf.pem and leaf-key.pem in that directory before starting nginx.'
