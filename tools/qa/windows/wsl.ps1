# PowerShell 7 on a disposable Windows Server GitHub-hosted runner.
$ErrorActionPreference = 'Stop'
function Notice([string]$Title, [string]$Message) {
    $text = $Message.Replace('%','%25').Replace("`r",'').Replace("`n",'%0A')
    Write-Host ('::notice title={0}::{1}' -f $Title,$text)
}
function Decode-Wsl([byte[]]$Bytes) {
    if (-not $Bytes.Length) { return '' }
    # Inbox wsl.exe writes UTF-16LE (often without a BOM); Linux tools write UTF-8.
    $wide = $Bytes.Length -ge 2 -and $Bytes[0] -eq 255 -and $Bytes[1] -eq 254
    for ($i = 1; -not $wide -and $i -lt [Math]::Min(180, $Bytes.Length); $i+=2) {
        if ($Bytes[$i] -eq 0) { $wide = $true }
    }
    $enc = if ($wide) { [Text.Encoding]::Unicode } else { [Text.Encoding]::UTF8 }
    return $enc.GetString($Bytes).Trim([char]0xfeff,[char]0,[char]10,[char]13)
}
function Invoke-Wsl([string[]]$Parameters, [string]$StdinText = '', [int]$Seconds = 60) {
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $script:exe
    $start.UseShellExecute = $false
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardInputEncoding = [Text.UTF8Encoding]::new($false)
    foreach ($item in $Parameters) { $start.ArgumentList.Add($item) }
    $p = [Diagnostics.Process]::Start($start)
    $stdout = [IO.MemoryStream]::new()
    $stderr = [IO.MemoryStream]::new()
    try {
        $read1 = $p.StandardOutput.BaseStream.CopyToAsync($stdout)
        $read2 = $p.StandardError.BaseStream.CopyToAsync($stderr)
        if ($StdinText) { $p.StandardInput.Write($StdinText) }
        $p.StandardInput.Close()
        if (!$p.WaitForExit($Seconds * 1000)) {
            $p.Kill($true); $p.WaitForExit(); throw "wsl.exe timed out after $Seconds seconds"
        }
        [Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($read1,$read2))
        return [pscustomobject]@{ Exit=$p.ExitCode; Out=(Decode-Wsl $stdout.ToArray()); Err=(Decode-Wsl $stderr.ToArray()) }
    } finally { $p.Dispose(); $stdout.Dispose(); $stderr.Dispose() }
}
function Describe-Wsl($Result) {
    $message = ("exit=$($Result.Exit) " + $Result.Out + ' ' + $Result.Err).Trim()
    return $message.Substring(0,[Math]::Min(1000, $message.Length))
}
function Read-Feature([string]$Name) {
    try {
        $f = Get-CimInstance Win32_OptionalFeature -Filter "Name='$Name'"
        if (!$f) { return 'absent' }
        return @{1='enabled';2='disabled';3='absent';4='unknown'}[[int]$f.InstallState]
    } catch { return 'unknown' }
}
function Get-Verified([string]$URL,[string]$Path,[string]$Sha) {
    Invoke-WebRequest -Uri $URL -OutFile $Path -MaximumRetryCount 2 -TimeoutSec 120
    if ((Get-FileHash -Algorithm SHA256 $Path).Hash -ne $Sha) { throw "Digest mismatch for $URL" }
}
$os = Get-CimInstance Win32_OperatingSystem
$registry = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
Notice 'Windows host' "$($os.Caption); version=$($os.Version); build=$($os.BuildNumber).$($registry.UBR); arch=$($os.OSArchitecture); image=$env:ImageOS/$env:ImageVersion"
$wslFeature = Read-Feature 'Microsoft-Windows-Subsystem-Linux'
$vmFeature = Read-Feature 'VirtualMachinePlatform'
Notice 'Windows optional features' "WSL=$wslFeature; VirtualMachinePlatform=$vmFeature"
$binary = Get-Command wsl.exe -CommandType Application -ErrorAction SilentlyContinue
if (!$binary) { Notice 'WSL FTP' 'UNAVAILABLE: wsl.exe is absent; the FTP test did not run'; throw 'No WSL executable' }
$script:exe = $binary.Source
foreach ($entry in @('version','status','list')) {
    $parms = if ($entry -eq 'list') { @('--list','--quiet') } else { @("--$entry") }
    $result = Invoke-Wsl -Parameters $parms
    Notice "WSL $entry before test" (Describe-Wsl $result)
}
$modes = @()
if ($wslFeature -notin 'disabled','absent') { $modes += 1 }
if ($vmFeature -notin 'disabled','absent') { $modes += 2 }
if (!$modes.Count) {
    Notice 'WSL FTP' 'UNAVAILABLE: required Windows optional components are disabled or absent; no distribution imported'
    throw 'WSL optional components unavailable'
}

