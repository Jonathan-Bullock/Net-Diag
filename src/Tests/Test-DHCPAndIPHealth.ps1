# NetDiag v17.4 - DHCP & Local IP Health Test (UI-free modular test)
# Uses separate per-interface color coding so healthy interfaces (Green) are never confused
# with warning (DarkOrange) or failed (Red) interfaces.
# Recognizes host-side Hyper-V / WSL / Docker / VMware / VirtualBox virtual switches as
# informational so their expected static NAT IPs do not trigger false warnings.

function Invoke-DHCPAndIPHealthTest {
    param(
        [hashtable]$Context = $null,
        [hashtable]$CancelFlag = $null
    )

    $sw         = [System.Diagnostics.Stopwatch]::StartNew()
    $bodyLines  = New-Object System.Collections.ArrayList
    $hasError   = $false
    $hasWarning = $false
    $hasValidIP = $false

    $ifaceData  = New-Object System.Collections.ArrayList
    $dhcpErrors = @()
    $staticDns  = @()

    function Test-IsPrivateOrSpecialIPv4 {
        param([string]$IpString)
        $ipObj = $null
        if (-not [System.Net.IPAddress]::TryParse($IpString, [ref]$ipObj)) { return "Invalid" }
        if ($ipObj.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) { return "NonIPv4" }
        $b = $ipObj.GetAddressBytes()
        if ($b[0] -eq 127) { return "Loopback" }
        if ($b[0] -eq 169 -and $b[1] -eq 254) { return "APIPA" }
        if ($b[0] -eq 10) { return "Private" }
        if ($b[0] -eq 172 -and $b[1] -ge 16 -and $b[1] -le 31) { return "Private" }
        if ($b[0] -eq 192 -and $b[1] -eq 168) { return "Private" }
        if ($b[0] -eq 100 -and $b[1] -ge 64 -and $b[1] -le 127) { return "CGNAT" }
        return "Public"
    }

    function Test-IsVirtualSwitchAdapter {
        param($Adapter)
        $name = if ($Adapter.Name) { "$($Adapter.Name)" } else { "" }
        $desc = if ($Adapter.InterfaceDescription) { "$($Adapter.InterfaceDescription)" } else { "" }
        # Matches host-side virtual switches/NAT adapters (Hyper-V vEthernet, WSL, Docker, VMnet, VirtualBox Host-Only)
        # while intentionally NOT matching guest VM primary NICs (e.g. "Microsoft Hyper-V Network Adapter").
        if ($name -match '^vEthernet\b|VMnet\d+|DockerNAT|WSL|Default Switch') { return $true }
        if ($desc -match 'Hyper-V Virtual Ethernet|VirtualBox Host-Only|VMware Virtual Ethernet|KM-TEST Loopback|Windows Sandbox') { return $true }
        return $false
    }

    try {
        $upAdapters = if ($Context -and $Context.ContainsKey("UpAdapters")) {
            @($Context.UpAdapters)
        } else {
            @(Get-NetAdapter -ErrorAction Stop | Where-Object { $_.Status -eq "Up" })
        }

        if ($upAdapters.Count -eq 0) {
            [void]$bodyLines.Add(@{ Text = " - No active (Up) network adapters found."; Color = "Red" })
            $hasError = $true
        } else {
            # Detect statically configured DNS servers via netsh
            try {
                $netshDns = @(netsh interface ip show dnsservers 2>$null)
                $currentIface = $null
                foreach ($line in $netshDns) {
                    if ($line -match 'Configuration for interface "([^"]+)"') {
                        $currentIface = $matches[1]
                    } elseif ($currentIface -and ($line -match 'Statically Configured DNS Servers:\s*(\S+)') -and ($matches[1] -ne "None")) {
                        $staticDns += [PSCustomObject]@{ Interface = $currentIface; Server = $matches[1] }
                    }
                }
            } catch { }

            foreach ($adapter in $upAdapters) {
                $ipv4Addrs       = @(Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue)
                $ipIface         = Get-NetIPInterface -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
                $dhcpState       = if ($ipIface) { $ipIface.Dhcp.ToString() } else { "Unknown" }
                $isVirtualSwitch = Test-IsVirtualSwitchAdapter -Adapter $adapter

                $ifaceErr  = $false
                $ifaceWarn = $false
                $virtTag   = if ($isVirtualSwitch) { " [Virtual Switch - Informational]" } else { "" }
                $ifaceText = " - Interface: $($adapter.Name)${virtTag} (DHCP: $dhcpState)`r`n"

                if ($ipv4Addrs.Count -eq 0) {
                    if ($isVirtualSwitch) {
                        $ifaceText += "   - IPv4 Address: None (Normal for virtual switch)`r`n"
                    } else {
                        $ifaceText += "   - IPv4 Address: NONE ASSIGNED (FAILED)`r`n"
                        $ifaceErr   = $true
                        $hasError   = $true
                    }
                }

                $addrEntries = New-Object System.Collections.ArrayList
                foreach ($addr in $ipv4Addrs) {
                    $ip          = $addr.IPAddress
                    $class       = Test-IsPrivateOrSpecialIPv4 -IpString $ip
                    $isStatic    = ($addr.PrefixOrigin -eq "Manual" -or $addr.SuffixOrigin -eq "Manual")
                    $originLabel = if ($isStatic) { "Static/Manual" } else { "$($addr.PrefixOrigin)" }

                    $flag = "OK"
                    if ($isVirtualSwitch) {
                        if ($class -eq "Public") {
                            $flag       = "WARNING - Public IP assigned to virtual switch"
                            $ifaceWarn  = $true
                            $hasWarning = $true
                        } elseif ($isStatic) {
                            $flag = "OK (Expected static NAT/host IP for Virtual Switch)"
                        } else {
                            $flag = "OK (Virtual Switch)"
                        }
                    } else {
                        if ($class -eq "APIPA") {
                            $flag     = "FAILED - APIPA (No DHCP Server response)"
                            $ifaceErr = $true
                            $hasError = $true
                        } elseif ($class -eq "Loopback") {
                            $flag     = "FAILED - Loopback IP on active adapter"
                            $ifaceErr = $true
                            $hasError = $true
                        } elseif ($class -eq "Public") {
                            $flag       = "WARNING - Public (non-private) IP assigned to local interface!"
                            $ifaceWarn  = $true
                            $hasWarning = $true
                            $hasValidIP = $true
                        } elseif ($class -eq "CGNAT") {
                            $flag       = "WARNING - CGNAT (100.64.0.0/10) IP assigned locally"
                            $ifaceWarn  = $true
                            $hasWarning = $true
                            $hasValidIP = $true
                        } else {
                            $hasValidIP = $true
                            if ($isStatic) {
                                $flag       = "WARNING - Static IP configured"
                                $ifaceWarn  = $true
                                $hasWarning = $true
                            }
                        }
                    }

                    $ifaceText += "   - IPv4: $ip/$($addr.PrefixLength) [$originLabel, $class] -> $flag`r`n"
                    [void]$addrEntries.Add([PSCustomObject]@{
                        IPAddress = $ip
                        Prefix    = $addr.PrefixLength
                        Origin    = $originLabel
                        IPClass   = $class
                        IsStatic  = $isStatic
                        Status    = $flag
                    })
                }

                $ifaceStaticDns = @($staticDns | Where-Object { $_.Interface -eq $adapter.Name })
                if ($ifaceStaticDns.Count -gt 0 -and -not $isVirtualSwitch) {
                    $ifaceWarn  = $true
                    $hasWarning = $true
                    $srvList    = ($ifaceStaticDns | ForEach-Object { $_.Server }) -join ", "
                    $ifaceText += "   - DNS Mode: WARNING - Static DNS override detected ($srvList)`r`n"
                } elseif ($ifaceStaticDns.Count -gt 0 -and $isVirtualSwitch) {
                    $srvList    = ($ifaceStaticDns | ForEach-Object { $_.Server }) -join ", "
                    $ifaceText += "   - DNS Mode: Static ($srvList - Virtual Switch)`r`n"
                } else {
                    $ifaceText += "   - DNS Mode: DHCP / Automatic`r`n"
                }

                $ifaceColor = if ($ifaceErr) { "Red" } elseif ($ifaceWarn) { "DarkOrange" } elseif ($isVirtualSwitch) { "DimGray" } else { "Green" }
                [void]$bodyLines.Add(@{ Text = $ifaceText.TrimEnd(); Color = $ifaceColor })

                [void]$ifaceData.Add([PSCustomObject]@{
                    Interface       = $adapter.Name
                    IsVirtualSwitch = $isVirtualSwitch
                    Dhcp            = $dhcpState
                    Status          = if ($ifaceErr) { "FAILED" } elseif ($ifaceWarn) { "WARN" } elseif ($isVirtualSwitch) { "INFO" } else { "OK" }
                    Addresses       = $addrEntries.ToArray()
                    StaticDns       = $ifaceStaticDns
                })
            }
        }
    } catch {
        [void]$bodyLines.Add(@{ Text = " - Error inspecting IP/DHCP configuration: $($_.Exception.Message)"; Color = "Red" })
        $hasError = $true
    }

    # Check DHCP Client event log for critical/error events in the last 3 days (colored separately)
    try {
        $events = @(Get-WinEvent -FilterHashtable @{
            ProviderName = 'Microsoft-Windows-Dhcp-Client'
            Level        = 1, 2
            StartTime    = (Get-Date).AddDays(-3)
        } -ErrorAction SilentlyContinue | Select-Object -First 3)

        if ($events.Count -gt 0) {
            $hasWarning = $true
            $dhcpErrors = @($events | ForEach-Object {
                [PSCustomObject]@{ TimeCreated = $_.TimeCreated.ToString("yyyy-MM-dd HH:mm"); Id = $_.Id; Message = ($_.Message -replace "\r?\n", " ") }
            })
            $evText = " - DHCP Client Event Log (Last 3 days): WARNING ($($events.Count) error(s) found)`r`n"
            foreach ($ev in $dhcpErrors) {
                $shortMsg = if ($ev.Message.Length -gt 110) { $ev.Message.Substring(0, 107) + "..." } else { $ev.Message }
                $evText += "   - [$($ev.TimeCreated)] Event $($ev.Id): $shortMsg`r`n"
            }
            [void]$bodyLines.Add(@{ Text = $evText.TrimEnd(); Color = "DarkOrange" })
        } else {
            [void]$bodyLines.Add(@{ Text = " - DHCP Client Event Log (Last 3 days): Clean (0 errors)"; Color = "Green" })
        }
    } catch {
        [void]$bodyLines.Add(@{ Text = " - DHCP Client Event Log: Skipped ($($_.Exception.Message))"; Color = "Black" })
    }

    $sw.Stop()
    $elapsedSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)
    $passed     = ($hasValidIP -and -not $hasError)
    $hdrColor   = if (-not $passed) { "Red" } elseif ($hasWarning) { "DarkOrange" } else { "Green" }

    $lines = New-Object System.Collections.ArrayList
    [void]$lines.Add(@{ Text = "DHCP & IP Health Test (${elapsedSec}s):"; Color = $hdrColor; Bold = $true })
    foreach ($bl in $bodyLines) { [void]$lines.Add($bl) }

    return [PSCustomObject]@{
        Name       = "DHCP & IP Health"
        Group      = "Physical Link"
        Passed     = $passed
        HasWarning = $hasWarning
        Skipped    = $false
        DurationMs = [int]$sw.ElapsedMilliseconds
        Data       = [PSCustomObject]@{
            Interfaces = $ifaceData.ToArray()
            DhcpErrors = $dhcpErrors
            HasWarning = $hasWarning
        }
        Lines      = $lines.ToArray()
    }
}
