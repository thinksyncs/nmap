$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$gitBash = Join-Path $env:ProgramFiles 'Git/bin/bash.exe'
if (!(Test-Path $gitBash)) {throw 'Git Bash executable missing'}
$env:HOME = Join-Path $env:RUNNER_TEMP 'demo-installer-test-home'
New-Item -ItemType Directory -Force $env:HOME | Out-Null
Push-Location $env:QA_RELEASE
try {
    $log = Join-Path $env:RUNNER_TEMP 'released-installer.log'
    & $gitBash --noprofile --norc ./install.sh --with-ssh ./fresh-install > $log 2>&1
    $installerExit = $LASTEXITCODE
    $diag = @(Get-Content -LiteralPath $log | Where-Object { $_ -match 'error|fatal|not found|not recognized|no such' } | Select-Object -First 3)
    if (!$diag.Count) { $diag = @(Get-Content -LiteralPath $log -Tail 3) }
    $detail = ($diag -join ' / ') -replace '%','%25'
    Write-Host "::notice title=Published install.sh on Windows::Git Bash; exit=$installerExit; $detail"
    Write-Host "::notice title=Python OS flags::$(& python -c "import os; print('O_NOFOLLOW: ' + str(hasattr(os, 'O_NOFOLLOW')) + ', O_NONBLOCK: ' + str(hasattr(os, 'O_NONBLOCK')))")"
    $wslCmd = Get-Command wsl.exe -ErrorAction SilentlyContinue
    Write-Host "::notice title=WSL command availability::wsl.exe present=$([bool]$wslCmd)"
} finally {
    Pop-Location
}
exit 0
