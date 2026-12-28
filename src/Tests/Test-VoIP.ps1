# NetDiag v17.0 - VoIP Diagnostics: Consistent NAT (STUN), SIP ALG / Doctoring, SIPS & MOS
# Pure .NET UDP/TCP implementation (Windows PowerShell 5.1, PS7+, PS2EXE safe - zero external tools).
# Accepts optional shared $Context to reuse Latency & Jitter stats without re-pinging.

function Invoke-VoIPTest {
    param(
        [string]$SipServer = $null,
        [hashtable]$Context = $null,
        [hashtable]$CancelFlag = $null
    )

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $text       = "VoIP Diagnostics (Consistent NAT, SIP ALG & Call Quality):`r`n"
    $passed     = $true
    $hasWarning = $false
    $color      = "Green"

    # Optional SIP server override from site config (if a site config exists)
    if ([string]::IsNullOrWhiteSpace($SipServer) -and (Get-Command -Name "Get-NetDiagSiteConfig" -ErrorAction SilentlyContinue)) {
        $sc = Get-NetDiagSiteConfig
        if ($sc -and $sc.Exists -and -not [string]::IsNullOrWhiteSpace($sc.VoipSipServer)) {
            $SipServer = $sc.VoipSipServer.Trim()
        }
    }

    # Helper: determine local outbound IPv4 without transmitting packets
    $localIp = $null
    try {
        $routeProbe = New-Object System.Net.Sockets.UdpClient
        try {
            $routeProbe.Connect("1.1.1.1", 5060)
            $localIp = $routeProbe.Client.LocalEndPoint.Address.ToString()
        } finally {
            $routeProbe.Close()
        }
    } catch { }

    # Helper: RFC 5389 STUN Binding Request on a shared local UdpClient socket
    function Invoke-StunBindingOnSocket {
        param(
            [System.Net.Sockets.UdpClient]$UdpClient,
            [string]$ServerHost,
            [int]$ServerPort
        )

        $ips = @([System.Net.Dns]::GetHostAddresses($ServerHost) |
            Where-Object { $_.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork })
        if ($ips.Count -eq 0) { return $null }
        $remoteEp = New-Object System.Net.IPEndPoint($ips[0], $ServerPort)

        # Build 20-byte RFC 5389 STUN Binding Request
        $req = New-Object byte[] 20
        $req[0] = 0x00; $req[1] = 0x01           # Message Type: Binding Request (0x0001)
        $req[2] = 0x00; $req[3] = 0x00           # Message Length: 0
        $req[4] = 0x21; $req[5] = 0x12; $req[6] = 0xA4; $req[7] = 0x42  # Magic Cookie 0x2112A442
        $rng = New-Object System.Random
        $txId = New-Object byte[] 12
        $rng.NextBytes($txId)
        [Array]::Copy($txId, 0, $req, 8, 12)

        [void]$UdpClient.Send($req, $req.Length, $remoteEp)

        $fromEp = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
        $resp   = $UdpClient.Receive([ref]$fromEp)
        if (-not $resp -or $resp.Length -lt 20) { return $null }

        # Verify Binding Success Response (0x0101) and Transaction ID match
        if ($resp[0] -ne 0x01 -or $resp[1] -ne 0x01) { return $null }
        for ($i = 0; $i -lt 12; $i++) {
            if ($resp[8 + $i] -ne $txId[$i]) { return $null }
        }

        $msgLen = ([int]$resp[2] -shl 8) -bor [int]$resp[3]
        $offset = 20
        $endPos = [Math]::Min($resp.Length, 20 + $msgLen)
        $mappedIp   = $null
        $mappedPort = $null

        while (($offset + 4) -le $endPos) {
            $attrType = ([int]$resp[$offset] -shl 8) -bor [int]$resp[$offset + 1]
            $attrLen  = ([int]$resp[$offset + 2] -shl 8) -bor [int]$resp[$offset + 3]
            $valStart = $offset + 4
            if (($valStart + $attrLen) -gt $endPos) { break }

            if ($attrType -eq 0x0020 -and $attrLen -ge 8 -and $resp[$valStart + 1] -eq 0x01) {
                # XOR-MAPPED-ADDRESS (IPv4)
                $xPort = (([int]$resp[$valStart + 2] -shl 8) -bor [int]$resp[$valStart + 3]) -bxor 0x2112
                $b0 = $resp[$valStart + 4] -bxor 0x21
                $b1 = $resp[$valStart + 5] -bxor 0x12
                $b2 = $resp[$valStart + 6] -bxor 0xA4
                $b3 = $resp[$valStart + 7] -bxor 0x42
                $mappedIp   = "$b0.$b1.$b2.$b3"
                $mappedPort = $xPort
                break
            } elseif ($attrType -eq 0x0001 -and $attrLen -ge 8 -and $resp[$valStart + 1] -eq 0x01 -and -not $mappedIp) {
                # MAPPED-ADDRESS (IPv4 fallback)
                $mappedPort = ([int]$resp[$valStart + 2] -shl 8) -bor [int]$resp[$valStart + 3]
                $mappedIp   = "$($resp[$valStart + 4]).$($resp[$valStart + 5]).$($resp[$valStart + 6]).$($resp[$valStart + 7])"
            }

            $padded = $attrLen + ((4 - ($attrLen % 4)) % 4)
            $offset = $valStart + $padded
        }

        if ($mappedIp -and $null -ne $mappedPort) {
            return [PSCustomObject]@{
                Server       = "${ServerHost}:${ServerPort}"
                ExternalIP   = $mappedIp
                ExternalPort = [int]$mappedPort
            }
        }
        return $null
    }

    # ------------------------------------------------------------------
    # 1. Consistent NAT vs. Symmetric NAT Check (RFC 5389 STUN)
    # ------------------------------------------------------------------
    $stunServers = @(
        @{ Host = "stun.l.google.com";        Port = 19302 },
        @{ Host = "stun.cloudflare.com";      Port = 3478  },
        @{ Host = "stun1.l.google.com";       Port = 19302 },
        @{ Host = "stun.voip.blackberry.com"; Port = 3478  }
    )

    $stunMappings = New-Object System.Collections.ArrayList
    $natResult    = "Unknown"
    $natConsistent = $null
    $sharedUdp    = $null

    try {
        $sharedUdp = New-Object System.Net.Sockets.UdpClient(0)
        $sharedUdp.Client.ReceiveTimeout = 2000
        $localStunPort = $sharedUdp.Client.LocalEndPoint.Port

        foreach ($srv in $stunServers) {
            if ($CancelFlag -and $CancelFlag.Cancelled) { break }
            if ($stunMappings.Count -ge 2) { break }
            try {
                $m = Invoke-StunBindingOnSocket -UdpClient $sharedUdp -ServerHost $srv.Host -ServerPort $srv.Port
                if ($m) { [void]$stunMappings.Add($m) }
            } catch { }
        }

        $text += " - Consistent NAT Check (STUN from local UDP :$localStunPort):`r`n"
        if ($stunMappings.Count -ge 2) {
            $m1 = $stunMappings[0]
            $m2 = $stunMappings[1]
            $text += "   - $($m1.Server) mapped -> $($m1.ExternalIP):$($m1.ExternalPort)`r`n"
            $text += "   - $($m2.Server) mapped -> $($m2.ExternalIP):$($m2.ExternalPort)`r`n"

            if ($localIp -and $m1.ExternalIP -eq $localIp -and $m2.ExternalIP -eq $localIp) {
                $natResult     = "DirectPublicIP"
                $natConsistent = $true
                $text += "   - Result: PASSED - Direct Public IP (No NAT detected)`r`n"
            } elseif ($m1.ExternalIP -eq $m2.ExternalIP -and $m1.ExternalPort -eq $m2.ExternalPort) {
                $natResult     = "ConsistentNAT"
                $natConsistent = $true
                $text += "   - Result: PASSED - Consistent NAT (Endpoint-Independent Mapping; VoIP-friendly)`r`n"
            } else {
                $natResult     = "SymmetricNAT"
                $natConsistent = $false
                $hasWarning    = $true
                $text += "   - Result: WARNING - Symmetric / Inconsistent NAT detected!`r`n"
                $text += "     Outbound UDP port changed ($($m1.ExternalPort) vs $($m2.ExternalPort)) across destinations.`r`n"
                $text += "     Note: Symmetric NAT can cause VoIP one-way audio, dropped registrations, and failed call transfers.`r`n"
            }
        } elseif ($stunMappings.Count -eq 1) {
            $natResult = "PartialStun"
            $hasWarning = $true
            $text += "   - Only 1 STUN server responded ($($stunMappings[0].Server) -> $($stunMappings[0].ExternalIP):$($stunMappings[0].ExternalPort)); unable to compare NAT consistency.`r`n"
        } else {
            $natResult  = "StunBlocked"
            $hasWarning = $true
            $text += "   - WARNING: No STUN responses received (UDP 3478/19302 may be blocked by firewall; VoIP media/ICE may fail).`r`n"
        }
    } catch {
        $hasWarning = $true
        $text += " - Consistent NAT Check: Error ($($_.Exception.Message))`r`n"
    } finally {
        if ($sharedUdp) { try { $sharedUdp.Close() } catch { } }
    }

    # ------------------------------------------------------------------
    # 2. SIP ALG ("SIP Doctoring") Probe over UDP 5060 (RFC 3261/3581)
    #    Resolves _sip._udp.<domain> SRV records first so public SIP
    #    platforms (Linphone, SIP2SIP, iptel.org, sip5060.net) and
    #    custom enterprise SIP domains route to their real SIP proxy.
    # ------------------------------------------------------------------
    $sipTargets = New-Object System.Collections.ArrayList
    if ($SipServer) { [void]$sipTargets.Add($SipServer) }
    [void]$sipTargets.Add("sip.linphone.org")
    [void]$sipTargets.Add("sip2sip.info")
    [void]$sipTargets.Add("iptel.org")
    [void]$sipTargets.Add("sip5060.net")

    $sipAlgStatus = "Inconclusive"
    $sipAlgDetail = ""
    $sipRepliedBy = $null
    $sentinelIp   = if ($localIp) { $localIp } else { "10.254.254.1" }

    $text += " - SIP ALG / SIP Doctoring Check (UDP 5060 OPTIONS):`r`n"
    foreach ($sipDomain in ($sipTargets | Select-Object -Unique)) {
        if ($CancelFlag -and $CancelFlag.Cancelled) { break }
        $sipUdp = $null
        try {
            $targetHost = $sipDomain
            $targetPort = 5060
            try {
                $srv = Resolve-DnsName -Name "_sip._udp.$sipDomain" -Type SRV -QuickTimeout -ErrorAction SilentlyContinue |
                    Where-Object { $_.NameTarget } | Sort-Object Priority | Select-Object -First 1
                if ($srv) {
                    $targetHost = $srv.NameTarget
                    if ($srv.Port -gt 0) { $targetPort = [int]$srv.Port }
                }
            } catch { }

            $sipIps = @([System.Net.Dns]::GetHostAddresses($targetHost) |
                Where-Object { $_.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork })
            if ($sipIps.Count -eq 0) { continue }

            $sipUdp = New-Object System.Net.Sockets.UdpClient(0)
            $sipUdp.Client.ReceiveTimeout = 2000
            $sipLocalPort = $sipUdp.Client.LocalEndPoint.Port
            $branch = "z9hG4bK" + ([Guid]::NewGuid().ToString("N").Substring(0, 12))
            $callId = ([Guid]::NewGuid().ToString("N").Substring(0, 16)) + "@" + $sentinelIp
            $tag    = ([Guid]::NewGuid().ToString("N").Substring(0, 8))

            $sipMsg = (
                "OPTIONS sip:ping@$sipDomain SIP/2.0`r`n" +
                "Via: SIP/2.0/UDP ${sentinelIp}:${sipLocalPort};branch=${branch};rport`r`n" +
                "From: <sip:netdiag@${sentinelIp}>;tag=${tag}`r`n" +
                "To: <sip:ping@${sipDomain}>`r`n" +
                "Call-ID: ${callId}`r`n" +
                "CSeq: 1 OPTIONS`r`n" +
                "Contact: <sip:netdiag@${sentinelIp}:${sipLocalPort}>`r`n" +
                "Max-Forwards: 70`r`n" +
                "User-Agent: NetDiag/17.10`r`n" +
                "Content-Length: 0`r`n`r`n"
            )
            $bytes = [System.Text.Encoding]::ASCII.GetBytes($sipMsg)
            $ep    = New-Object System.Net.IPEndPoint($sipIps[0], $targetPort)
            [void]$sipUdp.Send($bytes, $bytes.Length, $ep)

            $rxEp  = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
            $rxBuf = $sipUdp.Receive([ref]$rxEp)
            if ($rxBuf -and $rxBuf.Length -gt 0) {
                $rxText = [System.Text.Encoding]::ASCII.GetString($rxBuf)
                $sipRepliedBy = "${sipDomain} (${targetHost}:${targetPort})"
                $viaMatch = [regex]::Match($rxText, '(?im)^Via:\s*SIP/2\.0/UDP\s+([^\s;]+)')
                if ($viaMatch.Success) {
                    $echoSentBy     = $viaMatch.Groups[1].Value.Trim()
                    $expectedSentBy = "${sentinelIp}:${sipLocalPort}"
                    $echoHost       = ($echoSentBy -split ':')[0]

                    if ($echoHost -ne $sentinelIp) {
                        $sipAlgStatus = "Detected"
                        $hasWarning   = $true
                        $sipAlgDetail = "Sent Via '$expectedSentBy' -> Echoed Via '$echoSentBy' (header rewritten by router/firewall!)"
                        $text += "   - WARNING: SIP ALG / SIP Doctoring DETECTED via $sipRepliedBy!`r`n"
                        $text += "     $sipAlgDetail`r`n"
                        $text += "     Recommendation: Disable SIP ALG on the router/firewall or use SIP over TLS (TCP 5061).`r`n"
                    } else {
                        $sipAlgStatus = "NotDetected"
                        $sipAlgDetail = "Via header preserved intact ('$echoSentBy') via $sipRepliedBy"
                        $text += "   - Result: PASSED - SIP ALG NOT detected ($sipAlgDetail)`r`n"
                    }
                    break
                }
            }
        } catch {
            # Try next fallback SIP responder
        } finally {
            if ($sipUdp) { try { $sipUdp.Close() } catch { } }
        }
    }

    if ($sipAlgStatus -eq "Inconclusive") {
        $text += "   - Result: INCONCLUSIVE (No UDP 5060 reply from test SIP servers; firewall may block unsolicited UDP 5060 or server busy).`r`n"
    }

    # Test SIPS / TLS (TCP 5061) reachability as encrypted SIP alternative
    $sipsTargetHost = if ($SipServer) { $SipServer } else { "sip.linphone.org" }
    $sipsOpen = $false
    try {
        $tcpRes = @(Invoke-ParallelTcpConnect -Targets @(@{ Host = $sipsTargetHost; Port = 5061; Name = "SIPS-TLS" }) -TimeoutMs 2500 -CancelFlag $CancelFlag)
        if ($tcpRes.Count -gt 0 -and $tcpRes[0].Connected) {
            $sipsOpen = $true
            $text += " - Encrypted SIP (TCP 5061 / SIPS to $sipsTargetHost): PASSED ($($tcpRes[0].RoundtripMs) ms)`r`n"
        } else {
            $text += " - Encrypted SIP (TCP 5061 / SIPS to $sipsTargetHost): Closed/Blocked`r`n"
        }
    } catch { }

    # ------------------------------------------------------------------
    # 3. VoIP Call Quality Estimate (ITU-T G.107 E-Model MOS)
    # ------------------------------------------------------------------
    $avgRtt = $null; $jitter = $null; $lossPct = $null; $mosSource = "Live probe"
    if ($Context -and $Context.ContainsKey("LatencyStats") -and $Context.LatencyStats) {
        $wanStat = @($Context.LatencyStats | Where-Object { $_.Role -eq "WAN" } | Select-Object -First 1)
        if ($wanStat.Count -gt 0 -and $null -ne $wanStat[0].AvgNumeric) {
            $avgRtt    = [double]$wanStat[0].AvgNumeric
            $jitter    = if ($null -ne $wanStat[0].JitterNumeric) { [double]$wanStat[0].JitterNumeric } else { 0.0 }
            $lossPct   = [double]$wanStat[0].LossNumeric
            $mosSource = "Reused from Latency & Jitter"
        }
    }

    if ($null -eq $avgRtt) {
        $rtts = New-Object System.Collections.ArrayList
        $sent = 6
        for ($k = 1; $k -le $sent; $k++) {
            if ($CancelFlag -and $CancelFlag.Cancelled) { break }
            $p = New-Object System.Net.NetworkInformation.Ping
            try {
                $r = $p.Send("1.1.1.1", 1000)
                if ($r -and $r.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) {
                    [void]$rtts.Add([double]$r.RoundtripTime)
                }
            } catch { } finally { $p.Dispose() }
            if ($k -lt $sent) { Start-Sleep -Milliseconds 60 }
        }
        $lossPct = [Math]::Round((($sent - $rtts.Count) / $sent) * 100, 1)
        if ($rtts.Count -gt 0) {
            $avgRtt = ($rtts | Measure-Object -Average).Average
            $dSum   = 0.0
            for ($j = 1; $j -lt $rtts.Count; $j++) { $dSum += [Math]::Abs($rtts[$j] - $rtts[$j - 1]) }
            $jitter = if ($rtts.Count -gt 1) { $dSum / ($rtts.Count - 1) } else { 0.0 }
        }
    }

    $mos = $null
    if ($null -ne $avgRtt) {
        $effLat = ($avgRtt / 2.0) + ($jitter * 2.0) + 10.0
        $rFactor = if ($effLat -lt 160.0) { 93.2 - ($effLat / 40.0) } else { 93.2 - (($effLat - 120.0) / 10.0) }
        $rFactor = $rFactor - ($lossPct * 2.5)
        $rFactor = [Math]::Max(0.0, [Math]::Min(100.0, $rFactor))
        $mosRaw  = 1.0 + (0.035 * $rFactor) + ($rFactor * ($rFactor - 60.0) * (100.0 - $rFactor) * 0.000007)
        $mos     = [Math]::Round([Math]::Max(1.0, [Math]::Min(4.5, $mosRaw)), 2)

        $mosQuality = if ($mos -ge 4.0) { "Good (Toll Quality)" } elseif ($mos -ge 3.6) { "Acceptable" } else { "Poor (Degraded Voice)" }
        if ($mos -lt 3.6) { $hasWarning = $true }
        $text += " - Estimated VoIP Call Quality ($mosSource): MOS $mos / 4.5 - $mosQuality (Avg $([Math]::Round($avgRtt,1))ms, Jitter $([Math]::Round($jitter,1))ms, Loss $lossPct%)`r`n"
    } else {
        $hasWarning = $true
        $passed     = $false
        $text += " - Estimated VoIP Call Quality: FAILED (WAN unreachable for latency/jitter probe)`r`n"
    }

    $sw.Stop()
    $elapsedSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)
    $text = $text -replace "^VoIP Diagnostics", "VoIP Diagnostics (${elapsedSec}s) -"

    $color = if (-not $passed) { "Red" } elseif ($hasWarning) { "DarkOrange" } else { "Green" }

    return [PSCustomObject]@{
        Name       = "VoIP (NAT & SIP ALG)"
        Group      = "Advanced"
        Passed     = $passed
        HasWarning = $hasWarning
        Skipped    = $false
        DurationMs = [int]$sw.ElapsedMilliseconds
        Data       = [PSCustomObject]@{
            NatResult     = $natResult
            NatConsistent = $natConsistent
            StunMappings  = $stunMappings.ToArray()
            SipAlgStatus  = $sipAlgStatus
            SipAlgDetail  = $sipAlgDetail
            SipServer     = $sipRepliedBy
            Sips5061Open  = $sipsOpen
            EstimatedMOS  = $mos
        }
        Lines      = @(@{ Text = $text.TrimEnd(); Color = $color })
    }
}
