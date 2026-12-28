# NetDiag v17.3 - Optional Site Devices CSV Config Support (Issue #8)
# Completely optional and zero-footprint by default: NetDiag runs 100% portably as a single file
# from Downloads, USB drives, or network shares without creating any files unless explicitly requested.
# Uses standard 3-column CSV (Name,Host,Port) in netdiag-site.csv and ONLY pre-populates verified,
# reachable local services (never assumed or non-existent IPs).

function Get-NetDiagDataDirectory {
    $progData = Join-Path $env:ProgramData "NetDiag"
    try {
        if (-not (Test-Path -Path $progData)) {
            New-Item -Path $progData -ItemType Directory -Force -ErrorAction Stop | Out-Null
        }
        $probe = Join-Path $progData ".write-test"
        Set-Content -Path $probe -Value "ok" -ErrorAction Stop
        Remove-Item -Path $probe -Force -ErrorAction SilentlyContinue
        return $progData
    } catch {
        $userData = Join-Path $env:APPDATA "NetDiag"
        if (-not (Test-Path -Path $userData)) {
            New-Item -Path $userData -ItemType Directory -Force -ErrorAction SilentlyContinue | Out-Null
        }
        return $userData
    }
}

function Get-NetDiagSiteConfigPath {
    param([string]$SearchRoot = $null)

    $candidates = New-Object System.Collections.ArrayList
    $fileName   = "netdiag-site.csv"

    if ($SearchRoot) {
        [void]$candidates.Add((Join-Path $SearchRoot $fileName))
        $parent = Split-Path -Path $SearchRoot -Parent
        if ($parent) {
            [void]$candidates.Add((Join-Path $parent $fileName))
        }
    }
    try {
        $procDir = Split-Path -Path ([System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName) -Parent
        if ($procDir) { [void]$candidates.Add((Join-Path $procDir $fileName)) }
    } catch { }
    [void]$candidates.Add((Join-Path (Get-Location).Path $fileName))
    [void]$candidates.Add((Join-Path (Join-Path $env:ProgramData "NetDiag") $fileName))
    [void]$candidates.Add((Join-Path (Join-Path $env:APPDATA "NetDiag") $fileName))

    foreach ($p in ($candidates | Select-Object -Unique)) {
        if ($p -and (Test-Path -Path $p)) {
            return $p
        }
    }
    # Do NOT touch or create any folders/files when no site CSV exists
    return $null
}

function Get-NetDiagDefaultSiteConfig {
    return [PSCustomObject]@{
        SiteName          = "Site Devices"
        CustomTargets     = @()
        ExternalScanPorts = @(21, 22, 25, 53, 80, 110, 143, 443, 445, 587, 993, 3389, 8080, 8443)
        VoipSipServer     = ""
        DhcpBaselinePath  = ""
    }
}

function Import-NetDiagSiteCsv {
    param([string]$CsvPath)

    $targets = New-Object System.Collections.ArrayList
    if (-not $CsvPath -or -not (Test-Path -Path $CsvPath)) {
        return $targets.ToArray()
    }

    # Filter out blank lines and optional '#' comment lines before Import-Csv
    $rawLines = @(Get-Content -Path $CsvPath -ErrorAction Stop | Where-Object {
        -not [string]::IsNullOrWhiteSpace($_) -and -not $_.TrimStart().StartsWith("#")
    })
    if ($rawLines.Count -eq 0) {
        return $targets.ToArray()
    }

    $rows = @($rawLines | ConvertFrom-Csv)
    foreach ($r in $rows) {
        $hostVal = ""
        if ($r.PSObject.Properties["Host"] -and $r.Host) {
            $hostVal = $r.Host.ToString().Trim()
        } elseif ($r.PSObject.Properties["IP"] -and $r.IP) {
            $hostVal = $r.IP.ToString().Trim()
        } elseif ($r.PSObject.Properties["Address"] -and $r.Address) {
            $hostVal = $r.Address.ToString().Trim()
        }
        if ([string]::IsNullOrWhiteSpace($hostVal)) { continue }

        $nameVal = $hostVal
        if ($r.PSObject.Properties["Name"] -and -not [string]::IsNullOrWhiteSpace("$($r.Name)")) {
            $nameVal = $r.Name.ToString().Trim()
        } elseif ($r.PSObject.Properties["Device"] -and -not [string]::IsNullOrWhiteSpace("$($r.Device)")) {
            $nameVal = $r.Device.ToString().Trim()
        }

        $portVal = 0
        if ($r.PSObject.Properties["Port"] -and -not [string]::IsNullOrWhiteSpace("$($r.Port)")) {
            $parsedPort = 0
            if ([int]::TryParse($r.Port.ToString().Trim(), [ref]$parsedPort) -and $parsedPort -ge 0 -and $parsedPort -le 65535) {
                $portVal = $parsedPort
            }
        }

        [void]$targets.Add([PSCustomObject]@{
            Name = $nameVal
            Host = $hostVal
            Port = $portVal
        })
    }

    return $targets.ToArray()
}

function Get-NetDiagSiteConfig {
    param([string]$ConfigPath = $null)

    $resolvedPath = if ($ConfigPath) { $ConfigPath } else { Get-NetDiagSiteConfigPath }
    $defaultCfg   = Get-NetDiagDefaultSiteConfig

    if (-not $resolvedPath -or -not (Test-Path -Path $resolvedPath)) {
        return [PSCustomObject]@{
            ConfigPath        = $resolvedPath
            Exists            = $false
            SiteName          = $defaultCfg.SiteName
            CustomTargets     = @()
            ExternalScanPorts = $defaultCfg.ExternalScanPorts
            VoipSipServer     = ""
            DhcpBaselinePath  = ""
            LoadError         = $null
        }
    }

    try {
        $targets  = @(Import-NetDiagSiteCsv -CsvPath $resolvedPath)
        $baseName = [System.IO.Path]::GetFileNameWithoutExtension($resolvedPath)
        $siteLbl  = if ($baseName -and $baseName -ne "netdiag-site") { $baseName } else { $defaultCfg.SiteName }

        return [PSCustomObject]@{
            ConfigPath        = $resolvedPath
            Exists            = $true
            SiteName          = $siteLbl
            CustomTargets     = $targets
            ExternalScanPorts = $defaultCfg.ExternalScanPorts
            VoipSipServer     = ""
            DhcpBaselinePath  = ""
            LoadError         = $null
        }
    } catch {
        return [PSCustomObject]@{
            ConfigPath        = $resolvedPath
            Exists            = $true
            SiteName          = $defaultCfg.SiteName
            CustomTargets     = @()
            ExternalScanPorts = $defaultCfg.ExternalScanPorts
            VoipSipServer     = ""
            DhcpBaselinePath  = ""
            LoadError         = $_.Exception.Message
        }
    }
}

function Get-DiscoveredSiteTargets {
    # Discovers local infrastructure candidates and probes them in parallel so ONLY verified,
    # currently responding services & open ports are pre-populated (never assumed/non-existent IPs).
    $candidates = New-Object System.Collections.ArrayList
    $seenHosts  = New-Object System.Collections.Generic.HashSet[string]

    # 1. Default Gateway(s) (Priority 1) - verify TCP 443 / 80 or ICMP ping
    try {
        $gateways = @((Get-NetRoute -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue).NextHop |
            Where-Object { -not [string]::IsNullOrWhiteSpace($_) -and $_ -ne "0.0.0.0" } | Select-Object -Unique)
        $gwIdx = 1
        foreach ($gw in $gateways) {
            if ($seenHosts.Add($gw)) {
                $label = if ($gwIdx -eq 1) { "Primary Gateway" } else { "Gateway $gwIdx" }
                [void]$candidates.Add([PSCustomObject]@{ Name = $label; Host = $gw; ProbePorts = @(443, 80) })
                $gwIdx++
            }
        }
    } catch { }

    # 2. Local Interface DNS Servers on active (Up) non-virtual adapters (Priority 2; skip IPv6 placeholders & loopback)
    try {
        $ipCfgs = @(Get-NetIPConfiguration -ErrorAction SilentlyContinue | Where-Object {
            $_.NetAdapter.Status -eq "Up" -and
            $_.InterfaceAlias -notmatch '(?i)vEthernet|Default Switch|WSL|Docker|VMnet|VirtualBox|Loopback'
        })
        $dnsIdx = 1
        foreach ($ic in $ipCfgs) {
            if ($ic.DNSServer -and $ic.DNSServer.ServerAddresses) {
                foreach ($srv in $ic.DNSServer.ServerAddresses) {
                    if ([string]::IsNullOrWhiteSpace($srv)) { continue }
                    if ($srv -match '^fec0:0:0:ffff::[123]$' -or $srv -eq "::1" -or $srv -like "127.*") { continue }
                    if ($seenHosts.Add($srv)) {
                        $label = if ($dnsIdx -eq 1) { "Primary DNS ($($ic.InterfaceAlias))" } else { "DNS Server $dnsIdx" }
                        [void]$candidates.Add([PSCustomObject]@{ Name = $label; Host = $srv; ProbePorts = @(53) })
                        $dnsIdx++
                    }
                }
            }
        }
    } catch { }

    # 3. Active Directory Domain Controllers if domain-joined (Priority 3) - verify LDAP 389 / SMB 445 or ICMP
    try {
        $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction SilentlyContinue
        if ($cs -and $cs.Domain -and $cs.Domain -ne "WORKGROUP") {
            $dcs = @(Resolve-DnsName -Name $cs.Domain -Type SRV -QuickTimeout -ErrorAction SilentlyContinue |
                Where-Object { $_.NameTarget } | Select-Object -ExpandProperty NameTarget -Unique | Select-Object -First 3)
            $dcIdx = 1
            foreach ($dc in $dcs) {
                if ($seenHosts.Add($dc)) {
                    [void]$candidates.Add([PSCustomObject]@{ Name = "Domain Controller $dcIdx"; Host = $dc; ProbePorts = @(389, 445) })
                    $dcIdx++
                }
            }
        }
    } catch { }

    # 4. DHCP Server(s) on active adapters if distinct from Gateway/DNS (Priority 4) - verify ICMP ping
    try {
        $dhcpNics = @(Get-CimInstance -ClassName Win32_NetworkAdapterConfiguration -ErrorAction SilentlyContinue |
            Where-Object { $_.IPEnabled -and $_.DHCPEnabled -and $_.DHCPServer -and $_.DHCPServer -ne "255.255.255.255" -and $_.DHCPServer -ne "0.0.0.0" })
        foreach ($nic in $dhcpNics) {
            if ($seenHosts.Add($nic.DHCPServer)) {
                [void]$candidates.Add([PSCustomObject]@{ Name = "DHCP Server"; Host = $nic.DHCPServer; ProbePorts = @() })
            }
        }
    } catch { }

    if ($candidates.Count -eq 0) {
        return @()
    }

    # Verify all candidate hosts & service ports in parallel before including them
    $hostsToPing = @($candidates | ForEach-Object { $_.Host } | Select-Object -Unique)
    $pingLookup  = @{}
    if (Get-Command -Name "Invoke-ParallelPing" -ErrorAction SilentlyContinue) {
        $pingRes = @(Invoke-ParallelPing -Targets $hostsToPing -Count 1 -TimeoutMs 800)
        foreach ($pr in $pingRes) { $pingLookup[$pr.Target] = $pr }
    } else {
        foreach ($h in $hostsToPing) {
            try {
                $p = New-Object System.Net.NetworkInformation.Ping
                $reply = $p.Send($h, 800)
                $pingLookup[$h] = [PSCustomObject]@{ Target = $h; Success = ($reply.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) }
                $p.Dispose()
            } catch {
                $pingLookup[$h] = [PSCustomObject]@{ Target = $h; Success = $false }
            }
        }
    }

    $tcpProbes = New-Object System.Collections.ArrayList
    foreach ($c in $candidates) {
        foreach ($pt in $c.ProbePorts) {
            [void]$tcpProbes.Add(@{ Name = $c.Name; Host = $c.Host; Port = [int]$pt })
        }
    }
    $tcpLookup = @{}
    if ($tcpProbes.Count -gt 0) {
        if (Get-Command -Name "Invoke-ParallelTcpConnect" -ErrorAction SilentlyContinue) {
            $tcpRes = @(Invoke-ParallelTcpConnect -Targets $tcpProbes.ToArray() -TimeoutMs 900)
            foreach ($tr in $tcpRes) { $tcpLookup["$($tr.Host):$($tr.Port)"] = $tr }
        } else {
            foreach ($tp in $tcpProbes) {
                $ok = $false
                try {
                    $cli = New-Object System.Net.Sockets.TcpClient
                    $ar  = $cli.BeginConnect($tp.Host, [int]$tp.Port, $null, $null)
                    if ($ar.AsyncWaitHandle.WaitOne(900, $false) -and $cli.Connected) { $ok = $true }
                    $cli.Close()
                } catch { }
                $tcpLookup["$($tp.Host):$($tp.Port)"] = [PSCustomObject]@{ Host = $tp.Host; Port = [int]$tp.Port; Connected = $ok }
            }
        }
    }

    # Include ONLY candidates that actually responded (with the verified open port, or Port=0 if ping-only)
    $verified = New-Object System.Collections.ArrayList
    foreach ($c in $candidates) {
        $verifiedPort = -1
        foreach ($pt in $c.ProbePorts) {
            $key = "$($c.Host):$([int]$pt)"
            if ($tcpLookup.ContainsKey($key) -and $tcpLookup[$key].Connected) {
                $verifiedPort = [int]$pt
                break
            }
        }

        $pingOk = ($pingLookup.ContainsKey($c.Host) -and $pingLookup[$c.Host].Success)

        if ($verifiedPort -gt 0) {
            [void]$verified.Add([PSCustomObject]@{ Name = $c.Name; Host = $c.Host; Port = $verifiedPort })
        } elseif ($pingOk) {
            [void]$verified.Add([PSCustomObject]@{ Name = $c.Name; Host = $c.Host; Port = 0 })
        }
        # If neither any service port nor ICMP responded, exclude it (no unverified/dead targets!)
    }

    return $verified.ToArray()
}

function Save-NetDiagSiteConfig {
    param(
        [object[]]$CustomTargets = @(),
        [string]$ConfigPath = $null
    )

    $existing   = if ($ConfigPath) { $ConfigPath } else { Get-NetDiagSiteConfigPath }
    $targetPath = if ($existing) { $existing } else { Join-Path (Get-NetDiagDataDirectory) "netdiag-site.csv" }

    $dir = Split-Path -Path $targetPath -Parent
    if ($dir -and -not (Test-Path -Path $dir)) {
        New-Item -Path $dir -ItemType Directory -Force | Out-Null
    }

    $cleanRows = @($CustomTargets | Where-Object { $_ -and -not [string]::IsNullOrWhiteSpace("$($_.Host)") } | ForEach-Object {
        $pVal = 0
        if ($null -ne $_.Port) {
            $tmp = 0
            if ([int]::TryParse("$($_.Port)", [ref]$tmp) -and $tmp -ge 0 -and $tmp -le 65535) { $pVal = $tmp }
        }
        $nVal = if (-not [string]::IsNullOrWhiteSpace("$($_.Name)")) { $_.Name.ToString().Trim() } else { $_.Host.ToString().Trim() }
        [PSCustomObject]@{
            Name = $nVal
            Host = $_.Host.ToString().Trim()
            Port = $pVal
        }
    })

    if ($cleanRows.Count -gt 0) {
        $cleanRows | Export-Csv -Path $targetPath -NoTypeInformation -Encoding UTF8
    } else {
        # Never write assumed/fake IPs - write a clean CSV header only when no targets are supplied
        Set-Content -Path $targetPath -Value '"Name","Host","Port"' -Encoding UTF8
    }
    return $targetPath
}

function Add-NetDiagSiteTarget {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$HostAddress,
        [int]$Port = 0,
        [string]$ConfigPath = $null
    )

    $cleanHost = $HostAddress.Trim()
    $cleanName = if (-not [string]::IsNullOrWhiteSpace($Name)) { $Name.Trim() } else { $cleanHost }
    $cleanPort = if ($Port -ge 0 -and $Port -le 65535) { [int]$Port } else { 0 }

    $resolved   = if ($ConfigPath) { $ConfigPath } else { Get-NetDiagSiteConfigPath }
    $targetPath = if ($resolved) { $resolved } else { Join-Path (Get-NetDiagDataDirectory) "netdiag-site.csv" }

    $existingTargets = New-Object System.Collections.ArrayList
    if ($targetPath -and (Test-Path -Path $targetPath)) {
        foreach ($row in @(Import-NetDiagSiteCsv -CsvPath $targetPath)) {
            [void]$existingTargets.Add($row)
        }
    }

    $already = @($existingTargets | Where-Object {
        $_.Host -and ($_.Host.ToString().Trim().ToLowerInvariant() -eq $cleanHost.ToLowerInvariant()) -and ([int]$_.Port -eq $cleanPort)
    })
    if ($already.Count -gt 0) {
        return [PSCustomObject]@{
            Added         = $false
            AlreadyExists = $true
            Path          = $targetPath
            TotalCount    = $existingTargets.Count
        }
    }

    [void]$existingTargets.Add([PSCustomObject]@{
        Name = $cleanName
        Host = $cleanHost
        Port = $cleanPort
    })

    $savedPath = Save-NetDiagSiteConfig -CustomTargets $existingTargets.ToArray() -ConfigPath $targetPath
    return [PSCustomObject]@{
        Added         = $true
        AlreadyExists = $false
        Path          = $savedPath
        TotalCount    = $existingTargets.Count
    }
}

function Initialize-NetDiagSiteConfigFile {
    param([string]$ConfigPath = $null)

    $existing = if ($ConfigPath) { $ConfigPath } else { Get-NetDiagSiteConfigPath }
    if ($existing -and (Test-Path -Path $existing)) {
        return $existing
    }

    # Only populate with live-verified working local services; never fall back to assumed IPs
    $discovered = @(Get-DiscoveredSiteTargets)
    return (Save-NetDiagSiteConfig -CustomTargets $discovered -ConfigPath $ConfigPath)
}