$pin='ec950189098c1d0a80d59f267a31c94169a9edf9'
$upstream="https://raw.githubusercontent.com/thinksyncs/nmap/$pin/camouflage"
$rootPin='865e49bb5782df1fa4b4c4d8d474e3583b67bfda'
$layerSha='40748add9f4f6f944f334cbfc286590d6e93f60fb06f6ee7ffa1b894080ad861'
$jobID = [Guid]::NewGuid().ToString('N')
$scratch = Join-Path $env:RUNNER_TEMP "debian-ftp-$jobID"
$null=New-Item -ItemType Directory $scratch
$name = $null
$pendingImport = $null
try {
    $gzipPath = Join-Path $scratch 'rootfs.tar.gz'
    $tarPath = Join-Path $scratch 'rootfs.tar'
    Get-Verified "https://raw.githubusercontent.com/debuerreotype/docker-debian-artifacts/$rootPin/trixie/slim/oci/blobs/rootfs.tar.gz" $gzipPath $layerSha
    $source = [IO.File]::OpenRead($gzipPath)
    try {
        $gzip = [IO.Compression.GZipStream]::new($source, [IO.Compression.CompressionMode]::Decompress)
        try { $out=[IO.File]::Create($tarPath); try { $gzip.CopyTo($out) } finally { $out.Dispose() } }
        finally { $gzip.Dispose() }
    } finally { $source.Dispose() }
    $inputs = [ordered]@{
        'package.deb'=@("$upstream/downloads/service-camouflage_1.6.0_amd64.deb",'12bcdc4be26b0020ef7893826ab9221434086281e50f3abfcf3ce69987593164')
        'ftp-reload.sh'=@("$upstream/native/tests/ftp-reload.sh",'1fd607e8e5e75c5e8560e96d8d2da01a790a9c8640e04c66f140a375517f256e')
        'proftpd-fixture.sh'=@("$upstream/native/tests/proftpd-fixture.sh",'ef5070aeabab2704fe3030487915ce1afbe84bf7f06dd6b2bd42d759f6d6b195')
    }
    $bootstrap = "set -euo pipefail`numask 077`ncd /tmp`nmkdir qa-ftp`ncd qa-ftp`n"
    foreach ($file in $inputs.Keys) {
        $path = Join-Path $scratch $file
        Get-Verified $inputs[$file][0] $path $inputs[$file][1]
        $bytes = [Convert]::ToBase64String([IO.File]::ReadAllBytes($path))
        $bootstrap += "base64 -d > $file <<'PAYLOAD'`n$bytes`nPAYLOAD`n"
    }
    $bootstrap += @'
export DEBIAN_FRONTEND=noninteractive LC_ALL=C PATH=/usr/sbin:/usr/bin:/sbin:/bin
. /etc/os-release
test "$ID-$VERSION_ID-$(dpkg --print-architecture)" = debian-13-amd64
printf '#!/bin/sh\nexit 101\n' >/usr/sbin/policy-rc.d
chmod 755 /usr/sbin/policy-rc.d
apt-get -o Acquire::Retries=2 -o Acquire::http::Timeout=25 update >/tmp/ftp-apt.log 2>&1 || { tail -20 /tmp/ftp-apt.log >&2; exit 1; }
apt-get -y -o Acquire::Retries=2 --no-install-recommends install ./package.deb perl openssl >/tmp/ftp-install.log 2>&1 || { tail -30 /tmp/ftp-install.log >&2; exit 1; }
test "$(dpkg-query -W -f='${Status} ${Version}' service-camouflage)" = 'install ok installed 1.6.0'
chmod 755 /tmp/qa-ftp
chmod 644 ftp-reload.sh proftpd-fixture.sh
install -d -m700 -o nobody -g nogroup /tmp/qa-ftp/out
cd /tmp/qa-ftp
runuser -u nobody -- /bin/bash /tmp/qa-ftp/ftp-reload.sh /usr /tmp/qa-ftp/out/result > /tmp/ftp-test.log 2>&1 || { tail -25 /tmp/ftp-test.log >&2; exit 1; }
test "$(wc -l <out/result/observations.tsv)" -eq 5
printf 'Guest %s; %s; %s\n' "$PRETTY_NAME" "$(cat /proc/sys/kernel/osrelease)" "$(proftpd -v)"
cat out/result/observations.tsv
'@
    # All bytes go via stdin, not through a mounted Windows profile or pre-existing distribution.
    foreach ($mode in $modes) {
        $candidate = "qa-debian-ftp-$jobID-v$mode"
        $location = Join-Path $scratch "wsl$mode"
        $null=New-Item -ItemType Directory $location
        $pendingImport = $candidate
        $result = Invoke-Wsl -Parameters @('--import',$candidate,$location,$tarPath,'--version',"$mode") -Seconds 200
        Notice "Debian WSL $mode import" (Describe-Wsl $result)
        if ($result.Exit -eq 0) { $name=$candidate; break }
        $registered = Invoke-Wsl -Parameters @('--list','--quiet')
        if (($registered.Out -split '\r?\n') -contains $candidate) {
            $partial = Invoke-Wsl -Parameters @('--unregister',$candidate) -Seconds 90
            if ($partial.Exit -ne 0) { $name=$candidate; throw 'Partially imported distribution could not be removed' }
        }
        $pendingImport = $null
    }
    if (!$name) { Notice 'WSL FTP' 'NOT RUN: available import modes failed; see real import diagnostics'; throw 'No temporary Debian guest could start' }
    $detail = Invoke-Wsl -Parameters @('--list','--verbose')
    Notice 'WSL registered test distribution' (Describe-Wsl $detail)
    $run = Invoke-Wsl -Parameters @('--distribution',$name,'--user','root','--exec','/bin/bash','-s') -StdinText (($bootstrap -replace "`r`n","`n")+"`n") -Seconds 680
    if ($run.Exit -ne 0) { Notice 'WSL FTP' ('FAILED after import: '+(Describe-Wsl $run)); throw 'Debian guest package or application check failed' }
    $lines = @($run.Out -split '\r?\n')
    $phases=@('normal','active','nepenthes','restored')
    $idx = 0
    foreach ($line in $lines) {
        if ($line.StartsWith('Guest ')) { Notice 'Debian WSL environment' "WSL=$mode; $line" }
        if ($line -notmatch '^(normal|active|nepenthes|restored)\t') { continue }
        $cells=$line -split "`t"
        if ($idx -ge 4 -or $cells.Count -ne 10 -or $cells[0] -ne $phases[$idx] -or $cells[6] -ne '530' -or $cells[8] -notmatch '^[0-9a-f]{64}$') { throw "Malformed FTP observation: $line" }
        Notice "WSL FTP $($cells[0])" "WSL=$mode; port=$($cells[1]); greeting=$($cells[5]); rejected=$($cells[6]); binary bytes=$($cells[7]); SHA256=$($cells[8]); held client port=$($cells[9])"
        $idx++
    }
    if ($idx -ne 4) { throw 'Missing guest FTP observations' }
    Notice 'WSL FTP' "PASS: Debian 13 amd64 service-camouflage 1.6.0 in WSL $mode; all four authenticated transfer phases passed"
    $demo = Join-Path $PSScriptRoot 'wsl_demo.sh'
    $sshProbe = Join-Path $PSScriptRoot 'ssh_probe.py'
    if (!(Test-Path -LiteralPath $demo -PathType Leaf) -or !(Test-Path -LiteralPath $sshProbe -PathType Leaf)) {
        Notice 'WSL ZIP HTTP and SSH' 'NOT RUN: the ZIP test companions were not included'
    } else {
        # A separate measurement. Its failure cannot discard the proven FTP observations.
        try {
            $zipBase='https://raw.githubusercontent.com/thinksyncs/nmap/d56847387682fdf250f397caf9f34843cf462ae6/camouflage/downloads'
            $archive=Join-Path $scratch 'basehttp-demo.zip'
            $installer=Join-Path $scratch 'install.sh'
            Get-Verified "$zipBase/basehttp-demo.zip" $archive '0f41793cae7cfe59e945eca0320905fc58b706fe3eb070661cfd8a0966ec65fb'
            Get-Verified "$zipBase/install.sh" $installer 'ac48154834b6539838b97ec827fba240a80745d30f4306acebbe8794834ba6a7'
            $guestText="set -euo pipefail`numask 077`nmkdir -m 755 /tmp/qa-demo`ncd /tmp/qa-demo`n"
            foreach ($inputFile in @($demo,$sshProbe,$archive,$installer)) {
                $leaf=[IO.Path]::GetFileName($inputFile)
                $bytes=[Convert]::ToBase64String([IO.File]::ReadAllBytes($inputFile))
                $guestText += "base64 -d > $leaf <<'PAYLOAD'`n$bytes`nPAYLOAD`nchmod 644 $leaf`n"
            }
            $guestText += @'
export DEBIAN_FRONTEND=noninteractive LC_ALL=C PATH=/usr/sbin:/usr/bin:/sbin:/bin
apt-get -y -o Acquire::Retries=2 --no-install-recommends install python3 python3-venv gcc make libc6-dev unzip curl ca-certificates >/tmp/zip-install.log 2>&1 || { tail -20 /tmp/zip-install.log >&2; exit 1; }
install -d -m700 -o nobody -g nogroup /tmp/qa-demo-results
runuser -u nobody -- /bin/bash /tmp/qa-demo/wsl_demo.sh /tmp/qa-demo/basehttp-demo.zip /tmp/qa-demo/install.sh /tmp/qa-demo-results/public >/tmp/zip-run.log 2>&1 || { tail -25 /tmp/zip-run.log >&2; exit 1; }
cat /tmp/qa-demo-results/public/summary.json
'@
            $web = Invoke-Wsl -Parameters @('--distribution',$name,'--user','root','--exec','/bin/bash','-s') -StdinText (($guestText -replace "`r`n","`n")+"`n") -Seconds 540
            if ($web.Exit -ne 0) { throw ("Guest ZIP check exit=$($web.Exit): "+($web.Err + ' ' + $web.Out).Trim()) }
            $report=$web.Out.Trim() | ConvertFrom-Json -ErrorAction Stop
            Notice 'WSL ZIP HTTP and SSH' ("WSL=$mode; "+($report|ConvertTo-Json -Compress -Depth 8))
        } catch {
            Notice 'WSL ZIP HTTP and SSH' ('FAILED independently after FTP passed: '+$_.Exception.Message)
        }
    }
} catch {
    Notice 'WSL verification failure' ("line $($_.InvocationInfo.ScriptLineNumber): "+$_.Exception.Message)
    throw
} finally {
    if (!$name -and $pendingImport) {
        $observed = Invoke-Wsl -Parameters @('--list','--quiet')
        if (($observed.Out -split '\r?\n') -contains $pendingImport) { $name = $pendingImport }
    }
    if ($name) {
        $removed=Invoke-Wsl -Parameters @('--unregister',$name) -Seconds 90
        if ($removed.Exit -ne 0) { throw "Unregister failed: $(Describe-Wsl $removed)" }
        Notice 'WSL cleanup' 'Unique temporary test distribution unregistered'
    }
    Remove-Item -LiteralPath $scratch -Recurse -Force
}
