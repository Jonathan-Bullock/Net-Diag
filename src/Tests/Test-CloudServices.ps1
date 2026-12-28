# NetDiag v17.8 - Cloud Services Reachability Test (UI-free modular test)

function Invoke-CloudServicesTest {
    param(
        [int]$TimeoutMs = 3000,
        [hashtable]$Context = $null,
        [hashtable]$CancelFlag = $null
    )

    $sw = [System.Diagnostics.Stopwatch]::StartNew()

    $addresses = @(
        [PSCustomObject]@{ Name = "Google Public DNS"; Target = "8.8.8.8" },
        [PSCustomObject]@{ Name = "Cloudflare DNS";    Target = "1.1.1.1" },
        [PSCustomObject]@{ Name = "Quad9 DNS";         Target = "9.9.9.9" },
        [PSCustomObject]@{ Name = "OpenDNS";           Target = "208.67.222.222" },
        [PSCustomObject]@{ Name = "Google.com";        Target = "google.com" },
        [PSCustomObject]@{ Name = "Microsoft.com";     Target = "microsoft.com" },
        [PSCustomObject]@{ Name = "Amazon.com";        Target = "amazon.com" },
        [PSCustomObject]@{ Name = "Apple.com";         Target = "apple.com" },
        [PSCustomObject]@{ Name = "Facebook.com";      Target = "facebook.com" },
        [PSCustomObject]@{ Name = "X.com";             Target = "x.com" },
        [PSCustomObject]@{ Name = "Wikipedia.org";     Target = "wikipedia.org" },
        [PSCustomObject]@{ Name = "Github.com";        Target = "github.com" },
        [PSCustomObject]@{ Name = "Bing.com";          Target = "bing.com" },
        [PSCustomObject]@{ Name = "Cloudflare.com";    Target = "cloudflare.com" },
        [PSCustomObject]@{ Name = "NTP Pool";          Target = "pool.ntp.org" }
    )

    # Fire all 15 pings concurrently (3-second timeout each)
    $targets     = @($addresses | ForEach-Object { $_.Target })
    $pingResults = @(Invoke-ParallelPing -Targets $targets -Count 1 -TimeoutMs $TimeoutMs -CancelFlag $CancelFlag)

    $successCount = 0
    $failureCount = 0
    $rows = New-Object System.Collections.ArrayList

    for ($i = 0; $i -lt $addresses.Count; $i++) {
        $item = $addresses[$i]
        $pr   = $pingResults[$i]
        if ($pr.Success) {
            $successCount++
        } else {
            $failureCount++
        }
        [void]$rows.Add([PSCustomObject]@{
            ServerName  = $item.Name
            Status      = $pr.Status
            Address     = if ($pr.Address) { $pr.Address } else { "-" }
            "Time (ms)" = if ($null -ne $pr.RoundtripTime) { $pr.RoundtripTime } else { "-" }
        })
    }

    $total       = $successCount + $failureCount
    $successRate = if ($total -gt 0) { [Math]::Round(($successCount / $total) * 100, 1) } else { 0 }
    $failureRate = if ($total -gt 0) { [Math]::Round(($failureCount / $total) * 100, 1) } else { 100 }
    $tableOutput = ($rows | Format-Table ServerName, Status, Address, "Time (ms)" -AutoSize | Out-String -Width 120).Trim()

    $sw.Stop()
    $elapsedSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)

    $lines = New-Object System.Collections.ArrayList
    [void]$lines.Add(@{ Text = "Cloud Services Test (${elapsedSec}s):`r`n$tableOutput"; Color = "Black" })

    $hasWarning = $false
    if ($successRate -gt 90) {
        [void]$lines.Add(@{ Text = "Great Success Rate: $successCount of $total reachable ($successRate%)"; Color = "Green" })
        $passed = $true
    } elseif ($successRate -ge 75) {
        [void]$lines.Add(@{ Text = "Acceptable Success Rate: $successCount of $total reachable ($successRate%)"; Color = "DarkOrange" })
        $passed     = $true
        $hasWarning = $true
    } else {
        [void]$lines.Add(@{ Text = "Low Success Rate (Concern): $successCount of $total reachable ($successRate%)"; Color = "Red" })
        $passed = $false
    }

    return [PSCustomObject]@{
        Name       = "Cloud Services"
        Group      = "External"
        Passed     = $passed
        HasWarning = $hasWarning
        Skipped    = $false
        DurationMs = [int]$sw.ElapsedMilliseconds
        Data       = [PSCustomObject]@{
            SuccessCount = $successCount
            FailureCount = $failureCount
            SuccessRate  = $successRate
            FailureRate  = $failureRate
            Endpoints    = $rows.ToArray()
        }
        Lines      = $lines.ToArray()
    }
}
