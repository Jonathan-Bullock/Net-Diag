# NetDiag v17.9 - LAN Switch & Network Gear Discovery (Beta)
# Zero-dependency parallel discovery combining:
#   1. Ubiquiti / UniFi / EdgeSwitch L2 Broadcast Discovery (UDP 10001)
#   2. SSDP Multicast Discovery (239.255.255.250:1900)
#   3. Fast parallel /24 ARP sweep + MAC OUI vendor fingerprinting (Cisco, Meraki, Ubiquiti, Aruba/HPE,
#      Juniper, Fortinet, Netgear, TP-Link, Dell, Extreme, Ruckus/Brocade, MikroTik, Datto, SonicWall, etc.)
#   4. Parallel TCP 443 (TLS Cert CN), TCP 80 (HTTP Title/Server), and TCP 22 (SSH Banner) fingerprinting

function Invoke-LANSwitchDiscoveryTest {
    param(
        [switch]$SkipSweep,
        [hashtable]$Context = $null,
        [hashtable]$CancelFlag = $null
    )

    $sw = [System.Diagnostics.Stopwatch]::StartNew()

    # Built-in OUI prefix map for major switch, AP, router, and firewall vendors (XX-XX-XX uppercase)
    $ouiMap = @{
        # Ubiquiti / UniFi
        "00-15-6D"="Ubiquiti"; "00-27-22"="Ubiquiti"; "04-18-D6"="Ubiquiti"; "18-E8-29"="Ubiquiti"
        "24-5A-4C"="Ubiquiti"; "24-A4-3C"="Ubiquiti"; "44-D9-E7"="Ubiquiti"; "68-72-51"="Ubiquiti"
        "68-D7-9A"="Ubiquiti"; "70-A7-41"="Ubiquiti"; "74-83-C2"="Ubiquiti"; "74-AC-B9"="Ubiquiti"
        "78-45-58"="Ubiquiti"; "78-8A-20"="Ubiquiti"; "80-2A-A8"="Ubiquiti"; "9C-05-D6"="Ubiquiti"
        "AC-8B-A9"="Ubiquiti"; "B4-FB-E4"="Ubiquiti"; "D0-21-F9"="Ubiquiti"; "DC-9F-DB"="Ubiquiti"
        "E0-63-DA"="Ubiquiti"; "F0-9F-C2"="Ubiquiti"; "F4-92-BF"="Ubiquiti"; "FC-EC-DA"="Ubiquiti"
        # Cisco & Meraki
        "00-00-0C"="Cisco"; "00-1A-A1"="Cisco"; "00-1B-D4"="Cisco"; "00-1E-13"="Cisco"; "00-23-04"="Cisco"
        "00-26-0B"="Cisco"; "00-50-54"="Cisco"; "00-D0-BA"="Cisco"; "04-DA-D2"="Cisco"; "0C-27-24"="Cisco"
        "10-BD-18"="Cisco"; "1C-DF-0F"="Cisco"; "2C-3F-38"="Cisco"; "34-DB-FD"="Cisco"; "40-55-39"="Cisco"
        "50-06-04"="Cisco"; "58-AC-78"="Cisco"; "68-BD-AB"="Cisco"; "70-81-05"="Cisco"; "84-B8-02"="Cisco"
        "A4-93-4C"="Cisco"; "B0-AA-77"="Cisco"; "C4-71-FE"="Cisco"; "D4-8C-B5"="Cisco"; "F4-CF-E2"="Cisco"
        "00-18-0A"="Cisco Meraki"; "0C-8D-DB"="Cisco Meraki"; "34-56-FE"="Cisco Meraki"
        "88-15-44"="Cisco Meraki"; "AC-17-C8"="Cisco Meraki"; "E0-55-3D"="Cisco Meraki"; "E0-CB-BC"="Cisco Meraki"
        # Aruba / HPE ProCurve
        "00-0B-86"="Aruba/HPE"; "00-1A-1E"="Aruba/HPE"; "00-24-6C"="Aruba/HPE"; "18-64-72"="Aruba/HPE"
        "20-4C-03"="Aruba/HPE"; "24-DE-C6"="Aruba/HPE"; "40-E3-D6"="Aruba/HPE"; "6C-F3-7F"="Aruba/HPE"
        "80-8D-B7"="Aruba/HPE"; "90-4C-81"="Aruba/HPE"; "9C-1C-12"="Aruba/HPE"; "AC-A3-1E"="Aruba/HPE"
        "B4-5D-50"="Aruba/HPE"; "D8-C7-C8"="Aruba/HPE"; "00-17-A4"="HPE Switch"; "00-23-47"="HPE Switch"
        "1C-98-EC"="HPE Switch"; "38-63-BB"="HPE Switch"; "98-4B-E1"="HPE Switch"; "E8-39-35"="HPE Switch"
        # Fortinet / FortiSwitch
        "00-09-0F"="Fortinet"; "08-5B-0E"="Fortinet"; "70-4C-A5"="Fortinet"; "90-6C-AC"="Fortinet"
        "E8-1C-BA"="Fortinet"; "D4-76-A0"="Fortinet"; "04-D5-90"="Fortinet"
        # Netgear
        "00-09-5B"="Netgear"; "00-14-6C"="Netgear"; "00-1E-2A"="Netgear"; "00-26-F2"="Netgear"
        "20-4E-7F"="Netgear"; "28-80-88"="Netgear"; "38-94-ED"="Netgear"; "44-94-FC"="Netgear"
        "6C-B0-CE"="Netgear"; "84-1B-5E"="Netgear"; "A0-40-A0"="Netgear"; "C0-3F-0E"="Netgear"
        "E0-46-9A"="Netgear"; "E0-91-F5"="Netgear"
        # TP-Link / Omada
        "00-27-19"="TP-Link"; "14-CC-20"="TP-Link"; "1C-3B-F3"="TP-Link"; "30-B5-C2"="TP-Link"
        "50-C7-BF"="TP-Link"; "54-AF-97"="TP-Link"; "60-E3-27"="TP-Link"; "74-DA-88"="TP-Link"
        "98-DA-C4"="TP-Link"; "B0-BE-76"="TP-Link"; "C0-25-E9"="TP-Link"; "D8-07-B6"="TP-Link"
        "E8-94-F6"="TP-Link"; "F4-F2-6D"="TP-Link"
        # Juniper / Extreme / Ruckus / Brocade / Dell / MikroTik / SonicWall / WatchGuard / Datto / Sophos
        "00-05-85"="Juniper"; "00-12-1E"="Juniper"; "00-19-E2"="Juniper"; "28-C0-DA"="Juniper"; "50-C5-8D"="Juniper"
        "00-04-96"="Extreme"; "00-E0-2B"="Extreme"; "B4-C7-99"="Extreme"
        "00-1F-41"="Ruckus"; "00-24-82"="Ruckus"; "58-93-96"="Ruckus"; "C4-10-8A"="Ruckus"; "F0-B0-52"="Ruckus"
        "00-05-1E"="Brocade"; "00-24-38"="Brocade"; "74-8E-F8"="Brocade"
        "00-0C-29"="VMware"; "00-1E-C9"="Dell"; "14-18-77"="Dell"; "F8-B1-56"="Dell"
        "00-0C-42"="MikroTik"; "18-FD-74"="MikroTik"; "2C-C8-1B"="MikroTik"; "48-8F-5A"="MikroTik"
        "64-D1-54"="MikroTik"; "74-4D-28"="MikroTik"; "B8-69-F4"="MikroTik"; "C4-AD-34"="MikroTik"
        "CC-2D-E0"="MikroTik"; "D4-CA-6D"="MikroTik"; "E4-8D-8C"="MikroTik"
        "00-06-B1"="SonicWall"; "00-17-C5"="SonicWall"; "18-B1-69"="SonicWall"; "2C-B8-ED"="SonicWall"; "C0-EA-E4"="SonicWall"
        "00-90-7F"="WatchGuard"; "00-03-47"="WatchGuard"
        "00-1B-17"="Palo Alto"; "B4-0C-25"="Palo Alto"
        "AC-86-74"="Datto/OpenMesh"; "F4-6B-8C"="Datto"
        "00-1A-8C"="Sophos"; "C8-4F-86"="Sophos"
        "00-50-7F"="DrayTek"; "00-1D-AA"="DrayTek"
        "00-A0-C5"="ZyXEL"; "5C-F4-AB"="ZyXEL"; "CC-5D-4E"="ZyXEL"
        "00-02-6F"="EnGenius"; "88-DC-96"="EnGenius"
    }

    $discoveredByIp = @{}

    function Add-OrUpdateDevice {
        param(
            [string]$IP,
            [string]$MAC = "",
            [string]$Vendor = "",
            [string]$Source = "",
            [string]$Name = "",
            [string]$Detail = ""
        )
        if ([string]::IsNullOrWhiteSpace($IP)) { return }
        if (-not $discoveredByIp.ContainsKey($IP)) {
            $discoveredByIp[$IP] = [PSCustomObject]@{
                IP      = $IP
                MAC     = $MAC
                Vendor  = $Vendor
                Sources = New-Object System.Collections.ArrayList
                Name    = $Name
                Details = New-Object System.Collections.ArrayList
                Ports   = New-Object System.Collections.ArrayList
            }
        }
        $d = $discoveredByIp[$IP]
        if ($MAC -and -not $d.MAC)       { $d.MAC = $MAC }
        if ($Vendor -and -not $d.Vendor) { $d.Vendor = $Vendor }
        if ($Name -and -not $d.Name)     { $d.Name = $Name }
        if ($Source -and ($d.Sources -notcontains $Source)) { [void]$d.Sources.Add($Source) }
        if ($Detail -and ($d.Details -notcontains $Detail)) { [void]$d.Details.Add($Detail) }
    }

    # 1. Ubiquiti / UniFi / EdgeSwitch L2 Broadcast Discovery (UDP 10001)
    try {
        $udp = New-Object System.Net.Sockets.UdpClient
        $udp.EnableBroadcast = $true
        $udp.Client.ReceiveTimeout = 350
        $probe = [byte[]]@(0x01, 0x00, 0x00, 0x00)
        $bcast = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Broadcast, 10001)
        [void]$udp.Send($probe, $probe.Length, $bcast)

        $listenSw = [System.Diagnostics.Stopwatch]::StartNew()
        while ($listenSw.ElapsedMilliseconds -lt 1200) {
            if ($CancelFlag -and $CancelFlag.Cancelled) { break }
            try {
                $remoteEp = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
                $resp = $udp.Receive([ref]$remoteEp)
                if ($resp -and $resp.Length -gt 4) {
                    $uIp = $remoteEp.Address.ToString()
                    $uMac = ""; $uHost = ""; $uModel = ""; $uFw = ""
                    $pos = 4
                    while (($pos + 3) -le $resp.Length) {
                        $t = $resp[$pos]
                        $l = ([int]$resp[$pos + 1] -shl 8) -bor [int]$resp[$pos + 2]
                        $pos += 3
                        if (($pos + $l) -gt $resp.Length) { break }
                        switch ($t) {
                            0x01 {
                                if ($l -eq 6) {
                                    $uMac = ("{0:X2}-{1:X2}-{2:X2}-{3:X2}-{4:X2}-{5:X2}" -f $resp[$pos],$resp[$pos+1],$resp[$pos+2],$resp[$pos+3],$resp[$pos+4],$resp[$pos+5])
                                }
                            }
                            0x02 {
                                if ($l -eq 10) {
                                    $uMac = ("{0:X2}-{1:X2}-{2:X2}-{3:X2}-{4:X2}-{5:X2}" -f $resp[$pos],$resp[$pos+1],$resp[$pos+2],$resp[$pos+3],$resp[$pos+4],$resp[$pos+5])
                                    $uIp  = "$($resp[$pos+6]).$($resp[$pos+7]).$($resp[$pos+8]).$($resp[$pos+9])"
                                }
                            }
                            0x03 { $uFw    = ([System.Text.Encoding]::UTF8.GetString($resp, $pos, $l)).Trim([char]0) }
                            0x0B { $uHost  = ([System.Text.Encoding]::UTF8.GetString($resp, $pos, $l)).Trim([char]0) }
                            0x0C { if (-not $uModel) { $uModel = ([System.Text.Encoding]::UTF8.GetString($resp, $pos, $l)).Trim([char]0) } }
                            0x14 { $uModel = ([System.Text.Encoding]::UTF8.GetString($resp, $pos, $l)).Trim([char]0) }
                        }
                        $pos += $l
                    }
                    $det = (@($uModel, $uFw) | Where-Object { $_ }) -join " / "
                    Add-OrUpdateDevice -IP $uIp -MAC $uMac -Vendor "Ubiquiti" -Source "UniFi-L2" -Name $uHost -Detail $det
                }
            } catch {
                break
            }
        }
        $udp.Close()
    } catch { }

    # 2. SSDP Quick Multicast Probe (239.255.255.250:1900) for routers/switches/APs
    try {
        $ssdpUdp = New-Object System.Net.Sockets.UdpClient
        $ssdpUdp.Client.ReceiveTimeout = 300
        $msearch = [System.Text.Encoding]::ASCII.GetBytes(
            "M-SEARCH * HTTP/1.1`r`nHOST: 239.255.255.250:1900`r`nMAN: `"ssdp:discover`"`r`nMX: 1`r`nST: urn:schemas-upnp-org:device:InternetGatewayDevice:1`r`n`r`n"
        )
        $ssdpEp = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Parse("239.255.255.250"), 1900)
        [void]$ssdpUdp.Send($msearch, $msearch.Length, $ssdpEp)

        $ssdpSw = [System.Diagnostics.Stopwatch]::StartNew()
        while ($ssdpSw.ElapsedMilliseconds -lt 900) {
            if ($CancelFlag -and $CancelFlag.Cancelled) { break }
            try {
                $rEp = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
                $rBytes = $ssdpUdp.Receive([ref]$rEp)
                if ($rBytes -and $rBytes.Length -gt 0) {
                    $rTxt = [System.Text.Encoding]::ASCII.GetString($rBytes)
                    $srvHdr = if ($rTxt -match '(?mi)^SERVER:\s*(.+)$') { $matches[1].Trim() } else { "UPnP Gateway/Device" }
                    Add-OrUpdateDevice -IP $rEp.Address.ToString() -Source "SSDP" -Detail $srvHdr
                }
            } catch {
                break
            }
        }
        $ssdpUdp.Close()
    } catch { }

    # 3. Identify active non-virtual-switch local /24 subnet(s) & gateway(s), run fast parallel ping sweep
    $gateways = @()
    try {
        $gateways = @((Get-NetRoute -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue).NextHop |
            Where-Object { $_ -and $_ -ne "0.0.0.0" } | Select-Object -Unique)
        foreach ($gw in $gateways) {
            Add-OrUpdateDevice -IP $gw -Source "Gateway"
        }
    } catch { }

    $sweptSubnets = New-Object System.Collections.ArrayList
    if (-not $SkipSweep -and -not ($CancelFlag -and $CancelFlag.Cancelled)) {
        try {
            $physUp = @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object {
                $_.Status -eq "Up" -and
                $_.Name -notmatch '^vEthernet\b|VMnet\d+|DockerNAT|WSL|Default Switch' -and
                $_.InterfaceDescription -notmatch 'Hyper-V Virtual Ethernet|VirtualBox Host-Only|VMware Virtual Ethernet|KM-TEST Loopback'
            })

            $sweepTargets = New-Object System.Collections.ArrayList
            foreach ($ad in ($physUp | Select-Object -First 2)) {
                $v4 = Get-NetIPAddress -InterfaceIndex $ad.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                    Where-Object { $_.IPAddress -notlike "169.254.*" -and $_.IPAddress -notlike "127.*" } |
                    Select-Object -First 1
                if ($v4) {
                    $octets = $v4.IPAddress.Split(".")
                    if ($octets.Count -eq 4) {
                        $prefix = "$($octets[0]).$($octets[1]).$($octets[2])"
                        if ($sweptSubnets -notcontains "$prefix.0/24") {
                            [void]$sweptSubnets.Add("$prefix.0/24")
                            for ($h = 1; $h -le 254; $h++) {
                                [void]$sweepTargets.Add("$prefix.$h")
                            }
                        }
                    }
                }
            }

            if ($sweepTargets.Count -gt 0 -and (Get-Command -Name "Invoke-ParallelPing" -ErrorAction SilentlyContinue)) {
                [void](Invoke-ParallelPing -Targets $sweepTargets.ToArray() -Count 1 -TimeoutMs 250 -CancelFlag $CancelFlag)
            }
        } catch { }
    }

    # 4. Inspect ARP table (Get-NetNeighbor) and match known network gear MAC OUIs
    $arpTotal = 0
    try {
        $neighbors = @(Get-NetNeighbor -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object {
            $_.LinkLayerAddress -and
            $_.LinkLayerAddress -notin @("00-00-00-00-00-00", "FF-FF-FF-FF-FF-FF") -and
            $_.LinkLayerAddress -notlike "01-00-5E-*" -and
            $_.State -in @("Reachable", "Stale", "Permanent", "Delay", "Probe")
        })
        $arpTotal = $neighbors.Count

        foreach ($nb in $neighbors) {
            $ip  = $nb.IPAddress
            $mac = $nb.LinkLayerAddress.ToUpperInvariant()
            if ($mac.Length -lt 8) { continue }
            $oui = $mac.Substring(0, 8)

            if ($ouiMap.ContainsKey($oui)) {
                Add-OrUpdateDevice -IP $ip -MAC $mac -Vendor $ouiMap[$oui] -Source "ARP-OUI"
            } elseif ($discoveredByIp.ContainsKey($ip)) {
                # Enrich already-discovered gateway/UniFi/SSDP device with MAC
                Add-OrUpdateDevice -IP $ip -MAC $mac
            }
        }
    } catch { }

    # 5. Parallel management port check (443, 80, 22) + TLS cert CN / SSH banner / HTTP title fingerprinting
    $targetIps = @($discoveredByIp.Keys | Sort-Object)
    if ($targetIps.Count -gt 0 -and -not ($CancelFlag -and $CancelFlag.Cancelled)) {
        $portTargets = New-Object System.Collections.ArrayList
        foreach ($ip in $targetIps) {
            foreach ($pt in @(443, 80, 22)) {
                [void]$portTargets.Add(@{ Name = $ip; Host = $ip; Port = $pt })
            }
        }
        $openPortsByIp = @{}
        if (Get-Command -Name "Invoke-ParallelTcpConnect" -ErrorAction SilentlyContinue) {
            $connRes = @(Invoke-ParallelTcpConnect -Targets $portTargets.ToArray() -TimeoutMs 750 -CancelFlag $CancelFlag)
            foreach ($cr in $connRes) {
                if ($cr.Connected) {
                    if (-not $openPortsByIp.ContainsKey($cr.Host)) { $openPortsByIp[$cr.Host] = New-Object System.Collections.ArrayList }
                    [void]$openPortsByIp[$cr.Host].Add([int]$cr.Port)
                }
            }
        }

        foreach ($ip in $targetIps) {
            if ($CancelFlag -and $CancelFlag.Cancelled) { break }
            $dev = $discoveredByIp[$ip]
            $openPts = if ($openPortsByIp.ContainsKey($ip)) { @($openPortsByIp[$ip] | Sort-Object) } else { @() }
            foreach ($op in $openPts) { [void]$dev.Ports.Add($op) }

            # Quick reverse DNS lookup if no hostname yet
            if (-not $dev.Name) {
                try {
                    $ptr = Resolve-DnsName -Name $ip -Type PTR -QuickTimeout -ErrorAction SilentlyContinue | Select-Object -First 1
                    if ($ptr -and $ptr.NameHost) { $dev.Name = $ptr.NameHost }
                } catch { }
            }

            # Grab SSH banner if TCP 22 is open
            if ($openPts -contains 22) {
                try {
                    $cli = New-Object System.Net.Sockets.TcpClient
                    $ar  = $cli.BeginConnect($ip, 22, $null, $null)
                    if ($ar.AsyncWaitHandle.WaitOne(500, $false) -and $cli.Connected) {
                        $ns = $cli.GetStream()
                        $ns.ReadTimeout = 500
                        $buf = New-Object byte[] 128
                        $read = $ns.Read($buf, 0, $buf.Length)
                        if ($read -gt 0) {
                            $banner = ([System.Text.Encoding]::ASCII.GetString($buf, 0, $read) -split '\r?\n')[0].Trim()
                            if ($banner) { Add-OrUpdateDevice -IP $ip -Detail $banner }
                        }
                    }
                    $cli.Close()
                } catch { }
            }

            # Grab TLS certificate Subject CN if TCP 443 is open (very reliable for switches/firewalls)
            if ($openPts -contains 443) {
                try {
                    $cli = New-Object System.Net.Sockets.TcpClient
                    $ar  = $cli.BeginConnect($ip, 443, $null, $null)
                    if ($ar.AsyncWaitHandle.WaitOne(600, $false) -and $cli.Connected) {
                        $cb  = [System.Net.Security.RemoteCertificateValidationCallback]{ param($s,$c,$ch,$e) $true }
                        $ssl = New-Object System.Net.Security.SslStream($cli.GetStream(), $false, $cb)
                        $ssl.ReadTimeout = 700
                        $ssl.AuthenticateAsClient($ip)
                        if ($ssl.RemoteCertificate) {
                            $subj = $ssl.RemoteCertificate.Subject
                            if ($subj -match 'CN=([^,]+)') {
                                $cn = $matches[1].Trim()
                                if ($cn -and $cn -ne $ip) { Add-OrUpdateDevice -IP $ip -Detail "TLS:$cn" }
                            }
                        }
                        $ssl.Close()
                    }
                    $cli.Close()
                } catch { }
            }

            # Grab HTTP Server header / HTML <title> if TCP 80 is open (helps identify switches/APs/routers)
            if ($openPts -contains 80) {
                try {
                    $cli = New-Object System.Net.Sockets.TcpClient
                    $ar  = $cli.BeginConnect($ip, 80, $null, $null)
                    if ($ar.AsyncWaitHandle.WaitOne(500, $false) -and $cli.Connected) {
                        $ns = $cli.GetStream()
                        $ns.ReadTimeout  = 500
                        $ns.WriteTimeout = 500
                        $reqBytes = [System.Text.Encoding]::ASCII.GetBytes("GET / HTTP/1.0`r`nHost: $ip`r`nConnection: close`r`n`r`n")
                        $ns.Write($reqBytes, 0, $reqBytes.Length)
                        $buf  = New-Object byte[] 1536
                        $read = $ns.Read($buf, 0, $buf.Length)
                        if ($read -gt 0) {
                            $httpTxt = [System.Text.Encoding]::ASCII.GetString($buf, 0, $read)
                            if ($httpTxt -match '(?is)<title>\s*([^<]{2,60}?)\s*</title>') {
                                $tClean = ($matches[1] -replace '\s+', ' ').Trim()
                                if ($tClean -and $tClean -notmatch '^(301|302|400|401|403|404|Moved|Redirect|Document)') {
                                    Add-OrUpdateDevice -IP $ip -Detail "HTTP:$tClean"
                                }
                            } elseif ($httpTxt -match '(?mi)^Server:\s*([^\r\n]{2,45})') {
                                $sClean = $matches[1].Trim()
                                if ($sClean) { Add-OrUpdateDevice -IP $ip -Detail "HTTP:$sClean" }
                            }
                        }
                    }
                    $cli.Close()
                } catch { }
            }
        }
    }

    function Get-NetworkDeviceTypeGuess {
        param($Dev)
        $sig = (@($Dev.Name) + @($Dev.Details)) -join " "
        $vnd = "$($Dev.Vendor)"
        $srcs = @($Dev.Sources)

        # 1. High-confidence model / banner / protocol classification
        if ($sig -match '(?i)\b(FortiGate|SonicWall|WatchGuard|Firebox|Palo Alto|Sophos|pfSense|OPNsense|Meraki MX|UDM|USG|UXG|UCG|EdgeRouter|ER-|Vigor)\b') {
            return "Firewall / Gateway"
        }
        if ($sig -match '(?i)\b(USW|US-|ES-|EdgeSwitch|FortiSwitch|Catalyst|ProCurve|ArubaOS-Switch|Aruba 2\d{3}|Aruba 6\d{3}|JL\d{3}|CBS\d{3}|SG\d{3}|GS\d{3}|MS\d{3}|XS\d{3}|TL-SG|JetStream|PowerConnect|Nexus|ICX|CRS\d|CSS\d|Switch)\b') {
            return "Switch"
        }
        if ($sig -match '(?i)\b(UAP|U6-|U7-|UWB|AC-Pro|AC-Lite|AC-LR|NanoHD|FlexHD|Meraki MR|Aironet|Aruba Instant|IAP-|Ruckus|ZoneFlex|Unleashed|EAP\d|Omada AP|OpenMesh|Access Point|WLAN)\b') {
            return "Wireless AP"
        }
        if ($sig -match '(?i)\b(LaserJet|Printer|Brother|Canon|Epson|Xerox|Ricoh|Kyocera|OfficeJet|MFP)\b') {
            return "Printer / MFP"
        }
        if ($sig -match '(?i)\b(Yealink|Polycom|Grandstream|Cisco SPA|SIP Phone|VoIP)\b') {
            return "VoIP Phone"
        }
        if (($srcs -contains "Gateway") -or ($sig -match '(?i)InternetGatewayDevice|RouterOS|ROSSSH|\bRouter\b|\bGateway\b')) {
            return "Router / Gateway"
        }

        # 2. Vendor-based best guess when no model string was exposed
        switch ($vnd) {
            "Fortinet"       { return "Firewall / Switch (Est.)" }
            "SonicWall"      { return "Firewall (Est.)" }
            "WatchGuard"     { return "Firewall (Est.)" }
            "Palo Alto"      { return "Firewall (Est.)" }
            "Sophos"         { return "Firewall (Est.)" }
            "DrayTek"        { return "Router (Est.)" }
            "MikroTik"       { return "Router / Switch (Est.)" }
            "HPE Switch"     { return "Switch (Est.)" }
            "Extreme"        { return "Switch (Est.)" }
            "Brocade"        { return "Switch (Est.)" }
            "Juniper"        { return "Switch / Router (Est.)" }
            "Ruckus"         { return "Wireless AP (Est.)" }
            "EnGenius"       { return "Wireless AP / Switch (Est.)" }
            "Datto/OpenMesh" { return "Wireless AP / Switch (Est.)" }
            "Datto"          { return "Switch / AP (Est.)" }
            "Ubiquiti"       { return "Switch / AP (Est.)" }
            "Cisco"          { return "Switch / Router (Est.)" }
            "Cisco Meraki"   { return "Switch / AP (Est.)" }
            "Aruba/HPE"      { return "Switch / AP (Est.)" }
            "Netgear"        { return "Switch / AP (Est.)" }
            "TP-Link"        { return "Switch / AP (Est.)" }
            "ZyXEL"          { return "Switch / Router (Est.)" }
            "Dell"           { return "Server / Switch (Est.)" }
            "VMware"         { return "Hypervisor / VM (Est.)" }
            default          { return "Network Device" }
        }
    }

    $sw.Stop()
    $elapsedSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)

    $sortedIps = @(
        $discoveredByIp.Keys | Sort-Object {
            try {
                $parts = $_ -split '\.'
                if ($parts.Count -eq 4) {
                    return ("{0:D3}.{1:D3}.{2:D3}.{3:D3}" -f [int]$parts[0], [int]$parts[1], [int]$parts[2], [int]$parts[3])
                }
            } catch { }
            return $_
        }
    )

    function Format-LanCell {
        param([string]$Text, [int]$Width)
        if ($null -eq $Text) { $Text = "" }
        if ($Text.Length -gt $Width) {
            if ($Width -gt 3) { return ($Text.Substring(0, $Width - 3) + "...") }
            return $Text.Substring(0, $Width)
        }
        return $Text.PadRight($Width)
    }

    $rows = New-Object System.Collections.ArrayList
    $hasWebUi = $false
    foreach ($ip in $sortedIps) {
        $d = $discoveredByIp[$ip]
        $openPorts = @($d.Ports)
        $portStr = if ($openPorts.Count -gt 0) { ($openPorts -join ",") } else { "-" }
        $detStr  = if ($d.Details.Count -gt 0) { ($d.Details -join " | ") } else { "-" }
        $devType = Get-NetworkDeviceTypeGuess -Dev $d

        # Clickable Web UI URL when port 443 (HTTPS preferred) or 80 (HTTP) is open
        $webUrl = ""
        if ($openPorts -contains 443) {
            $webUrl = "https://$($d.IP)"
            $hasWebUi = $true
        } elseif ($openPorts -contains 80) {
            $webUrl = "http://$($d.IP)"
            $hasWebUi = $true
        }

        [void]$rows.Add([PSCustomObject]@{
            IP      = $d.IP
            WebUI   = $webUrl
            Link    = if ($webUrl) { $webUrl } else { $d.IP }
            Type    = $devType
            Vendor  = if ($d.Vendor) { $d.Vendor } else { ($d.Sources -join "/") }
            Name    = if ($d.Name) { $d.Name } else { "-" }
            Ports   = $portStr
            Details = $detStr
            MAC     = $d.MAC
            Sources = ($d.Sources -join ", ")
        })
    }

    $lines = New-Object System.Collections.ArrayList
    if ($rows.Count -gt 0) {
        [void]$lines.Add(@{ Text = "LAN Switch & Network Gear Discovery (${elapsedSec}s) [BETA]:"; Color = "Green"; Bold = $true })
        $subTxt = if ($sweptSubnets.Count -gt 0) { "Subnets swept: $($sweptSubnets -join ', ') | ARP entries inspected: $arpTotal" } else { "ARP entries inspected: $arpTotal" }
        $webHint = if ($hasWebUi) { " (click any http:// or https:// IP to open web UI)" } else { "" }
        [void]$lines.Add(@{ Text = " - $subTxt`r`n - Discovered $($rows.Count) network device(s)${webHint}:"; Color = "Green" })

        # Clean fixed-width columns (72 chars wide) so rows never wrap in the GUI output box
        $wLink = 23; $wType = 20; $wVend = 13; $wPort = 9
        $hdrLine = (Format-LanCell "IP / Web UI" $wLink) + "  " + (Format-LanCell "Type" $wType) + "  " + (Format-LanCell "Vendor" $wVend) + "  " + (Format-LanCell "Ports" $wPort)
        $sepLine = ("-" * $wLink) + "  " + ("-" * $wType) + "  " + ("-" * $wVend) + "  " + ("-" * $wPort)
        [void]$lines.Add(@{ Text = $hdrLine; Color = "DarkSlateGray"; Bold = $true })
        [void]$lines.Add(@{ Text = $sepLine; Color = "DimGray" })

        foreach ($r in $rows) {
            # Keep Link untruncated so RichTextBox DetectUrls preserves the full clickable URL
            $linkCell = if ($r.Link.Length -lt $wLink) { $r.Link.PadRight($wLink) } else { $r.Link }
            $rowLine  = $linkCell + "  " + (Format-LanCell $r.Type $wType) + "  " + (Format-LanCell $r.Vendor $wVend) + "  " + (Format-LanCell $r.Ports $wPort)
            [void]$lines.Add(@{ Text = $rowLine; Color = "Green" })

            $metaParts = New-Object System.Collections.ArrayList
            if ($r.Name -and $r.Name -ne "-") { [void]$metaParts.Add("Host: $($r.Name)") }
            if ($r.MAC)                       { [void]$metaParts.Add("MAC: $($r.MAC)") }
            if ($r.Details -and $r.Details -ne "-") { [void]$metaParts.Add($r.Details) }
            if ($metaParts.Count -gt 0) {
                $metaLine = "   -> " + ($metaParts -join " | ")
                if ($metaLine.Length -gt 115) { $metaLine = $metaLine.Substring(0, 112) + "..." }
                [void]$lines.Add(@{ Text = $metaLine; Color = "DimGray" })
            }
        }

        return [PSCustomObject]@{
            Name       = "LAN Switch Discovery"
            Group      = "Beta"
            Passed     = $true
            HasWarning = $false
            Skipped    = $false
            DurationMs = [int]$sw.ElapsedMilliseconds
            Data       = $rows.ToArray()
            Lines      = $lines.ToArray()
        }
    }

    return [PSCustomObject]@{
        Name       = "LAN Switch Discovery"
        Group      = "Beta"
        Passed     = $true
        HasWarning = $true
        Skipped    = $false
        DurationMs = [int]$sw.ElapsedMilliseconds
        Data       = @()
        Lines      = @(
            @{ Text = "LAN Switch & Network Gear Discovery (${elapsedSec}s) [BETA]:"; Color = "DarkOrange"; Bold = $true },
            @{ Text = " - No switches or known network gear detected on the local subnet(s) (ARP entries: $arpTotal)."; Color = "DarkOrange" }
        )
    }
}
