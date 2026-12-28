# NetDiag v16.1 - DNS Servers per Interface Test (UI-free modular test)

function Invoke-DNSServersPerInterfaceTest {
    param(
        [hashtable]$Context = $null,
        [hashtable]$CancelFlag = $null
    )

    $sw       = [System.Diagnostics.Stopwatch]::StartNew()
    $success  = $false
    $color    = "Red"
    $text     = "DNS Servers Test per Interface:`r`n"
    $dataList = New-Object System.Collections.ArrayList

    try {
        $interfaces = if ($Context -and $Context.ContainsKey("IPConfigurations")) {
            @($Context.IPConfigurations | Where-Object { $_.NetAdapterStatus -ne "Disconnected" })
        } else {
            @(Get-NetIPConfiguration -ErrorAction Stop | Where-Object { $_.NetAdapter.Status -ne "Disconnected" } | ForEach-Object {
                $addrs = if ($_.DNSServer -and $_.DNSServer.ServerAddresses) { @($_.DNSServer.ServerAddresses) } else { @() }
                [PSCustomObject]@{ InterfaceAlias = $_.InterfaceAlias; DnsServers = $addrs }
            })
        }

        # Collect all unique non-placeholder DNS servers across connected interfaces and ping them simultaneously
        $allServers = New-Object System.Collections.ArrayList
        foreach ($iface in $interfaces) {
            if ($iface.DnsServers) {
                foreach ($srv in $iface.DnsServers) {
                    $isWinPlaceholder = ($srv -match '^fec0:0:0:ffff::[123]$')
                    if (-not [string]::IsNullOrWhiteSpace($srv) -and -not $isWinPlaceholder -and -not $allServers.Contains($srv)) {
                        [void]$allServers.Add($srv)
                    }
                }
            }
        }

        $pingLookup = @{}
        if ($allServers.Count -gt 0) {
            $pingResults = @(Invoke-ParallelPing -Targets @($allServers) -Count 2 -TimeoutMs 1000 -CancelFlag $CancelFlag)
            foreach ($pr in $pingResults) {
                $pingLookup[$pr.Target] = $pr
            }
        }

        $anyConfigured = $false
        foreach ($interface in $interfaces) {
            $text += "Interface: $($interface.InterfaceAlias)`r`n"
            $dnsServers = @()
            if ($interface.DnsServers) {
                $dnsServers = @($interface.DnsServers | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
            }

            $ifaceResults = New-Object System.Collections.ArrayList
            if ($dnsServers.Count -gt 0) {
                foreach ($server in $dnsServers) {
                    if ($server -match '^fec0:0:0:ffff::[123]$') {
                        [void]$ifaceResults.Add([PSCustomObject]@{
                            Server        = $server
                            IsLoopback    = $false
                            IsPlaceholder = $true
                            Success       = $false
                            RoundtripTime = $null
                        })
                        $text += " - DNS Server ${server}: SKIPPED (Windows default IPv6 placeholder)`r`n"
                        continue
                    }

                    $anyConfigured = $true
                    $pr = $pingLookup[$server]
                    $ok = ($null -ne $pr -and $pr.Success)
                    $isLoopback = ($server -eq "::1" -or $server -like "127.*")
                    $lbNote = if ($isLoopback) { " [WARNING: Loopback DNS]" } else { "" }
                    [void]$ifaceResults.Add([PSCustomObject]@{
                        Server        = $server
                        IsLoopback    = $isLoopback
                        IsPlaceholder = $false
                        Success       = $ok
                        RoundtripTime = if ($pr) { $pr.RoundtripTime } else { $null }
                    })
                    if ($ok) {
                        $text   += " - DNS Server ${server}${lbNote}: PASSED ($($pr.RoundtripTime) ms)`r`n"
                        $success = $true
                        if ($color -ne "DarkOrange") { $color = if ($isLoopback) { "DarkOrange" } else { "Green" } }
                    } else {
                        $text   += " - DNS Server ${server}${lbNote}: FAILED`r`n"
                    }
                }
            } else {
                $text += " - No DNS Servers configured`r`n"
                if (-not $anyConfigured -and -not $success) {
                    $color = "Black"
                }
            }

            [void]$dataList.Add([PSCustomObject]@{
                Interface = $interface.InterfaceAlias
                Servers   = $ifaceResults.ToArray()
            })
            $text += "`r`n"
        }
    } catch {
        $text += " - Error checking interface DNS servers: $($_.Exception.Message)`r`n"
    }

    $sw.Stop()
    $elapsedSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)
    $text = $text -replace "^DNS Servers Test per Interface:", "DNS Servers Test per Interface (${elapsedSec}s):"

    return [PSCustomObject]@{
        Name       = "DNS Servers per Interface"
        Group      = "DNS"
        Passed     = $success
        HasWarning = ($color -eq "DarkOrange")
        Skipped    = $false
        DurationMs = [int]$sw.ElapsedMilliseconds
        Data       = $dataList.ToArray()
        Lines      = @(@{ Text = $text.TrimEnd(); Color = $color })
    }
}
