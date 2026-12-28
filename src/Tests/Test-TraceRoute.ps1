# NetDiag v17.0 - Fast Parallel PathPing / Traceroute Test
# Runs 3 concurrent passes across TTL 1..MaxHops to show per-hop Packet Loss %, Avg RTT, and parallel rDNS
# in ~2-3 seconds, and publishes structured hops into $Context.TracerouteHops for downstream CGNAT analysis.

function Invoke-TraceRouteTest {
    param(
        [string]$Target = "1.1.1.1",
        [int]$MaxHops = 20,
        [int]$Passes = 3,
        [int]$TimeoutMs = 1200,
        [hashtable]$Context = $null,
        [hashtable]$CancelFlag = $null
    )

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $text    = "Parallel PathPing / Traceroute ($Target, $Passes passes, max $MaxHops hops):`r`n"
    $reached = $false
    $hopRows = New-Object System.Collections.ArrayList
    $structuredHops = New-Object System.Collections.ArrayList

    try {
        # Resolve target once so all TTL probes use the same IPv4 destination
        $destIp = $Target
        try {
            $addrs = [System.Net.Dns]::GetHostAddresses($Target) |
                Where-Object { $_.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork }
            if ($addrs) { $destIp = ($addrs | Select-Object -First 1).ToString() }
        } catch { }

        $buffer  = New-Object byte[] 32
        $hopData = @{}
        for ($ttl = 1; $ttl -le $MaxHops; $ttl++) {
            $hopData[$ttl] = [PSCustomObject]@{
                Hop      = $ttl
                IPs      = New-Object System.Collections.ArrayList
                Rtts     = New-Object System.Collections.ArrayList
                Sent     = 0
                Received = 0
                Reached  = $false
            }
        }

        $destHop = $MaxHops

        for ($pass = 1; $pass -le $Passes; $pass++) {
            if ($CancelFlag -and $CancelFlag.Cancelled) { break }
            $maxForPass = if ($reached) { $destHop } else { $MaxHops }
            $probeJobs  = New-Object System.Collections.ArrayList

            for ($ttl = 1; $ttl -le $maxForPass; $ttl++) {
                $ping  = New-Object System.Net.NetworkInformation.Ping
                $opts  = New-Object System.Net.NetworkInformation.PingOptions($ttl, $true)
                $hopSw = [System.Diagnostics.Stopwatch]::StartNew()
                try {
                    $task = $ping.SendPingAsync($destIp, $TimeoutMs, $buffer, $opts)
                    [void]$probeJobs.Add([PSCustomObject]@{ TTL = $ttl; Ping = $ping; Task = $task; Stopwatch = $hopSw })
                } catch {
                    $hopSw.Stop()
                    $ping.Dispose()
                    [void]$probeJobs.Add([PSCustomObject]@{ TTL = $ttl; Ping = $null; Task = $null; Stopwatch = $hopSw })
                }
            }

            foreach ($job in $probeJobs) {
                $hd = $hopData[$job.TTL]
                $hd.Sent++
                try {
                    if ($job.Task) {
                        $reply = $job.Task.GetAwaiter().GetResult()
                        $job.Stopwatch.Stop()
                        if ($reply) {
                            $isHit = ($reply.Status -eq [System.Net.NetworkInformation.IPStatus]::Success -or
                                      $reply.Status -eq [System.Net.NetworkInformation.IPStatus]::TtlExpired)
                            if ($isHit) {
                                $hd.Received++
                                $rtt = if ($reply.RoundtripTime -gt 0) { [int]$reply.RoundtripTime } else { [int]$job.Stopwatch.ElapsedMilliseconds }
                                [void]$hd.Rtts.Add($rtt)
                                if ($reply.Address -and $reply.Address.ToString() -ne "0.0.0.0") {
                                    $ipStr = $reply.Address.ToString()
                                    if (-not $hd.IPs.Contains($ipStr)) { [void]$hd.IPs.Add($ipStr) }
                                }
                                if ($reply.Status -eq [System.Net.NetworkInformation.IPStatus]::Success -and $job.TTL -le $destHop) {
                                    $destHop    = $job.TTL
                                    $reached    = $true
                                    $hd.Reached = $true
                                }
                            }
                        }
                    }
                } catch {
                    $job.Stopwatch.Stop()
                } finally {
                    if ($job.Ping) { try { $job.Ping.Dispose() } catch { } }
                }
            }
        }

        # Determine display cutoff
        $cutoff = $destHop
        if (-not $reached) {
            $lastResponder = 0
            for ($ttl = 1; $ttl -le $MaxHops; $ttl++) {
                if ($hopData[$ttl].IPs.Count -gt 0) { $lastResponder = $ttl }
            }
            $cutoff = [Math]::Min($MaxHops, $lastResponder + 2)
        }

        # Parallel reverse-DNS for all responding hops (capped at 700ms total)
        $uniqueIps = New-Object System.Collections.ArrayList
        for ($ttl = 1; $ttl -le $cutoff; $ttl++) {
            if ($hopData[$ttl].IPs.Count -gt 0) {
                $primaryIp = $hopData[$ttl].IPs[0]
                if (-not $uniqueIps.Contains($primaryIp)) { [void]$uniqueIps.Add($primaryIp) }
            }
        }
        $rdnsTasks = @{}
        foreach ($ip in $uniqueIps) {
            try { $rdnsTasks[$ip] = [System.Net.Dns]::GetHostEntryAsync($ip) } catch { }
        }
        $rdnsSw    = [System.Diagnostics.Stopwatch]::StartNew()
        $rdnsNames = @{}
        foreach ($ip in $rdnsTasks.Keys) {
            try {
                $rem = [Math]::Max(0, 700 - [int]$rdnsSw.ElapsedMilliseconds)
                if ($rdnsTasks[$ip].Wait($rem) -and -not $rdnsTasks[$ip].IsFaulted) {
                    $hn = $rdnsTasks[$ip].Result.HostName
                    if ($hn -and $hn -ne $ip) { $rdnsNames[$ip] = $hn }
                }
            } catch { }
        }

        for ($ttl = 1; $ttl -le $cutoff; $ttl++) {
            $hd        = $hopData[$ttl]
            $primaryIp = if ($hd.IPs.Count -gt 0) { $hd.IPs[0] } else { "*" }
            $lossPct   = if ($hd.Sent -gt 0) { [Math]::Round((($hd.Sent - $hd.Received) / $hd.Sent) * 100, 0) } else { 100 }
            $avgRtt    = if ($hd.Rtts.Count -gt 0) { [int][Math]::Round(($hd.Rtts | Measure-Object -Average).Average) } else { $null }

            $hostLabel = if ($primaryIp -eq "*") {
                "*"
            } elseif ($rdnsNames.ContainsKey($primaryIp)) {
                "$($rdnsNames[$primaryIp]) [$primaryIp]"
            } else {
                $primaryIp
            }

            [void]$structuredHops.Add([PSCustomObject]@{
                Hop     = $ttl
                IP      = $primaryIp
                LossPct = $lossPct
                AvgRtt  = $avgRtt
                Host    = if ($rdnsNames.ContainsKey($primaryIp)) { $rdnsNames[$primaryIp] } else { $null }
            })

            [void]$hopRows.Add([PSCustomObject]@{
                Hop        = $ttl
                "Loss"     = "${lossPct}%"
                "Avg RTT"  = if ($null -ne $avgRtt) { "$avgRtt ms" } else { "Timed out" }
                Endpoint   = $hostLabel
            })
        }

        # Share hop list with Phase 3 (e.g., CGNAT detection) if running in a shared context
        if ($Context) {
            $Context["TracerouteHops"] = $structuredHops.ToArray()
        }

        $table = ($hopRows | Format-Table Hop, Loss, "Avg RTT", Endpoint -AutoSize | Out-String -Width 120).Trim()
        $text += "$table`r`n"
        if ($reached) {
            $text += "Destination $Target ($destIp) reached in $destHop hop(s).`r`n"
        } else {
            $text += "Destination $Target ($destIp) was NOT reached within $MaxHops hops.`r`n"
        }
    } catch {
        $text += " - Traceroute error: $($_.Exception.Message)`r`n"
    }

    $sw.Stop()
    $elapsedSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)
    $text = $text -replace "^Parallel PathPing / Traceroute", "Parallel PathPing / Traceroute (${elapsedSec}s) -"
    $color = if ($reached) { "Green" } else { "Red" }

    return [PSCustomObject]@{
        Name       = "Traceroute / PathPing"
        Group      = "GateWay"
        Passed     = $reached
        HasWarning = $false
        Skipped    = $false
        DurationMs = [int]$sw.ElapsedMilliseconds
        Data       = [PSCustomObject]@{
            Target  = $Target
            Reached = $reached
            Hops    = $structuredHops.ToArray()
        }
        Lines      = @(@{ Text = $text.TrimEnd(); Color = $color })
    }
}
