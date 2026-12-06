$ErrorActionPreference = 'Stop'
if (-not $IsWindows) { throw 'ftp.ps1 requires native Windows PowerShell 7.' }
$python = (Get-Command python.exe -ErrorAction Stop).Source
& $python -I -B (Join-Path $PSScriptRoot 'ftp_windows.py')
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
