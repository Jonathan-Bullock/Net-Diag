# NetDiag v16.2 - DHCP & Local IP Health Test (UI-free modular test)
# Addresses Issues #2 (Test DHCP / valid non-APIPA/loopback IP) and #15 (Detect Public IP on local interface),
# plus Static IP/DNS override detection and recent DHCP Client event log errors.

function Invoke-DHCPAndIPHealthTest {
    param(
        [hashtable]$Context = $null,
        [hashtable]$CancelFlag = $null
    )

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $lines = New-Object System.Collections.ArrayList
    $hasError   = $false
    $hasWarning = $false
    $hasValidIP = $false

    $ifaceData   = New-Object System.Collections.ArrayList
    $dhcpErrors  = @()
    $staticDns   = @()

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

    $text = "DHCP & IP Health Test:`r`n"

    try {
        $upAdapters = if ($Context -and $Context.ContainsKey("UpAdapters")) {
            @($Context.UpAdapters)
        } else {
            @(Get-NetAdapter -ErrorAction Stop | Where-Object { $_.Status -eq "Up" })
        }
        if ($upAdapters.Count -eq 0) {
            $text += " - No active (Up) network adapters found.`r`n"
            $hasError = $true
        } else {
            # Detect statically configured DNS servers via netsh (matches legacy Check-Statics check)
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
                $ipv4Addrs = @(Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue)
                $ipIface   = Get-NetIPInterface -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
                $dhcpState = if ($ipIface) { $ipIface.Dhcp.ToString() } else { "Unknown" }

                $text += " - Interface: $($adapter.Name) (DHCP: $dhcpState)`r`n"

                if ($ipv4Addrs.Count -eq 0) {
                    $text += "   - IPv4 Address: NONE ASSIGNED (FAILED)`r`n"
                    $hasError = $true
                }

                $addrEntries = New-Object System.Collections.ArrayList
                foreach ($addr in $ipv4Addrs) {
                    $ip    = $addr.IPAddress
                    $class = Test-IsPrivateOrSpecialIPv4 -IpString $ip
                    $isStatic = ($addr.PrefixOrigin -eq "Manual" -or $addr.SuffixOrigin -eq "Manual")
                    $originLabel = if ($isStatic) { "Static/Manual" } else { "$($addr.PrefixOrigin)" }

                    $flag = "OK"
                    if ($class -eq "APIPA") {
                        $flag = "FAILED - APIPA (No DHCP Server response)"
                        $hasError = $true
                    } elseif ($class -eq "Loopback") {
                        $flag = "FAILED - Loopback IP on active adapter"
                        $hasError = $true
                    } elseif ($class -eq "Public") {
                        $flag = "WARNING - Public (non-private) IP assigned to local interface!"
                        $hasWarning = $true
                        $hasValidIP = $true
                    } else {
                        $hasValidIP = $true
                        if ($isStatic) {
                            $flag = "WARNING - Static IP configured"
                            $hasWarning = $true
                        }
                    }

                    $text += "   - IPv4: $ip/$($addr.PrefixLength) [$originLabel, $class] -> $flag`r`n"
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
                if ($ifaceStaticDns.Count -gt 0) {
                    $hasWarning = $true
                    $srvList = ($ifaceStaticDns | ForEach-Object { $_.Server }) -join ", "
                    $text += "   - DNS Mode: WARNING - Static DNS override detected ($srvList)`r`n"
                } else {
                    $text += "   - DNS Mode: DHCP / Automatic`r`n"
                }

                [void]$ifaceData.Add([PSCustomObject]@{
                    Interface = $adapter.Name
                    Dhcp      = $dhcpState
                    Addresses = $addrEntries.ToArray()
                    StaticDns = $ifaceStaticDns
                })
            }
        }
    } catch {
        $text += " - Error inspecting IP/DHCP configuration: $($_.Exception.Message)`r`n"
        $hasError = $true
    }

    # Check DHCP Client event log for critical/error events in the last 3 days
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
            $text += " - DHCP Client Event Log (Last 3 days): WARNING ($($events.Count) error(s) found)`r`n"
            foreach ($ev in $dhcpErrors) {
                $shortMsg = if ($ev.Message.Length -gt 110) { $ev.Message.Substring(0, 107) + "..." } else { $ev.Message }
                $text += "   - [$($ev.TimeCreated)] Event $($ev.Id): $shortMsg`r`n"
            }
        } else {
            $text += " - DHCP Client Event Log (Last 3 days): Clean (0 errors)`r`n"
        }
    } catch {
        $text += " - DHCP Client Event Log: Skipped ($($_.Exception.Message))`r`n"
    }

    $sw.Stop()
    $elapsedSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)
    $text = $text -replace "^DHCP & IP Health Test:", "DHCP & IP Health Test (${elapsedSec}s):"

    $passed = ($hasValidIP -and -not $hasError)
    $color  = if (-not $passed) { "Red" } elseif ($hasWarning) { "DarkOrange" } else { "Green" }
    [void]$lines.Add(@{ Text = $text.TrimEnd(); Color = $color })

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
