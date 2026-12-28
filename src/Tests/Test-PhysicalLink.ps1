# NetDiag v17.14 - Data Link Test (Wired Ethernet & Wi-Fi; UI-free modular test)
# Passes when any real wired Ethernet or Wi-Fi adapter is connected (including Wi-Fi-only hosts).
# Highlights Link Speed and Wi-Fi Signal Strength with Bold + Underline styling in GUI output.

function Invoke-PhysicalLinkTest {
    param(
        [hashtable]$Context = $null,
        [hashtable]$CancelFlag = $null
    )

    $sw        = [System.Diagnostics.Stopwatch]::StartNew()
    $connected = $false
    $dataList  = New-Object System.Collections.ArrayList
    $bodyLines = New-Object System.Collections.ArrayList

    $virtualPattern = '(?i)vEthernet|Default Switch|WSL|Docker|VMnet|VirtualBox|Hyper-V Virtual|Loopback|Teredo|isatap|KM-TEST'
    $wifiPattern    = '(?i)Wi-?Fi|Wireless|802\.11|WLAN'

    try {
        $rawAdapters = if ($Context -and $Context.ContainsKey("UpAdapters") -and $Context.UpAdapters) {
            @($Context.UpAdapters)
        } else {
            @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object {
                $_.Status -eq "Up" -or ($_.MediaConnectionState -and $_.MediaConnectionState.ToString() -eq "Connected")
            })
        }

        # Supplement / fallback via .NET NetworkInterface so Wi-Fi-only or USB wireless NICs are always detected
        $seenNames = @{}
        $adapters  = New-Object System.Collections.ArrayList
        foreach ($ad in $rawAdapters) {
            if ($ad -and $ad.Name -and -not $seenNames.ContainsKey($ad.Name)) {
                $seenNames[$ad.Name] = $true
                [void]$adapters.Add($ad)
            }
        }
        try {
            $niList = [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()
            foreach ($ni in $niList) {
                if ($ni.OperationalStatus -ne [System.Net.NetworkInformation.OperationalStatus]::Up) { continue }
                $niType = $ni.NetworkInterfaceType.ToString()
                if ($niType -ne "Wireless80211" -and $niType -ne "Ethernet" -and $niType -ne "GigabitEthernet" -and $niType -ne "FastEthernetT") { continue }
                if ($seenNames.ContainsKey($ni.Name)) { continue }
                $seenNames[$ni.Name] = $true

                $macRaw = $ni.GetPhysicalAddress().ToString()
                $macFmt = if ($macRaw -and $macRaw.Length -eq 12) {
                    ($macRaw -replace '(.{2})(?!$)', '$1-')
                } else { $macRaw }
                $spdBps = [double]$ni.Speed
                $spdFmt = if ($spdBps -ge 1e9) {
                    "$([Math]::Round($spdBps / 1e9, 2)) Gbps"
                } elseif ($spdBps -ge 1e6) {
                    "$([Math]::Round($spdBps / 1e6, 0)) Mbps"
                } elseif ($spdBps -gt 0) {
                    "$([Math]::Round($spdBps / 1e3, 0)) Kbps"
                } else {
                    "Unknown"
                }

                [void]$adapters.Add([PSCustomObject]@{
                    Name                 = $ni.Name
                    Status               = "Up"
                    MacAddress           = $macFmt
                    LinkSpeed            = $spdFmt
                    InterfaceDescription = $ni.Description
                    Virtual              = ($ni.Name -match $virtualPattern -or $ni.Description -match $virtualPattern)
                    IsWireless           = ($niType -eq "Wireless80211")
                })
            }
        } catch { }

        # Query netsh wlan once if any Wi-Fi adapter is present
        $wlanOutput = $null
        $realAdapters = New-Object System.Collections.ArrayList
        $virtAdapters = New-Object System.Collections.ArrayList

        foreach ($adapter in $adapters) {
            $isVirt = $false
            if ($adapter.PSObject.Properties["Virtual"] -and [bool]$adapter.Virtual) { $isVirt = $true }
            if ($adapter.Name -match $virtualPattern -or "$($adapter.InterfaceDescription)" -match $virtualPattern) { $isVirt = $true }
            if ($isVirt) {
                [void]$virtAdapters.Add($adapter)
            } else {
                [void]$realAdapters.Add($adapter)
            }
        }

        if ($realAdapters.Count -gt 0) {
            [void]$bodyLines.Add(@{ Text = "Connected Adapters:"; Color = "Green" })
            foreach ($adapter in $realAdapters) {
                $signal   = $null
                $ssid     = $null
                $isWifi   = ($adapter.PSObject.Properties["IsWireless"] -and [bool]$adapter.IsWireless) -or
                            ($adapter.Name -match $wifiPattern) -or
                            ("$($adapter.InterfaceDescription)" -match $wifiPattern)
                $linkType = if ($isWifi) { "Wi-Fi" } else { "Wired" }

                [void]$bodyLines.Add(@{ Text = " - $($adapter.Name) [$linkType]: $($adapter.Status)"; Color = "Green" })
                if ($adapter.MacAddress) {
                    [void]$bodyLines.Add(@{ Text = " - MAC: $($adapter.MacAddress)"; Color = "Green" })
                }
                [void]$bodyLines.Add(@{ Text = " - Link Speed: $($adapter.LinkSpeed)"; Color = "Green"; Bold = $true; Underline = $true })

                if ($isWifi) {
                    try {
                        if ($null -eq $wlanOutput) {
                            $wlanOutput = @(netsh wlan show interfaces 2>$null)
                        }
                        if ($wlanOutput -and $wlanOutput.Count -gt 0) {
                            $sigLine  = ($wlanOutput | Where-Object { $_ -match '^\s+Signal\s*:' } | Select-Object -First 1)
                            $ssidLine = ($wlanOutput | Where-Object { $_ -match '^\s+SSID\s*:' } | Select-Object -First 1)
                            if ($ssidLine) {
                                $ssid = ($ssidLine -replace '^\s+SSID\s*:\s*', '').Trim()
                                if ($ssid) {
                                    [void]$bodyLines.Add(@{ Text = " - Wi-Fi SSID: $ssid"; Color = "Green" })
                                }
                            }
                            if ($sigLine) {
                                $signal = ($sigLine -replace '^\s+Signal\s*:\s*', '').Trim()
                                if ($signal) {
                                    [void]$bodyLines.Add(@{ Text = " - Signal Strength: $signal"; Color = "Green"; Bold = $true; Underline = $true })
                                }
                            }
                        }
                    } catch { }
                }

                [void]$dataList.Add([PSCustomObject]@{
                    Name           = $adapter.Name
                    LinkType       = $linkType
                    Status         = $adapter.Status
                    MacAddress     = $adapter.MacAddress
                    LinkSpeed      = $adapter.LinkSpeed
                    SSID           = $ssid
                    SignalStrength = $signal
                })
                $connected = $true
            }
        } else {
            [void]$bodyLines.Add(@{ Text = "No connected wired Ethernet or Wi-Fi adapters found."; Color = "Red" })
        }

        if ($virtAdapters.Count -gt 0) {
            foreach ($va in $virtAdapters) {
                [void]$bodyLines.Add(@{ Text = " - $($va.Name): $($va.Status) [Virtual Switch - Informational]"; Color = "DimGray" })
            }
        }
    } catch {
        [void]$bodyLines.Add(@{ Text = "Error checking network adapters: $($_.Exception.Message)"; Color = "Red" })
    }

    $sw.Stop()
    $elapsedSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)
    $hdrColor   = if ($connected) { "Green" } else { "Red" }

    $lines = New-Object System.Collections.ArrayList
    [void]$lines.Add(@{ Text = "Data Link Test (${elapsedSec}s):"; Color = $hdrColor; Bold = $true })
    foreach ($bl in $bodyLines) { [void]$lines.Add($bl) }

    return [PSCustomObject]@{
        Name       = "Data Link"
        Group      = "Data Link"
        Passed     = $connected
        HasWarning = $false
        Skipped    = $false
        DurationMs = [int]$sw.ElapsedMilliseconds
        Data       = $dataList.ToArray()
        Lines      = $lines.ToArray()
    }
}
