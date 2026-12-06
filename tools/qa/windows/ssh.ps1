param([string]$OutputDirectory)
$ErrorActionPreference = "Stop"
if (-not $OutputDirectory) {
    $root = if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { [IO.Path]::GetTempPath() }
    $OutputDirectory = Join-Path $root 'windows-ssh'
}
$null = New-Item -Force -ItemType Directory -Path $OutputDirectory
$report = Join-Path $OutputDirectory 'summary.json'
if (Test-Path -LiteralPath $report) { throw "A summary already exists in the output directory" }
$temporary = Join-Path ([IO.Path]::GetTempPath()) ('win-demo-ssh-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $temporary
$rc = 1
$stage = 'prerequisites'
try {
    if ([Environment]::OSVersion.Platform -ne 'Win32NT') { throw "Native Windows is required" }
    $demo = (Resolve-Path -LiteralPath $env:DEMO).Path
    $release = Join-Path $demo 'camouflage'
    $requirements = Join-Path $release 'requirements-ssh.txt'
    if ((Get-FileHash -Algorithm SHA256 -LiteralPath $requirements).Hash -ne 'FCD77B280BEF1C920C04E64F306F03FCF3728A9C56601F1A555C70ECE8828E63') {
        throw "SSH requirements differ from the public ZIP"
    }
    $stage = 'install dependencies'
    $env:PYTHONNOUSERSITE = '1'
    $env:PYTHONDONTWRITEBYTECODE = '1'
    $env:PIP_CONFIG_FILE = 'nul'
    $env:PIP_CACHE_DIR = Join-Path $temporary 'pip-cache'
    $env:NETRC = Join-Path $temporary 'netrc.empty'
    [IO.File]::WriteAllText($env:NETRC, '')
    foreach ($name in 'PYTHONPATH','PYTHONHOME','PIP_EXTRA_INDEX_URL','PIP_FIND_LINKS','PIP_TARGET','PIP_USER','PIP_TRUSTED_HOST','SSH_AUTH_SOCK','SSH_AGENT_PID','SSH_ASKPASS','SSLKEYLOGFILE','NMAP_ARGS','NMAPDIR') {
        Remove-Item "Env:$name" -ErrorAction SilentlyContinue
    }
    $venv = Join-Path $temporary 'venv'
    & python -I -m venv $venv
    if ($LASTEXITCODE -ne 0) { throw 'Creating a Python venv failed' }
    $python = Join-Path $venv 'Scripts\python.exe'
    & $python -I -m pip --disable-pip-version-check --no-input --keyring-provider disabled install --only-binary :all: --index-url https://pypi.org/simple -r $requirements
    if ($LASTEXITCODE -ne 0) { throw 'Installing the released SSH requirements failed' }
    $stage = 'loopback SSH tests'
    & $python -I -B (Join-Path $PSScriptRoot 'ssh_probe.py') $demo $OutputDirectory
    $rc = $LASTEXITCODE
    if (-not (Test-Path -LiteralPath $report)) { throw 'The probe did not produce a summary' }
} catch {
    $detail = $_.Exception.Message
    if (-not (Test-Path -LiteralPath $report)) {
        [ordered]@{outcome='error'; stage=$stage; error=$detail} | ConvertTo-Json | Set-Content -LiteralPath $report -Encoding utf8
    }
    $escaped = $detail.Replace('%','%25').Replace("`r",'%0D').Replace("`n",'%0A')
    Write-Output "::notice title=Windows SSH setup::$stage - $escaped"
    $rc = 1
} finally {
    Remove-Item -LiteralPath $temporary -Recurse -Force
}
exit $rc
