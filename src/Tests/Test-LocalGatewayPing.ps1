# NetDiag v16.1 - Local Gateway Ping Test (UI-free modular test)

function Invoke-LocalGatewayPingTest {
    param(
        [object]$PhysicalConnected = $null,
        [hashtable]$Context = $null,
        [hashtable]$CancelFlag = $null
    )

    $sw = [System.Diagnostics.Stopwatch]::StartNew()

    if ($null -eq $PhysicalConnected -and $Context -and $Context.ContainsKey("PhysicalConnected")) {
        $PhysicalConnected = [bool]$Context.PhysicalConnected
    }

    # If invoked standalone without a Phase 1 result, verify physical link directly
    if ($null -eq $PhysicalConnected) {
        try {
            $upAdapters = @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq "Up" })
            $PhysicalConnected = ($upAdapters.Count -gt 0)
        } catch {
            $PhysicalConnected = $true
        }
    }

    if (-not [bool]$PhysicalConnected) {
        $sw.Stop()
        return [PSCustomObject]@{
            Name       = "Local Gateway Ping"
            Group      = "GateWay"
            Passed     = $false
            HasWarning = $false
            Skipped    = $true
            DurationMs = [int]$sw.ElapsedMilliseconds
            Data       = @()
            Lines      = @(@{ Text = "Local Gateway Ping Test: SKIPPED`r`n - Reason: Physical link is disconnected."; Color = "Black" })
        }
    }

    $success  = $false
    $color    = "Red"
    $text     = "Local Gateway Ping Test:`r`n"
    $dataList = New-Object System.Collections.ArrayList

    try {
        $gateways = if ($Context -and $Context.ContainsKey("DefaultGateways")) {
            @($Context.DefaultGateways)
        } else {
            @(
                (Get-NetRoute -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue).NextHop |
                    Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
                    Select-Object -Unique
            )
        }

        if ($gateways.Count -eq 0) {
            $text += " - No default gateway configured.`r`n"
        } else {
            $pingResults = @(Invoke-ParallelPing -Targets $gateways -Count 2 -TimeoutMs 1000 -CancelFlag $CancelFlag)
            foreach ($pr in $pingResults) {
                [void]$dataList.Add($pr)
                if ($pr.Success) {
                    $text   += " - Gateway $($pr.Target): PASSED ($($pr.RoundtripTime) ms)`r`n"
                    $success = $true
                    $color   = "Green"
                } else {
                    $text   += " - Gateway $($pr.Target): FAILED`r`n"
                }
            }
        }
    } catch {
        $text += " - Error testing local gateway: $($_.Exception.Message)`r`n"
    }

    $sw.Stop()
    $elapsedSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)
    $text = $text -replace "^Local Gateway Ping Test:", "Local Gateway Ping Test (${elapsedSec}s):"

    return [PSCustomObject]@{
        Name       = "Local Gateway Ping"
        Group      = "GateWay"
        Passed     = $success
        Skipped    = $false
        DurationMs = [int]$sw.ElapsedMilliseconds
        Data       = $dataList.ToArray()
        Lines      = @(@{ Text = $text.TrimEnd(); Color = $color })
    }
}
