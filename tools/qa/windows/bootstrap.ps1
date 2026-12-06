$ErrorActionPreference = 'Stop'
$qaRoot = Join-Path $env:RUNNER_TEMP 'published-windows-demo'
New-Item -ItemType Directory -Force $qaRoot | Out-Null
$revision = 'd56847387682fdf250f397caf9f34843cf462ae6'
$baseUrl = "https://raw.githubusercontent.com/thinksyncs/nmap/$revision/camouflage/downloads"
$checks = @{
    'install.sh' = 'ac48154834b6539838b97ec827fba240a80745d30f4306acebbe8794834ba6a7'
    'basehttp-demo.zip' = '0f41793cae7cfe59e945eca0320905fc58b706fe3eb070661cfd8a0966ec65fb'
}
foreach ($name in $checks.Keys) {
    $file = Join-Path $qaRoot $name
    Invoke-WebRequest "$baseUrl/$name" -OutFile $file -MaximumRetryCount 3
    if ((Get-FileHash -Algorithm SHA256 $file).Hash -ne $checks[$name]) { throw "Hash mismatch for $name" }
}
Expand-Archive -LiteralPath (Join-Path $qaRoot 'basehttp-demo.zip') -DestinationPath $qaRoot -Force
$env:DEMO = Join-Path $qaRoot 'basehttp-demo'
$env:QA_RELEASE = $qaRoot
if (!(Test-Path "$env:DEMO/camouflage/reference_app.py")) { throw 'Released ZIP layout differed' }
$winOS = Get-CimInstance Win32_OperatingSystem
Write-Host "::notice title=Windows release environment::$($winOS.Caption) $($winOS.Version) $($winOS.OSArchitecture); ZIP SHA-256 $($checks['basehttp-demo.zip']); $(& python --version)"
