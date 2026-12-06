param(
    [Parameter(Mandatory)]
    [string] $OutputDirectory,
    [Parameter(Mandatory)]
    [string] $FtpPayload
)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
$assets = Join-Path $repo 'camouflage/downloads'
$output = New-Item -Force -ItemType Directory $OutputDirectory
$work = Join-Path ([IO.Path]::GetTempPath()) ("lua-demo-" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $work | Out-Null

try {
    $original = Join-Path $assets 'basehttp-demo.zip'
    $expected = '0f41793cae7cfe59e945eca0320905fc58b706fe3eb070661cfd8a0966ec65fb'
    if ((Get-FileHash -LiteralPath $original -Algorithm SHA256).Hash -ne $expected) {
        throw 'The original demo ZIP does not match the checked Lua source digest.'
    }
    Expand-Archive -LiteralPath $original -DestinationPath $work
    $root = Join-Path $work 'basehttp-demo'
    $runtime = Join-Path $root 'liblua'
    $files = @(
        'reference_app.py', 'adapter.py', 'ssh_service.py', 'windows_sample.py',
        'requirements-ssh.txt', 'LICENSE',
        'lua/decide.lua', 'lua/dionaea_sip.lua',
        'tests/test_profile.lua', 'tests/test_ssh_service.py'
    )
    foreach ($file in $files) {
        Copy-Item -LiteralPath (Join-Path $repo "camouflage/$file") -Destination (Join-Path $root "camouflage/$file")
    }
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'check_demo.py') -Destination (Join-Path $root 'camouflage/tests/check_windows_demo.py')
    Copy-Item -LiteralPath (Join-Path $assets 'README-windows.md') -Destination (Join-Path $root 'README.md')
    Copy-Item -LiteralPath (Join-Path $assets 'README-windows-ja.md') -Destination (Join-Path $root 'README-ja.md')
    Copy-Item -LiteralPath (Join-Path $assets 'nginx-windows.conf') -Destination $root
    Copy-Item -LiteralPath (Join-Path $assets 'prepare-https.ps1') -Destination $root

    $nginx = Join-Path $work 'nginx.zip'
    $nginxDigest = 'f1ce5ab677b51bff3f40be1a696b7aa8c959897d8148ed824faee8f0a3a3a22a'
    $nginxUrl = 'https://github.com/nginx/nginx/releases/download/release-1.31.10/nginx-1.31.10.zip'
    & curl.exe -qfsSL --retry 2 --max-time 60 $nginxUrl -o $nginx
    if ($LASTEXITCODE -ne 0 -or (Get-FileHash -LiteralPath $nginx -Algorithm SHA256).Hash -ne $nginxDigest) {
        throw 'The official Windows Nginx archive could not be verified.'
    }
    Expand-Archive -LiteralPath $nginx -DestinationPath $work
    $nginxFiles = Join-Path $work 'nginx-1.31.10'
    if (!(Test-Path -LiteralPath (Join-Path $nginxFiles 'nginx.exe') -PathType Leaf) -or
        !(Test-Path -LiteralPath (Join-Path $nginxFiles 'docs/LICENSE') -PathType Leaf)) {
        throw 'The Windows Nginx distribution is incomplete.'
    }
    Move-Item -LiteralPath $nginxFiles -Destination (Join-Path $root 'nginx')

    $ftp = (Resolve-Path -LiteralPath $FtpPayload).Path
    if (!(Test-Path -LiteralPath (Join-Path $ftp 'bin/proftpd.exe') -PathType Leaf)) {
        throw 'The Cygwin ProFTPD payload has not been built.'
    }
    Copy-Item -LiteralPath $ftp -Recurse -Destination (Join-Path $root 'ftp-demo')

    foreach ($name in 'lua_windows.c','lua_windows.manifest') {
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination $runtime
    }

    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
    $studio = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if ($LASTEXITCODE -ne 0 -or -not $studio) {
        throw 'Visual Studio C++ x64 tools are required to build the Windows ZIP.'
    }
    $vcvars = Join-Path $studio 'VC\Auxiliary\Build\vcvars64.bat'
    Push-Location -LiteralPath $runtime
    try {
        $sources = @(Get-ChildItem -File -Filter '*.c' | Where-Object { $_.Name -notin 'lua.c','luac.c' })
        if ($sources.Name -notcontains 'lua_windows.c' -or $sources.Name -notcontains 'lapi.c') {
            throw 'Missing Lua C sources.'
        }
        $command = @(
            '@echo off',
            ('call "' + $vcvars + '" >nul'),
            'if errorlevel 1 exit /b 1',
            ('cl.exe /nologo /O2 /MT /D_CRT_SECURE_NO_WARNINGS /I. ' + ($sources.Name -join ' ') +
                ' /link /OUT:lua.exe /MANIFEST:EMBED /MANIFESTINPUT:lua_windows.manifest'),
            'exit /b %errorlevel%'
        )
        Set-Content -LiteralPath 'build-lua.cmd' -Value $command -Encoding ascii
        & cmd.exe /d /c build-lua.cmd
        if ($LASTEXITCODE -ne 0) { throw "Lua x64 build exited $LASTEXITCODE." }
        $version = (& '.\lua.exe' -E -v | Out-String).Trim()
        if ($LASTEXITCODE -ne 0 -or $version -notmatch '^Lua 5\.4\.9\b') { throw 'Unexpected Lua version.' }
        Write-Host "::notice title=Windows Lua::$version"
        Remove-Item -LiteralPath 'build-lua.cmd'
        Get-ChildItem -File -Filter '*.obj' | Remove-Item
    } finally {
        Pop-Location
    }

    $bundle = Join-Path $output.FullName 'basehttp-demo-windows-x64.zip'
    Compress-Archive -LiteralPath $root -DestinationPath $bundle
    $digest = (Get-FileHash -LiteralPath $bundle -Algorithm SHA256).Hash.ToLowerInvariant()
    $template = Get-Content -Raw -LiteralPath (Join-Path $assets 'install.ps1')
    if ([regex]::Matches($template, '__ARCHIVE_SHA256__').Count -ne 1) {
        throw 'The installer template must have exactly one archive digest placeholder.'
    }
    $installer = $template.Replace('__ARCHIVE_SHA256__', $digest)
    Set-Content -Encoding utf8BOM -LiteralPath (Join-Path $output.FullName 'install.ps1') -Value $installer
    foreach ($name in 'README-windows.md','README-windows-ja.md') {
        Copy-Item -LiteralPath (Join-Path $assets $name) -Destination $output.FullName
    }
    Write-Host "::notice title=Windows bundle::$digest  basehttp-demo-windows-x64.zip"
} finally {
    Remove-Item -LiteralPath $work -Force -Recurse
}
