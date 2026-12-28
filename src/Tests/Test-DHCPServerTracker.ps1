# NetDiag v16.4 - DHCP Server MAC Tracking & Rogue Change Detection (Issue #1)
# Records each DHCP server's IP, MAC address, and timestamp to a local JSON baseline file.
# On subsequent runs, alerts if the MAC address for a known DHCP server IP has changed.

function Invoke-DHCPServerTrackerTest {
    param(
        [string]$BaselinePath = $null,
        [hashtable]$Context = $null,
        [hashtable]$CancelFlag = $null
    )

    $sw      = [System.Diagnostics.Stopwatch]::StartNew()
    $text    = "DHCP Server MAC Tracker Test:`r`n"
    $passed  = $true
    $skipped = $false
    $color   = "Green"
    $nowStr  = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    $results = New-Object System.Collections.ArrayList

    # Resolve persistent baseline file path
    if (-not $BaselinePath) {
        if (Get-Command -Name "Get-NetDiagSiteConfig" -ErrorAction SilentlyContinue) {
            $siteCfg = Get-NetDiagSiteConfig
            if ($siteCfg -and $siteCfg.DhcpBaselinePath) {
                $BaselinePath = $siteCfg.DhcpBaselinePath
            }
        }
    }
    if (-not $BaselinePath) {
        $dataDir = if (Get-Command -Name "Get-NetDiagDataDirectory" -ErrorAction SilentlyContinue) {
            Get-NetDiagDataDirectory
        } else {
            $fallback = Join-Path $env:APPDATA "NetDiag"
            if (-not (Test-Path -Path $fallback)) { New-Item -Path $fallback -ItemType Directory -Force | Out-Null }
            $fallback
        }
        $BaselinePath = Join-Path $dataDir "dhcp-servers.json"
    }

    function Resolve-MacAddressForIP {
        param([string]$IpAddress)
        # 1. Check Windows Neighbor Cache (ARP)
        try {
            $nbr = Get-NetNeighbor -IPAddress $IpAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                Where-Object { $_.LinkLayerAddress -and $_.LinkLayerAddress -ne "00-00-00-00-00-00" } |
                Select-Object -First 1
            if ($nbr) { return $nbr.LinkLayerAddress.ToUpperInvariant() }
        } catch { }

        # 2. Send a quick ping to populate ARP cache, then re-check
        try {
            $ping = New-Object System.Net.NetworkInformation.Ping
            try { [void]$ping.Send($IpAddress, 500) } finally { $ping.Dispose() }
            $nbr = Get-NetNeighbor -IPAddress $IpAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                Where-Object { $_.LinkLayerAddress -and $_.LinkLayerAddress -ne "00-00-00-00-00-00" } |
                Select-Object -First 1
            if ($nbr) { return $nbr.LinkLayerAddress.ToUpperInvariant() }
        } catch { }

        # 3. Fallback to arp -a
        try {
            $arpLine = (arp -a $IpAddress 2>$null) | Select-String -Pattern ([regex]::Escape($IpAddress))
            if ($arpLine -and ($arpLine.ToString() -match '([0-9a-fA-F]{2}[:-]){5}[0-9a-fA-F]{2}')) {
                return $matches[0].Replace(":", "-").ToUpperInvariant()
            }
        } catch { }

        return $null
    }

    try {
        $dhcpNics = @(Get-CimInstance -ClassName Win32_NetworkAdapterConfiguration -ErrorAction Stop |
            Where-Object { $_.IPEnabled -and $_.DHCPEnabled -and -not [string]::IsNullOrWhiteSpace($_.DHCPServer) -and $_.DHCPServer -ne "255.255.255.255" })

        if ($dhcpNics.Count -eq 0) {
            $skipped = $true
            $passed  = $false
            $color   = "Black"
            $text   += " - SKIPPED: No active DHCP-assigned network adapters found.`r`n"
        } else {
            # Load existing baseline dictionary (keyed by DHCP Server IP)
            $store = @{}
            if (Test-Path -Path $BaselinePath) {
                try {
                    $loaded = Get-Content -Path $BaselinePath -Raw -ErrorAction Stop | ConvertFrom-Json
                    if ($loaded) {
                        foreach ($prop in $loaded.PSObject.Properties) {
                            $hist = @()
                            if ($prop.Value.History) { $hist = @($prop.Value.History) }
                            $store[$prop.Name] = [PSCustomObject]@{
                                DhcpServerIP = $prop.Name
                                CurrentMac   = $prop.Value.CurrentMac
                                FirstSeen    = $prop.Value.FirstSeen
                                LastSeen     = $prop.Value.LastSeen
                                History      = $hist
                            }
                        }
                    }
                } catch {
                    $text += " - Note: Could not read previous baseline ($($_.Exception.Message)); starting fresh.`r`n"
                }
            }

            $storeDirty = $false
            foreach ($nic in $dhcpNics) {
                $dhcpIp = $nic.DHCPServer
                $mac    = Resolve-MacAddressForIP -IpAddress $dhcpIp
                $macLabel = if ($mac) { $mac } else { "Unavailable (off-subnet or ARP blocked)" }

                $statusLabel = "OK"
                $previousMac = $null
                $prevSeen    = $null

                if (-not $mac) {
                    $statusLabel = "UnresolvedMAC"
                    $text += " - Adapter: $($nic.Description)`r`n"
                    $text += "   - DHCP Server IP: $dhcpIp | MAC: $macLabel`r`n"
                    if ($color -eq "Green") { $color = "DarkOrange" }
                } elseif ($store.ContainsKey($dhcpIp)) {
                    $existing = $store[$dhcpIp]
                    if ($existing.CurrentMac -and ($existing.CurrentMac -ne $mac)) {
                        $statusLabel = "MAC_CHANGED"
                        $previousMac = $existing.CurrentMac
                        $prevSeen    = $existing.LastSeen
                        $passed      = $false
                        $color       = "Red"

                        $changeEntry = [PSCustomObject]@{
                            ChangedAt   = $nowStr
                            PreviousMac = $previousMac
                            NewMac      = $mac
                            Adapter     = $nic.Description
                        }
                        $existing.History    = @($existing.History) + @($changeEntry)
                        $existing.CurrentMac = $mac
                        $existing.LastSeen   = $nowStr
                        $storeDirty          = $true

                        $text += " - Adapter: $($nic.Description)`r`n"
                        $text += "   - ALERT: DHCP Server MAC CHANGED for $dhcpIp!`r`n"
                        $text += "   - Detected At: $nowStr`r`n"
                        $text += "   - Previous MAC: $previousMac (last seen $prevSeen)`r`n"
                        $text += "   - Current MAC:  $mac`r`n"
                    } else {
                        $statusLabel = "Matched"
                        $existing.LastSeen = $nowStr
                        $storeDirty = $true
                        $text += " - Adapter: $($nic.Description)`r`n"
                        $text += "   - DHCP Server $dhcpIp -> MAC $mac : PASSED (unchanged since $($existing.FirstSeen))`r`n"
                    }
                } else {
                    $statusLabel = "BaselineRecorded"
                    $store[$dhcpIp] = [PSCustomObject]@{
                        DhcpServerIP = $dhcpIp
                        CurrentMac   = $mac
                        FirstSeen    = $nowStr
                        LastSeen     = $nowStr
                        History      = @()
                    }
                    $storeDirty = $true
                    $text += " - Adapter: $($nic.Description)`r`n"
                    $text += "   - DHCP Server $dhcpIp -> MAC $mac : BASELINE RECORDED ($nowStr)`r`n"
                }

                [void]$results.Add([PSCustomObject]@{
                    Adapter      = $nic.Description
                    DhcpServerIP = $dhcpIp
                    CurrentMac   = $mac
                    PreviousMac  = $previousMac
                    Status       = $statusLabel
                    Timestamp    = $nowStr
                })
            }

            if ($storeDirty) {
                try {
                    $parentDir = Split-Path -Path $BaselinePath -Parent
                    if ($parentDir -and -not (Test-Path -Path $parentDir)) {
                        New-Item -Path $parentDir -ItemType Directory -Force | Out-Null
                    }
                    $store | ConvertTo-Json -Depth 5 | Set-Content -Path $BaselinePath -Encoding UTF8
                    $text += " - Baseline Log: $BaselinePath`r`n"
                } catch {
                    $text += " - Warning: Could not save DHCP baseline to ${BaselinePath}: $($_.Exception.Message)`r`n"
                }
            }
        }
    } catch {
        $passed = $false
        $color  = "Red"
        $text  += " - Error inspecting DHCP server MAC: $($_.Exception.Message)`r`n"
    }

    $sw.Stop()
    $elapsedSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)
    $text = $text -replace "^DHCP Server MAC Tracker Test:", "DHCP Server MAC Tracker Test (${elapsedSec}s):"

    return [PSCustomObject]@{
        Name       = "DHCP Server Tracker"
        Group      = "Physical Link"
        Passed     = $passed
        Skipped    = $skipped
        DurationMs = [int]$sw.ElapsedMilliseconds
        Data       = [PSCustomObject]@{
            BaselinePath = $BaselinePath
            Servers      = $results.ToArray()
        }
        Lines      = @(@{ Text = $text.TrimEnd(); Color = $color })
    }
}
