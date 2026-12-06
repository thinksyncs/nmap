param([ValidateSet('normal','active','nepenthes','restored')][string]$Phase)
$ErrorActionPreference = 'Stop'
$lane = $env:LANE
$distro = "checks-$env:GITHUB_RUN_ID"
switch ($lane) {
    web { $ports = @(38980,39443); $user = 'nobody'; $helper = @('/usr/bin/python3','-I','-B','/tmp/split/input/inventory_web.py') }
    ssh { $ports = @(38222); $user = 'nobody'; $helper = @('/tmp/split/venv/bin/python','-I','-B','/tmp/split/input/inventory_ssh.py') }
    ftp { $ports = @(38221); $user = 'root'; $helper = @('/bin/bash','/tmp/split/input/inventory_ftp.sh') }
    default { throw "Unknown fixture lane '$lane'." }
}
$phases = if ($lane -eq 'ftp') { @('normal','active','nepenthes','restored') } else { @('normal','active','restored') }
if ($Phase) {
    if ($Phase -notin $phases) { throw "Phase '$Phase' is not valid for '$lane'." }
    $phases = @($Phase)
}
if ($env:GITHUB_RUN_ID -notmatch '^\d+$' -or $env:GUEST_INPUT -notmatch '^(/mnt/[a-z]/.+)/wsl-inputs/?$') {
    throw 'Expected an imported checks-RUN_ID distro and GUEST_INPUT in RUNNER_TEMP/wsl-inputs.'
}
$linuxRoot = $env:GUEST_INPUT.TrimEnd('/') -replace '/wsl-inputs$',''
$winRoot = Join-Path $env:RUNNER_TEMP "observer-results/$lane"
New-Item -Force -ItemType Directory $winRoot | Out-Null
# Without this, Nmap prepends the operator's NMAP_ARGS to its real argument list.
$env:NMAP_ARGS = $null
$env:NMAPDIR = $null

