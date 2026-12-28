# NetDiag v16.1 - Local DNS & Active Directory Test (UI-free modular test)

function Invoke-LocalDNSTest {
    param(
        [hashtable]$Context = $null,
        [hashtable]$CancelFlag = $null
    )

    $sw      = [System.Diagnostics.Stopwatch]::StartNew()
    $success = $false
    $color   = "Red"
    $text    = "Local DNS Resolution Test:`r`n"
    $data    = [PSCustomObject]@{
        LocalhostPassed   = $false
        InterfaceDns      = @()
        Domain            = $null
        DomainJoined      = $false
        DomainControllers = @()
    }

    # 1. Test localhost resolution
    try {
        $localHost = [System.Net.Dns]::GetHostEntry("localhost")
        if ($localHost) {
            $data.LocalhostPassed = $true
            $text   += " - localhost resolution: PASSED`r`n"
            $success = $true
            $color   = "Green"
        } else {
            $text   += " - localhost resolution: FAILED`r`n"
        }
    } catch {
        $text += " - localhost resolution: FAILED`r`n   Error: $($_.Exception.Message)`r`n"
    }

    # 2. Test local NIC DNS servers in parallel
    try {
        $interfaces = if ($Context -and $Context.ContainsKey("IPConfigurations")) {
            @($Context.IPConfigurations)
        } else {
            @(Get-NetIPConfiguration -ErrorAction Stop | ForEach-Object {
                $addrs = if ($_.DNSServer -and $_.DNSServer.ServerAddresses) { @($_.DNSServer.ServerAddresses) } else { @() }
                [PSCustomObject]@{ InterfaceAlias = $_.InterfaceAlias; DnsServers = $addrs }
            })
        }
        $dnsQueries = New-Object System.Collections.ArrayList
        $ifaceOrder = New-Object System.Collections.ArrayList

        foreach ($interface in $interfaces) {
            $dnsServers = @()
            if ($interface.DnsServers) {
                $dnsServers = @($interface.DnsServers | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
            }
            if ($dnsServers.Count -gt 0) {
                [void]$ifaceOrder.Add([PSCustomObject]@{
                    Alias   = $interface.InterfaceAlias
                    Servers = $dnsServers
                })
                foreach ($dns in $dnsServers) {
                    if ($dns -match '^fec0:0:0:ffff::[123]$') { continue }
                    $label = "$($interface.InterfaceAlias)|$dns"
                    [void]$dnsQueries.Add([PSCustomObject]@{
                        Label        = $label
                        Name         = "localhost"
                        Server       = $dns
                        Type         = $null
                        QuickTimeout = $true
                        DnsOnly      = $false
                    })
                }
            }
        }

        $queryLookup = @{}
        if ($dnsQueries.Count -gt 0) {
            $dnsResults = @(Invoke-ParallelDnsResolve -Queries @($dnsQueries) -MaxThreads 6 -CancelFlag $CancelFlag)
            foreach ($dr in $dnsResults) {
                $queryLookup[$dr.Label] = $dr
            }
        }

        $ifaceData = New-Object System.Collections.ArrayList
        $hasLoopbackWarning = $false
        foreach ($ifaceEntry in $ifaceOrder) {
            $text += " - Interface $($ifaceEntry.Alias) DNS:`r`n"
            foreach ($dns in $ifaceEntry.Servers) {
                if ($dns -match '^fec0:0:0:ffff::[123]$') {
                    [void]$ifaceData.Add([PSCustomObject]@{
                        Interface     = $ifaceEntry.Alias
                        Server        = $dns
                        IsLoopback    = $false
                        IsPlaceholder = $true
                        Success       = $false
                        Error         = $null
                    })
                    $text += "   - DNS Server ${dns}: SKIPPED (Windows default IPv6 placeholder)`r`n"
                    continue
                }

                $label = "$($ifaceEntry.Alias)|$dns"
                $dr = $queryLookup[$label]
                $ok = ($null -ne $dr -and $dr.Success)
                $isLoopback = ($dns -eq "::1" -or $dns -like "127.*")
                [void]$ifaceData.Add([PSCustomObject]@{
                    Interface     = $ifaceEntry.Alias
                    Server        = $dns
                    IsLoopback    = $isLoopback
                    IsPlaceholder = $false
                    Success       = $ok
                    Error         = if ($dr) { $dr.ErrorMessage } else { $null }
                })
                if ($isLoopback) {
                    $hasLoopbackWarning = $true
                    $text += "   - WARNING: Loopback DNS Server ${dns} detected -> DNS Resolution: $ok`r`n"
                    if ($ok) { $success = $true }
                } elseif ($ok) {
                    $text   += "   - DNS Server ${dns}: PASSED`r`n"
                    $success = $true
                    $color   = "Green"
                } else {
                    $errInfo = if ($dr -and $dr.ErrorMessage) { " (Error: $($dr.ErrorMessage))" } else { "" }
                    $text   += "   - DNS Server ${dns}: FAILED${errInfo}`r`n"
                }
            }
        }
        $data.InterfaceDns = $ifaceData.ToArray()
        if ($hasLoopbackWarning -and $success) { $color = "DarkOrange" }
    } catch {
        $text += " - Interface DNS enumeration failed: $($_.Exception.Message)`r`n"
    }

    # 3. Check Windows hosts file for custom overrides
    try {
        $hostsPath = Join-Path $env:WINDIR "System32\drivers\etc\hosts"
        if (Test-Path -Path $hostsPath) {
            $customHosts = @(Get-Content -Path $hostsPath -ErrorAction SilentlyContinue | Where-Object {
                $trimmed = $_.Trim()
                $trimmed.Length -gt 0 -and -not $trimmed.StartsWith("#") -and ($trimmed -notmatch '^(127\.0\.0\.1|::1)\s+localhost(\s|$)')
            })
            if ($customHosts.Count -gt 0) {
                $text += " - Hosts File Overrides: WARNING ($($customHosts.Count) custom entry/entries found)`r`n"
                foreach ($entryLine in ($customHosts | Select-Object -First 5)) {
                    $text += "   - $($entryLine.Trim())`r`n"
                }
                if ($success) { $color = "DarkOrange" }
            } else {
                $text += " - Hosts File Overrides: None (clean)`r`n"
            }
        }
    } catch { }

    # 4. Test Active Directory domain if joined (with parallel DC pings)
    try {
        $domain = if ($Context -and $Context.ContainsKey("Domain")) {
            $Context.Domain
        } else {
            $cs = $null
            try { $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop } catch { $cs = Get-WmiObject -Class Win32_ComputerSystem -ErrorAction Stop }
            if ($cs) { $cs.Domain } else { $null }
        }
        $data.Domain = $domain

        if ($domain -and $domain -ne "WORKGROUP") {
            $data.DomainJoined = $true
            $text += " - Active Directory Domain Test ($domain):`r`n"
            $domainControllers = @(Resolve-DnsName -Name $domain -Type SRV -ErrorAction SilentlyContinue | Where-Object { $_.NameTarget })
            if ($domainControllers.Count -gt 0) {
                $text   += "   - Domain DNS Resolution: PASSED`r`n"
                $success = $true
                if ($color -ne "DarkOrange") { $color = "Green" }

                $dcTargets = @($domainControllers | ForEach-Object { $_.NameTarget } | Select-Object -Unique)
                $dcPings   = @(Invoke-ParallelPing -Targets $dcTargets -Count 2 -TimeoutMs 1000 -CancelFlag $CancelFlag)
                $data.DomainControllers = $dcPings
                foreach ($dp in $dcPings) {
                    if ($dp.Success) {
                        $text += "   - DC $($dp.Target): Ping PASSED ($($dp.RoundtripTime) ms)`r`n"
                    } else {
                        $text += "   - DC $($dp.Target): Ping FAILED`r`n"
                    }
                }
            } else {
                $text += "   - Domain DNS Resolution: FAILED`r`n"
            }
        } else {
            $text += " - Active Directory Test: SKIPPED (Not domain-joined)`r`n"
            if (-not $success) { $color = "Blue" }
        }
    } catch {
        $text += " - Active Directory Test: FAILED (Error: $($_.Exception.Message))`r`n"
    }

    $sw.Stop()
    $elapsedSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)
    $text = $text -replace "^Local DNS Resolution Test:", "Local DNS Resolution Test (${elapsedSec}s):"

    return [PSCustomObject]@{
        Name       = "Local DNS"
        Group      = "DNS"
        Passed     = $success
        HasWarning = ($color -eq "DarkOrange")
        Skipped    = $false
        DurationMs = [int]$sw.ElapsedMilliseconds
        Data       = $data
        Lines      = @(@{ Text = $text.TrimEnd(); Color = $color })
    }
}
