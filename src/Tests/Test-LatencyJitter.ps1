# NetDiag v16.2 - Gateway vs WAN Latency & Jitter Burst Test (UI-free modular test)
# Sends a burst of ICMP pings simultaneously to Local Gateway and 1.1.1.1 to isolate LAN vs WAN quality.

function Invoke-LatencyJitterTest {
    param(
        [string]$WanTarget = "1.1.1.1",
        [int]$Samples = 10,
        [int]$IntervalMs = 75,
        [int]$TimeoutMs = 1000,
        [hashtable]$Context = $null,
        [hashtable]$CancelFlag = $null
    )

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $text = "Latency & Jitter Burst Test ($Samples samples):`r`n"

    $gateway = $null
    if ($Context -and $Context.ContainsKey("DefaultGateways") -and $Context.DefaultGateways) {
        $gateway = @($Context.DefaultGateways) | Select-Object -First 1
    } else {
        try {
            $gateway = (Get-NetRoute -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue).NextHop |
                Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
                Select-Object -First 1
        } catch { }
    }

    $targets = New-Object System.Collections.ArrayList
    if ($gateway) {
        [void]$targets.Add([PSCustomObject]@{ Label = "Local Gateway ($gateway)"; Target = $gateway; Role = "LAN" })
    }
    [void]$targets.Add([PSCustomObject]@{ Label = "WAN ($WanTarget)"; Target = $WanTarget; Role = "WAN" })

    $samplesMap = @{}
    foreach ($t in $targets) {
        $samplesMap[$t.Target] = New-Object System.Collections.ArrayList
    }

    for ($i = 1; $i -le $Samples; $i++) {
        if ($CancelFlag -and $CancelFlag.Cancelled) { break }
        $pulseSw = [System.Diagnostics.Stopwatch]::StartNew()

        $pulseJobs = New-Object System.Collections.ArrayList
        foreach ($t in $targets) {
            $ping = New-Object System.Net.NetworkInformation.Ping
            try {
                $task = $ping.SendPingAsync($t.Target, $TimeoutMs)
                [void]$pulseJobs.Add([PSCustomObject]@{ Target = $t.Target; Ping = $ping; Task = $task })
            } catch {
                $ping.Dispose()
                [void]$pulseJobs.Add([PSCustomObject]@{ Target = $t.Target; Ping = $null; Task = $null })
            }
        }

        foreach ($pj in $pulseJobs) {
            $rtt = $null
            try {
                if ($pj.Task) {
                    $reply = $pj.Task.GetAwaiter().GetResult()
                    if ($reply -and $reply.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) {
                        $rtt = [double]$reply.RoundtripTime
                    }
                }
            } catch {
                $rtt = $null
            } finally {
                if ($pj.Ping) { try { $pj.Ping.Dispose() } catch { } }
            }
            [void]$samplesMap[$pj.Target].Add($rtt)
        }

        $pulseSw.Stop()
        if ($i -lt $Samples -and -not ($CancelFlag -and $CancelFlag.Cancelled)) {
            $sleepMs = [Math]::Max(0, $IntervalMs - [int]$pulseSw.ElapsedMilliseconds)
            if ($sleepMs -gt 0) { Start-Sleep -Milliseconds $sleepMs }
        }
    }

    $statsList = New-Object System.Collections.ArrayList
    $lanStats  = $null
    $wanStats  = $null

    foreach ($t in $targets) {
        $allVals  = @($samplesMap[$t.Target])
        $sent     = $allVals.Count
        $okVals   = @($allVals | Where-Object { $null -ne $_ })
        $received = $okVals.Count
        $lossPct  = if ($sent -gt 0) { [Math]::Round((($sent - $received) / $sent) * 100, 1) } else { 100 }

        $minMs = $null; $avgMs = $null; $maxMs = $null; $jitterMs = $null
        if ($received -gt 0) {
            $m = $okVals | Measure-Object -Minimum -Maximum -Average
            $minMs = [Math]::Round($m.Minimum, 1)
            $avgMs = [Math]::Round($m.Average, 1)
            $maxMs = [Math]::Round($m.Maximum, 1)
            if ($received -gt 1) {
                $deltaSum = 0.0
                for ($j = 1; $j -lt $received; $j++) {
                    $deltaSum += [Math]::Abs($okVals[$j] - $okVals[$j - 1])
                }
                $jitterMs = [Math]::Round($deltaSum / ($received - 1), 1)
            } else {
                $jitterMs = 0.0
            }
        }

        $stat = [PSCustomObject]@{
            Role       = $t.Role
            Target     = $t.Label
            Sent       = $sent
            Received   = $received
            "Loss (%)" = $lossPct
            "Min (ms)" = if ($null -ne $minMs) { $minMs } else { "-" }
            "Avg (ms)" = if ($null -ne $avgMs) { $avgMs } else { "-" }
            "Max (ms)" = if ($null -ne $maxMs) { $maxMs } else { "-" }
            "Jitter"   = if ($null -ne $jitterMs) { "$jitterMs ms" } else { "-" }
            AvgNumeric    = $avgMs
            JitterNumeric = $jitterMs
            LossNumeric   = $lossPct
        }
        [void]$statsList.Add($stat)
        if ($t.Role -eq "LAN") { $lanStats = $stat } else { $wanStats = $stat }
    }

    $table = ($statsList | Format-Table Target, "Loss (%)", "Min (ms)", "Avg (ms)", "Max (ms)", Jitter -AutoSize | Out-String -Width 120).Trim()
    $text += "$table`r`n"

    $lanBad = ($lanStats -and ($lanStats.LossNumeric -gt 0 -or ($null -ne $lanStats.JitterNumeric -and $lanStats.JitterNumeric -gt 15)))
    $wanBad = ($wanStats -and ($wanStats.LossNumeric -gt 0 -or ($null -ne $wanStats.JitterNumeric -and $wanStats.JitterNumeric -gt 25)))
    $wanDead = ($wanStats -and $wanStats.LossNumeric -ge 100)

    $passed = $true
    $color  = "Green"
    if ($wanDead) {
        $text  += "Diagnosis: WAN target unreachable (100% packet loss).`r`n"
        $passed = $false
        $color  = "Red"
    } elseif ($lanBad) {
        $text  += "Diagnosis: Local LAN/Wi-Fi packet loss or jitter detected (check Wi-Fi signal, cable, or switch).`r`n"
        $passed = ($lanStats.LossNumeric -lt 50)
        $color  = if ($passed) { "DarkOrange" } else { "Red" }
    } elseif ($wanBad) {
        $text  += "Diagnosis: Local LAN is clean, but ISP/WAN shows packet loss or high jitter.`r`n"
        $passed = ($wanStats.LossNumeric -lt 50)
        $color  = if ($passed) { "DarkOrange" } else { "Red" }
    } else {
        $text  += "Diagnosis: Healthy latency and jitter on both LAN and WAN.`r`n"
    }

    $sw.Stop()
    $elapsedSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)
    $text = $text -replace "^Latency & Jitter Burst Test", "Latency & Jitter Burst Test (${elapsedSec}s) -"

    if ($Context) {
        $Context["LatencyStats"] = $statsList.ToArray()
    }

    $hasWarning = ($color -eq "DarkOrange")

    return [PSCustomObject]@{
        Name       = "Latency & Jitter"
        Group      = "GateWay"
        Passed     = $passed
        HasWarning = $hasWarning
        Skipped    = $false
        DurationMs = [int]$sw.ElapsedMilliseconds
        Data       = $statsList.ToArray()
        Lines      = @(@{ Text = $text.TrimEnd(); Color = $color })
    }
}