function Send-Notice([string]$title, [string]$value) {
    $escaped = $value.Replace('%','%25').Replace("`r",'%0D').Replace("`n",'%0A')
    Write-Host "::notice title=${title}::$escaped"
}
function Start-RecordedProcess([string]$exe, [string[]]$arguments, [string]$prefix) {
    # Start-Process joins ArgumentList into a native command line on Windows.
    # WSL 1 on Server 2022 parses switches in its raw command line. Leave
    # switches bare and quote only paths that need enclosing double quotes.
    $quoted = foreach ($arg in $arguments) {
        if ($arg.Contains('"') -or $arg.EndsWith('\')) { throw 'Unexpected quote or trailing backslash in process argument.' }
        if ($arg -match '\s' -or $arg.Length -eq 0) { '"' + $arg + '"' } else { $arg }
    }
    Start-Process -FilePath $exe -ArgumentList ($quoted -join ' ') -NoNewWindow -PassThru `
        -RedirectStandardOutput "$prefix.stdout.txt" -RedirectStandardError "$prefix.stderr.txt"
}
function Stop-OwnedProcess($process) {
    if ($process -and -not $process.HasExited) {
        try { $process.Kill($true); [void]$process.WaitForExit(5000) }
        catch { Write-Host "Could not stop test process $($process.Id): $($_.Exception.Message)" }
    }
}

function Invoke-InventoryPhase([string]$name) {
    $dir = Join-Path $winRoot $name
    # A new directory prevents old markers and old XML from satisfying this run.
    New-Item -ItemType Directory $dir | Out-Null
    $guestDir = "$linuxRoot/observer-results/$lane/$name"
    $guest = $null
    $scanner = $null
    $issues = [Collections.Generic.List[string]]::new()
    $rows = [Collections.Generic.List[object]]::new()
    $observed = $false
    $guestExit = $null
    $scanExit = $null
    Write-Host "Starting $lane/$name in $distro; Windows observer endpoint 127.0.0.1:$($ports -join ',')"
    try {
        $argsGuest = @('-d',$distro,'-u',$user,'-e') + $helper + @($name,$guestDir)
        $guest = Start-RecordedProcess 'wsl.exe' $argsGuest (Join-Path $dir 'guest')
        $deadline = [DateTime]::UtcNow.AddSeconds(45)
        $ready = Join-Path $dir 'ready'
        while (-not (Test-Path -LiteralPath $ready -PathType Leaf)) {
            if ($guest.HasExited) { throw "Guest exited $($guest.ExitCode) before announcing readiness." }
            if ([DateTime]::UtcNow -ge $deadline) { throw 'Timed out waiting for guest readiness.' }
            Start-Sleep -Milliseconds 250
        }
        Write-Host "Guest ready for $lane/$name (wsl.exe PID $($guest.Id))."
        if (-not $env:TEST_NMAP -or -not $env:TEST_NMAP_DATADIR) {
            throw "Native observer unavailable. $env:TEST_NMAP_REASON"
        }
        $xml = Join-Path $dir 'scan.xml'
        $argsScan = @('--datadir',$env:TEST_NMAP_DATADIR,'--unprivileged','-sT','-Pn','-n','-sV',
            '--version-intensity','7','--host-timeout','90s','-p',($ports -join ','),'-oX',$xml,'127.0.0.1')
        $scanner = Start-RecordedProcess $env:TEST_NMAP $argsScan (Join-Path $dir 'nmap')
        if (-not $scanner.WaitForExit(110000)) { throw 'Nmap exceeded the 110-second process limit.' }
        $scanExit = $scanner.ExitCode
        if ($scanExit -ne 0) { throw "Nmap exited $scanExit." }
        $settings = [Xml.XmlReaderSettings]::new()
        $settings.DtdProcessing = [Xml.DtdProcessing]::Ignore
        $settings.XmlResolver = $null
        $reader = [Xml.XmlReader]::Create($xml,$settings)
        try {
            $doc = [Xml.XmlDocument]::new()
            $doc.XmlResolver = $null
            $doc.Load($reader)
        } finally { $reader.Dispose() }
        $finished = $doc.SelectSingleNode('/nmaprun/runstats/finished[@exit="success"]')
        $peer = $doc.SelectSingleNode('/nmaprun/host[status/@state="up" and address[@addrtype="ipv4" and @addr="127.0.0.1"]]')
        if (-not $finished -or -not $peer -or $doc.SelectNodes('/nmaprun/host').Count -ne 1) {
            throw 'Scan XML lacks one completed, up loopback host.'
        }
        $nodes = $peer.SelectNodes('ports/port')
        if ($nodes.Count -ne $ports.Count) { throw "Scan returned $($nodes.Count) of $($ports.Count) expected ports." }
        foreach ($port in $ports) {
            $node = $peer.SelectSingleNode("ports/port[@protocol='tcp' and @portid='$port']")
            if (-not $node) { throw "Missing TCP port $port in XML." }
            $stateNode = $node.SelectSingleNode('state')
            $service = $node.SelectSingleNode('service')
            $row = [ordered]@{lane=$lane; phase=$name; port=$port; state=''; name=''; tunnel=''; product=''; version=''; extrainfo=''; method=''; conf=''}
            if ($stateNode) { $row.state = $stateNode.GetAttribute('state') }
            foreach ($key in @('name','tunnel','product','version','extrainfo','method','conf')) {
                if ($service) { $row[$key] = $service.GetAttribute($key) }
            }
            $rows.Add($row)
            Send-Notice "Windows Nmap $lane $name $port" (ConvertTo-Json -Compress -InputObject $row)
            if ($row.state -ne 'open') { $issues.Add("TCP $port was '$($row.state)'.") }
        }
        $observed = $true
    } catch {
        $issues.Add($_.Exception.Message)
    } finally {
        try {
            # Release the helper even if Nmap is missing or produced incomplete XML.
            [IO.File]::WriteAllText((Join-Path $dir 'done'),"done`n")
        } catch { $issues.Add("Unable to signal guest: $($_.Exception.Message)") }
        Stop-OwnedProcess $scanner
        if ($guest) {
            if ($guest.WaitForExit(30000)) {
                $guestExit = $guest.ExitCode
                if ($guestExit -ne 0) { $issues.Add("Guest postcheck exited $guestExit.") }
            } else {
                $issues.Add('Guest postcheck exceeded 30 seconds.')
                Stop-OwnedProcess $guest
            }
        }
    }
    $passed = ($issues.Count -eq 0 -and $observed -and $guestExit -eq 0)
    $report = [ordered]@{lane=$lane; phase=$name; passed=$passed; observed=$observed; nmap_exit=$scanExit;
        guest_exit=$guestExit; observer_version=$env:TEST_NMAP_VERSION; probes_sha256=$env:TEST_NMAP_PROBES_SHA256;
        rows=$rows.ToArray(); errors=$issues.ToArray()}
    $xmlFile = Join-Path $dir 'scan.xml'
    if (Test-Path -LiteralPath $xmlFile -PathType Leaf) {
        $report.xml_sha256 = (Get-FileHash -LiteralPath $xmlFile -Algorithm SHA256).Hash.ToLowerInvariant()
    }
    [IO.File]::WriteAllText((Join-Path $dir 'inventory.json'),(ConvertTo-Json -Depth 5 -InputObject $report))
    $summary = [ordered]@{guest_exit=$guestExit; nmap_exit=$scanExit; observed=$observed; passed=$passed; errors=$issues.ToArray()}
    $summary.xml_sha256 = $report.xml_sha256
    if (-not $passed) {
        foreach ($log in 'guest.stderr.txt','nmap.stderr.txt') {
            $logPath = Join-Path $dir $log
            if (Test-Path -LiteralPath $logPath -PathType Leaf) {
                $detail = (Get-Content -LiteralPath $logPath -Tail 6) -join ' / '
                if ($detail) { Send-Notice "$lane $name $log" $detail }
            }
        }
    }
    Send-Notice "Windows inventory postcheck $lane $name" (ConvertTo-Json -Compress -InputObject $summary)
    if (-not $passed) { throw "$lane/$name incomplete. $($issues -join ' ')" }
}
$failures = [Collections.Generic.List[string]]::new()
foreach ($name in $phases) {
    try { Invoke-InventoryPhase $name } catch { $failures.Add($_.Exception.Message); Write-Host $_.Exception.Message }
}
if ($failures.Count) { throw ($failures -join ' / ') }
