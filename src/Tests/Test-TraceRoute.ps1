# NetDiag v16.2 - Fast Parallel Traceroute Test (UI-free modular test)
# Fires TTL 1..MaxHops ICMP probes concurrently and performs parallel reverse DNS on responding hops.

function Invoke-TraceRouteTest {
    param(
        [string]$Target = "1.1.1.1",
        [int]$MaxHops = 20,
        [int]$TimeoutMs = 1500,
        [hashtable]$CancelFlag = $null
    )

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $text = "Parallel Traceroute Test ($Target, max $MaxHops hops):`r`n"
    $reached = $false
    $hopRows = New-Object System.Collections.ArrayList

    try {
        # Resolve target once so all TTL probes use the same destination IP
        $destIp = $Target
        try {
            $addrs = [System.Net.Dns]::GetHostAddresses($Target) | Where-Object { $_.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork }
            if ($addrs) { $destIp = ($addrs | Select-Object -First 1).ToString() }
        } catch { }

        $buffer = New-Object byte[] 32
        $probeJobs = New-Object System.Collections.ArrayList

        # Launch TTL 1..MaxHops simultaneously
        for ($ttl = 1; $ttl -le $MaxHops; $ttl++) {
            if ($CancelFlag -and $CancelFlag.Cancelled) { break }
            $ping = New-Object System.Net.NetworkInformation.Ping
            $opts = New-Object System.Net.NetworkInformation.PingOptions($ttl, $true)
            $hopSw = [System.Diagnostics.Stopwatch]::StartNew()
            try {
                $task = $ping.SendPingAsync($destIp, $TimeoutMs, $buffer, $opts)
                [void]$probeJobs.Add([PSCustomObject]@{
                    TTL       = $ttl
                    Ping      = $ping
                    Task      = $task
                    Stopwatch = $hopSw
                    Error     = $null
                })
            } catch {
                $hopSw.Stop()
                $ping.Dispose()
                [void]$probeJobs.Add([PSCustomObject]@{
                    TTL       = $ttl
                    Ping      = $null
                    Task      = $null
                    Stopwatch = $hopSw
                    Error     = $_.Exception.Message
                })
            }
        }

        $rawHops = New-Object System.Collections.ArrayList
        $destHop = $MaxHops
        foreach ($job in $probeJobs) {
            $hopIp  = "*"
            $status = "TimedOut"
            $rtt    = $null
            try {
                if ($job.Task) {
                    $reply = $job.Task.GetAwaiter().GetResult()
                    $job.Stopwatch.Stop()
                    if ($reply) {
                        $status = $reply.Status.ToString()
                        if ($reply.Address -and $reply.Address.ToString() -ne "0.0.0.0") {
                            $hopIp = $reply.Address.ToString()
                        }
                        if ($reply.Status -eq [System.Net.NetworkInformation.IPStatus]::Success -or
                            $reply.Status -eq [System.Net.NetworkInformation.IPStatus]::TtlExpired) {
                            $rtt = if ($reply.RoundtripTime -gt 0) { [int]$reply.RoundtripTime } else { [int]$job.Stopwatch.ElapsedMilliseconds }
                        }
                        if ($reply.Status -eq [System.Net.NetworkInformation.IPStatus]::Success -and $job.TTL -lt $destHop) {
                            $destHop = $job.TTL
                            $reached = $true
                        }
                    }
                }
            } catch {
                $job.Stopwatch.Stop()
                $status = "Error"
            } finally {
                if ($job.Ping) { try { $job.Ping.Dispose() } catch { } }
            }

            [void]$rawHops.Add([PSCustomObject]@{
                Hop    = $job.TTL
                IP     = $hopIp
                Status = $status
                RTT    = $rtt
            })
        }

        # Trim hops beyond destination (or trailing consecutive timeouts after last responder)
        $trimmed = @($rawHops | Where-Object { $_.Hop -le $destHop })
        if (-not $reached) {
            $lastResponder = 0
            foreach ($h in $trimmed) {
                if ($h.IP -ne "*") { $lastResponder = $h.Hop }
            }
            $cutoff = [Math]::Min($MaxHops, $lastResponder + 2)
            $trimmed = @($trimmed | Where-Object { $_.Hop -le $cutoff })
        }

        # Parallel reverse-DNS lookup for responding hop IPs (capped so rDNS never slows down trace)
        $uniqueIps = @($trimmed | Where-Object { $_.IP -ne "*" } | ForEach-Object { $_.IP } | Select-Object -Unique)
        $rdnsTasks = @{}
        foreach ($ip in $uniqueIps) {
            try { $rdnsTasks[$ip] = [System.Net.Dns]::GetHostEntryAsync($ip) } catch { }
        }
        $rdnsDeadline = [System.Diagnostics.Stopwatch]::StartNew()
        $rdnsNames = @{}
        foreach ($ip in $rdnsTasks.Keys) {
            try {
                $rem = [Math]::Max(0, 800 - [int]$rdnsDeadline.ElapsedMilliseconds)
                if ($rdnsTasks[$ip].Wait($rem) -and -not $rdnsTasks[$ip].IsFaulted) {
                    $hn = $rdnsTasks[$ip].Result.HostName
                    if ($hn -and $hn -ne $ip) { $rdnsNames[$ip] = $hn }
                }
            } catch { }
        }

        foreach ($h in $trimmed) {
            $hostLabel = if ($h.IP -eq "*") {
                "*"
            } elseif ($rdnsNames.ContainsKey($h.IP)) {
                "$($rdnsNames[$h.IP]) [$($h.IP)]"
            } else {
                $h.IP
            }
            $rttLabel = if ($null -ne $h.RTT) { "$($h.RTT) ms" } else { "Request timed out" }
            [void]$hopRows.Add([PSCustomObject]@{
                Hop      = $h.Hop
                "RTT"    = $rttLabel
                Endpoint = $hostLabel
            })
        }

        $table = ($hopRows | Format-Table Hop, RTT, Endpoint -AutoSize | Out-String -Width 120).Trim()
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
    $text = $text -replace "^Parallel Traceroute Test", "Parallel Traceroute Test (${elapsedSec}s) -"
    $color = if ($reached) { "Green" } else { "Red" }

    return [PSCustomObject]@{
        Name       = "Traceroute ($Target)"
        Group      = "GateWay"
        Passed     = $reached
        Skipped    = $false
        DurationMs = [int]$sw.ElapsedMilliseconds
        Data       = [PSCustomObject]@{
            Target  = $Target
            Reached = $reached
            Hops    = $hopRows.ToArray()
        }
        Lines      = @(@{ Text = $text.TrimEnd(); Color = $color })
    }
}
