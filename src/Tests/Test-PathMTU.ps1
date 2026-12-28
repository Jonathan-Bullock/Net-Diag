# NetDiag v16.2 - Path MTU Discovery / Fragmentation Test (UI-free modular test)
# Probes DontFragment ICMP payloads in parallel to detect VPN/PPPoE MTU black holes.

function Invoke-PathMTUTest {
    param(
        [string]$Target = "1.1.1.1",
        [int]$TimeoutMs = 1500,
        [hashtable]$Context = $null,
        [hashtable]$CancelFlag = $null
    )

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $text = "Path MTU Test ($Target):`r`n"
    $payloadSizes = @(1472, 1400, 1350, 1280) # +28 bytes IP/ICMP header = 1500, 1428, 1378, 1308 MTU

    $jobs = New-Object System.Collections.ArrayList
    foreach ($size in $payloadSizes) {
        if ($CancelFlag -and $CancelFlag.Cancelled) { break }
        $ping = New-Object System.Net.NetworkInformation.Ping
        $opts = New-Object System.Net.NetworkInformation.PingOptions(64, $true) # DontFragment = $true
        $buf  = New-Object byte[] $size
        try {
            $task = $ping.SendPingAsync($Target, $TimeoutMs, $buf, $opts)
            [void]$jobs.Add([PSCustomObject]@{ Payload = $size; Mtu = ($size + 28); Ping = $ping; Task = $task })
        } catch {
            $ping.Dispose()
            [void]$jobs.Add([PSCustomObject]@{ Payload = $size; Mtu = ($size + 28); Ping = $null; Task = $null })
        }
    }

    $results = New-Object System.Collections.ArrayList
    $highestMtu = 0

    foreach ($job in $jobs) {
        $ok     = $false
        $status = "Failed"
        $rtt    = $null
        try {
            if ($job.Task) {
                $reply = $job.Task.GetAwaiter().GetResult()
                if ($reply) {
                    $status = $reply.Status.ToString()
                    if ($reply.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) {
                        $ok  = $true
                        $rtt = [int]$reply.RoundtripTime
                        if ($job.Mtu -gt $highestMtu) { $highestMtu = $job.Mtu }
                    }
                }
            }
        } catch {
            $status = "Error"
        } finally {
            if ($job.Ping) { try { $job.Ping.Dispose() } catch { } }
        }

        [void]$results.Add([PSCustomObject]@{
            MTU         = $job.Mtu
            PayloadSize = $job.Payload
            Passed      = $ok
            Status      = $status
            RoundtripMs = $rtt
        })

        $resLabel = if ($ok) { "PASSED ($rtt ms)" } else { "FAILED ($status)" }
        $text += " - MTU $($job.Mtu) (payload $($job.Payload) bytes, DF): $resLabel`r`n"
    }

    $passed     = ($highestMtu -gt 0)
    $hasWarning = ($highestMtu -gt 0 -and $highestMtu -lt 1500)
    $color      = if ($highestMtu -ge 1500) {
        $text += " - Standard Ethernet MTU (1500) supported.`r`n"
        "Green"
    } elseif ($highestMtu -gt 0) {
        $text += " - WARNING: Reduced Path MTU detected (max tested: $highestMtu; possible VPN/PPPoE overhead).`r`n"
        "DarkOrange"
    } else {
        $text += " - FAILED: All DontFragment MTU probes failed (possible ICMP block or outage).`r`n"
        "Red"
    }

    $sw.Stop()
    $elapsedSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)
    $text = $text -replace "^Path MTU Test", "Path MTU Test (${elapsedSec}s) -"

    return [PSCustomObject]@{
        Name       = "Path MTU"
        Group      = "Advanced"
        Passed     = $passed
        HasWarning = $hasWarning
        Skipped    = $false
        DurationMs = [int]$sw.ElapsedMilliseconds
        Data       = [PSCustomObject]@{
            Target     = $Target
            HighestMTU = $highestMtu
            Probes     = $results.ToArray()
        }
        Lines      = @(@{ Text = $text.TrimEnd(); Color = $color })
    }
}
