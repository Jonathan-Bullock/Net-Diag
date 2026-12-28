# NetDiag v16.1 - External Ping Test (UI-free modular test)

function Invoke-ExternalPingTest {
    param(
        [hashtable]$Context = $null,
        [hashtable]$CancelFlag = $null
    )

    $sw          = [System.Diagnostics.Stopwatch]::StartNew()
    $success     = $false
    $color       = "Red"
    $text        = "External Ping Test:`r`n"
    $testTargets = @("8.8.8.8", "1.1.1.1") # Google and Cloudflare public DNS servers

    $pingResults = @(Invoke-ParallelPing -Targets $testTargets -Count 2 -TimeoutMs 1000 -CancelFlag $CancelFlag)
    foreach ($pr in $pingResults) {
        if ($pr.Success) {
            $text   += " - Target $($pr.Target): PASSED ($($pr.RoundtripTime) ms)`r`n"
            $success = $true
            $color   = "Green"
        } else {
            $text   += " - Target $($pr.Target): FAILED`r`n"
        }
    }

    $sw.Stop()
    $elapsedSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)
    $text = $text -replace "^External Ping Test:", "External Ping Test (${elapsedSec}s):"

    return [PSCustomObject]@{
        Name       = "External Ping"
        Group      = "External"
        Passed     = $success
        Skipped    = $false
        DurationMs = [int]$sw.ElapsedMilliseconds
        Data       = $pingResults
        Lines      = @(@{ Text = $text.TrimEnd(); Color = $color })
    }
}
