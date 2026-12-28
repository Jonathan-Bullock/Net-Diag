# NetDiag v17.1 - Physical Link Test (UI-free modular test)
# Highlights Link Speed and Wi-Fi Signal Strength with Bold + Underline styling in GUI output.

function Invoke-PhysicalLinkTest {
    param(
        [hashtable]$Context = $null,
        [hashtable]$CancelFlag = $null
    )

    $sw        = [System.Diagnostics.Stopwatch]::StartNew()
    $connected = $false
    $dataList  = New-Object System.Collections.ArrayList
    $bodyLines = New-Object System.Collections.ArrayList

    try {
        $adapters = if ($Context -and $Context.ContainsKey("UpAdapters")) {
            @($Context.UpAdapters)
        } else {
            @(Get-NetAdapter -ErrorAction Stop | Where-Object { $_.Status -eq "Up" })
        }

        if ($adapters.Count -gt 0) {
            [void]$bodyLines.Add(@{ Text = "Connected Adapters:"; Color = "Green" })
            foreach ($adapter in $adapters) {
                $signal = $null
                [void]$bodyLines.Add(@{ Text = " - $($adapter.Name): $($adapter.Status)"; Color = "Green" })
                [void]$bodyLines.Add(@{ Text = " - MAC: $($adapter.MacAddress)"; Color = "Green" })
                [void]$bodyLines.Add(@{ Text = " - Link Speed: $($adapter.LinkSpeed)"; Color = "Green"; Bold = $true; Underline = $true })

                if ($adapter.Name -like "*Wi-Fi*" -or $adapter.InterfaceDescription -like "*Wi-Fi*" -or $adapter.InterfaceDescription -like "*Wireless*") {
                    try {
                        $sigMatch = ((netsh wlan show interfaces) -Match '^\s+Signal' -Replace '^\s+Signal\s+:\s+', '') | Out-String
                        if (-not [string]::IsNullOrWhiteSpace($sigMatch)) {
                            $signal = $sigMatch.Trim()
                            [void]$bodyLines.Add(@{ Text = " - Signal Strength: $signal"; Color = "Green"; Bold = $true; Underline = $true })
                        }
                    } catch { }
                }

                [void]$dataList.Add([PSCustomObject]@{
                    Name           = $adapter.Name
                    Status         = $adapter.Status
                    MacAddress     = $adapter.MacAddress
                    LinkSpeed      = $adapter.LinkSpeed
                    SignalStrength = $signal
                })
                $connected = $true
            }
        } else {
            [void]$bodyLines.Add(@{ Text = "No connected adapters found."; Color = "Red" })
        }
    } catch {
        [void]$bodyLines.Add(@{ Text = "Error checking physical adapters: $($_.Exception.Message)"; Color = "Red" })
    }

    $sw.Stop()
    $elapsedSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)
    $hdrColor   = if ($connected) { "Green" } else { "Red" }

    $lines = New-Object System.Collections.ArrayList
    [void]$lines.Add(@{ Text = "Physical Link Test (${elapsedSec}s):"; Color = $hdrColor; Bold = $true })
    foreach ($bl in $bodyLines) { [void]$lines.Add($bl) }

    return [PSCustomObject]@{
        Name       = "Physical Link"
        Group      = "Physical Link"
        Passed     = $connected
        HasWarning = $false
        Skipped    = $false
        DurationMs = [int]$sw.ElapsedMilliseconds
        Data       = $dataList.ToArray()
        Lines      = $lines.ToArray()
    }
}
