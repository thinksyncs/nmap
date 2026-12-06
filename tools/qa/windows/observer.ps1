# Dot-source in a Windows runner. The caller owns the loopback application and scan.
# A missing observer leaves application checks available. No package installer is run.
& {
    $ErrorActionPreference = 'Stop'
    $requestedExe = $env:TEST_NMAP
    $requestedData = $env:TEST_NMAP_DATADIR
    $env:TEST_NMAP = $null
    $env:TEST_NMAP_DATADIR = $null
    $env:TEST_NMAP_REASON = $null
    $env:TEST_NMAP_PROBES_SHA256 = $null
    $env:TEST_NMAP_VERSION = $null
    $env:NMAP_ARGS = $null
    $env:NMAPDIR = $null

    function Use-TestNmap([string] $exe, [string] $data, [string] $source) {
        if (-not $exe -or -not (Test-Path -LiteralPath $exe -PathType Leaf)) { return $false }
        try {
            $exe = (Resolve-Path -LiteralPath $exe).Path
            if (-not $data) { $data = Split-Path -Parent $exe }
            $data = (Resolve-Path -LiteralPath $data).Path
            foreach ($file in @('nmap-service-probes','nmap-services','nse_main.lua','scripts/script.db','nselib/shortport.lua')) {
                if (-not (Test-Path -LiteralPath (Join-Path $data $file) -PathType Leaf)) { return $false }
            }
            $versionText = (& $exe --unprivileged --version 2>&1 | Out-String)
            if ($LASTEXITCODE -ne 0 -or $versionText -notmatch '(?m)^Nmap version ([^\s]+)') { return $false }
            $version = $Matches[1]
            $probes = (Get-FileHash -LiteralPath (Join-Path $data 'nmap-service-probes') -Algorithm SHA256).Hash.ToLowerInvariant()
            $index = (Get-FileHash -LiteralPath (Join-Path $data 'scripts/script.db') -Algorithm SHA256).Hash.ToLowerInvariant()
            $exeHash = (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash.ToLowerInvariant()
            $env:TEST_NMAP = $exe
            $env:TEST_NMAP_DATADIR = $data
            $env:TEST_NMAP_VERSION = $version
            $env:TEST_NMAP_PROBES_SHA256 = $probes
            Write-Host "Nmap $version ($source), executable=$exe, datadir=$data"
            Write-Host "SHA256 nmap.exe=$exeHash nmap-service-probes=$probes script.db=$index"
            return $true
        } catch {
            Write-Host "Could not use $exe ($($_.Exception.Message))"
            return $false
        }
    }

    try {
        if (Use-TestNmap $requestedExe $requestedData 'existing explicit executable') { return }
        $installed = Get-Command nmap.exe -CommandType Application -ErrorAction SilentlyContinue
        if ($installed -and (Use-TestNmap $installed.Source $null 'runner PATH')) { return }
        foreach ($base in @(${env:ProgramFiles(x86)}, $env:ProgramFiles)) {
            if ($base -and (Use-TestNmap (Join-Path $base 'Nmap/nmap.exe') $null 'installed')) { return }
        }

        $seven = Get-Command 7z.exe -CommandType Application -ErrorAction SilentlyContinue
        $sevenPath = if ($seven) { $seven.Source } else { Join-Path $env:ProgramFiles '7-Zip/7z.exe' }
        if (-not (Test-Path -LiteralPath $sevenPath -PathType Leaf)) { throw '7-Zip missing, cannot unpack the official NSIS executable.' }
        $temp = if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { [IO.Path]::GetTempPath() }
        $work = Join-Path $temp ('stock-nmap-' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $work | Out-Null
        $payload = Join-Path $work 'nmap-7.993-setup.exe'
        $url = 'https://nmap.org/dist/nmap-7.993-setup.exe'
        # https://github.com/chocolatey-community/chocolatey-packages/blob/9740bc7e0f66fe0e1f56b77af04063895e187799/automatic/nmap/legal/VERIFICATION.txt
        $expected = '22e5928d1738a1b94ffd3643014f52cb87d467dbec4cff9e5f721fe0b3782f1b'
        try {
            Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $payload -TimeoutSec 120
        } catch {
            # Retrieve only the exact installer member; never execute Chocolatey scripts.
            $pkg = Join-Path $work 'nmap.nupkg'
            Invoke-WebRequest -UseBasicParsing -Uri 'https://community.chocolatey.org/api/v2/package/nmap/7.993' -OutFile $pkg -TimeoutSec 120
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $archive = [IO.Compression.ZipFile]::OpenRead($pkg)
            try {
                $entry = $archive.GetEntry('tools/nmap-7.993-setup.exe')
                if (-not $entry -or $entry.Length -ge 100MB) { throw 'Unexpected Chocolatey installer member.' }
                [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $payload, $true)
            } finally { $archive.Dispose() }
        }
        $actual = (Get-FileHash -LiteralPath $payload -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actual -ne $expected) { throw "Nmap installer digest mismatch: $actual" }
        Write-Host "Verified nmap-7.993-setup.exe SHA256 $actual"
        $unpack = Join-Path $work 'unpacked'
        & $sevenPath x -y "-o$unpack" $payload | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "7-Zip extraction exited $LASTEXITCODE." }
        $executables = Get-ChildItem -LiteralPath $unpack -Filter nmap.exe -File -Recurse
        foreach ($file in $executables) {
            if (Use-TestNmap $file.FullName $file.DirectoryName 'verified official installer, files only') { return }
        }
        throw 'No runnable nmap.exe beside complete stock data after extraction.'
    } catch {
        $env:TEST_NMAP_REASON = $_.Exception.Message
        Write-Warning "Native Nmap observer unavailable: $env:TEST_NMAP_REASON"
    }
}
