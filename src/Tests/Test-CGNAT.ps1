# NetDiag v17.0 - Carrier-Grade NAT (CGNAT) & Double-NAT Detection Test
# Detects RFC 6598 (100.64.0.0/10) shared address space and Double-NAT on local NICs or early hops.
# By design, CGNAT / Double-NAT raises a WARNING (Passed = $true, HasWarning = $true), NOT a failure,
# noting that ISP CGNAT can disrupt SSL VPN / IPsec VPN connections and inbound remote access.

function Invoke-CGNATTest {
    param(
        [hashtable]$Context = $null,
        [hashtable]$CancelFlag = $null
    )

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $text          = "CGNAT & Double-NAT Detection Test:`r`n"
    $cgnatDetected = $false
    $doubleNat     = $false
    $findings      = New-Object System.Collections.ArrayList

    function Get-IPv4Scope {
        param([string]$IpStr)
        $ip = $null
        if (-not [System.Net.IPAddress]::TryParse($IpStr, [ref]$ip)) { return "Invalid" }
        if ($ip.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) { return "Other" }
        $b = $ip.GetAddressBytes()
        if ($b[0] -eq 100 -and $b[1] -ge 64 -and $b[1] -le 127) { return "CGNAT" }
        if ($b[0] -eq 10) { return "Private" }
        if ($b[0] -eq 172 -and $b[1] -ge 16 -and $b[1] -le 31) { return "Private" }
        if ($b[0] -eq 192 -and $b[1] -eq 168) { return "Private" }
        if ($b[0] -eq 127 -or ($b[0] -eq 169 -and $b[1] -eq 254)) { return "LocalSpecial" }
        return "Public"
    }

    # 1. Check active local IPv4 addresses for direct RFC 6598 CGNAT assignment
    try {
        $upIndices = @()
        if ($Context -and $Context.ContainsKey("UpAdapters") -and $Context.UpAdapters) {
            $upIndices = @($Context.UpAdapters | ForEach-Object { $_.ifIndex })
        } else {
            $upIndices = @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq "Up" } | ForEach-Object { $_.ifIndex })
        }

        foreach ($idx in $upIndices) {
            $addrs = @(Get-NetIPAddress -InterfaceIndex $idx -AddressFamily IPv4 -ErrorAction SilentlyContinue)
            foreach ($a in $addrs) {
                $scope = Get-IPv4Scope -IpStr $a.IPAddress
                if ($scope -eq "CGNAT") {
                    $cgnatDetected = $true
                    $msg = "Local interface ($($a.InterfaceAlias)) has RFC 6598 CGNAT IP: $($a.IPAddress)"
                    [void]$findings.Add($msg)
                    $text += " - WARNING: $msg`r`n"
                }
            }
        }
    } catch { }

    # 2. Inspect early traceroute hops (reuse Context.TracerouteHops if already run in Phase 2!)
    $hops = @()
    $hopSource = "Reused from Traceroute"
    if ($Context -and $Context.ContainsKey("TracerouteHops") -and $Context.TracerouteHops) {
        $hops = @($Context.TracerouteHops)
    } else {
        $hopSource = "Quick TTL 1..6 probe"
        $buffer = New-Object byte[] 32
        $jobs   = New-Object System.Collections.ArrayList
        for ($ttl = 1; $ttl -le 6; $ttl++) {
            if ($CancelFlag -and $CancelFlag.Cancelled) { break }
            $p = New-Object System.Net.NetworkInformation.Ping
            $o = New-Object System.Net.NetworkInformation.PingOptions($ttl, $true)
            try {
                $t = $p.SendPingAsync("1.1.1.1", 1200, $buffer, $o)
                [void]$jobs.Add([PSCustomObject]@{ Hop = $ttl; Ping = $p; Task = $t })
            } catch {
                $p.Dispose()
            }
        }
        $collected = New-Object System.Collections.ArrayList
        foreach ($j in $jobs) {
            $ipStr = "*"
            try {
                $r = $j.Task.GetAwaiter().GetResult()
                if ($r -and $r.Address -and $r.Address.ToString() -ne "0.0.0.0") {
                    $ipStr = $r.Address.ToString()
                }
            } catch { } finally {
                if ($j.Ping) { try { $j.Ping.Dispose() } catch { } }
            }
            [void]$collected.Add([PSCustomObject]@{ Hop = $j.Hop; IP = $ipStr })
        }
        $hops = $collected.ToArray()
    }

    $earlyHops = @($hops | Where-Object { $_.Hop -le 6 -and $_.IP -and $_.IP -ne "*" })
    $privateHops = New-Object System.Collections.ArrayList
    $sawPublic   = $false

    $text += " - Path Inspection ($hopSource, $($earlyHops.Count) responding early hop(s)):`r`n"
    foreach ($h in $earlyHops) {
        $scope = Get-IPv4Scope -IpStr $h.IP
        $text += "   - Hop $($h.Hop): $($h.IP) [$scope]`r`n"
        if ($scope -eq "CGNAT") {
            $cgnatDetected = $true
            [void]$findings.Add("RFC 6598 CGNAT hop detected at Hop $($h.Hop) ($($h.IP))")
        } elseif ($scope -eq "Private" -and -not $sawPublic) {
            [void]$privateHops.Add($h)
        } elseif ($scope -eq "Public") {
            $sawPublic = $true
        }
    }

    if ($privateHops.Count -ge 2) {
        $doubleNat = $true
        $hopDesc = ($privateHops | ForEach-Object { "Hop $($_.Hop) ($($_.IP))" }) -join " -> "
        [void]$findings.Add("Multiple private RFC 1918 hops detected before public internet: $hopDesc (Double-NAT or ISP private-space CGNAT)")
    }

    $hasWarning = ($cgnatDetected -or $doubleNat)
    if ($cgnatDetected) {
        $text += " - WARNING: ISP Carrier-Grade NAT (CGNAT / RFC 6598 100.64.0.0/10) detected!`r`n"
        $text += "   Note: When used by ISPs, CGNAT can disrupt SSL VPN / IPsec VPN connections, port forwarding, and inbound remote access.`r`n"
        $text += "   (Informational warning only - general internet connectivity is unaffected.)`r`n"
    } elseif ($doubleNat) {
        $text += " - WARNING: Double-NAT / Private-Space Upstream NAT detected ($($privateHops.Count) private hops before public internet).`r`n"
        $text += "   Note: Double-NAT or ISP CGNAT can disrupt SSL VPN / IPsec VPN tunnels and inbound port forwarding.`r`n"
    } else {
        $text += " - Result: PASSED - No CGNAT (100.64.0.0/10) or Double-NAT detected on tested path.`r`n"
    }

    $sw.Stop()
    $elapsedSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)
    $text = $text -replace "^CGNAT & Double-NAT Detection Test:", "CGNAT & Double-NAT Detection Test (${elapsedSec}s):"

    # Warning ONLY, never a hard failure
    $color = if ($hasWarning) { "DarkOrange" } else { "Green" }

    return [PSCustomObject]@{
        Name       = "CGNAT Detection"
        Group      = "External"
        Passed     = $true
        HasWarning = $hasWarning
        Skipped    = $false
        DurationMs = [int]$sw.ElapsedMilliseconds
        Data       = [PSCustomObject]@{
            CGNATDetected     = $cgnatDetected
            DoubleNatDetected = $doubleNat
            Findings          = $findings.ToArray()
            InspectedHops     = $earlyHops
        }
        Lines      = @(@{ Text = $text.TrimEnd(); Color = $color })
    }
}
