# NetDiag v16.1 - Physical Link Test (UI-free modular test)

function Invoke-PhysicalLinkTest {
    param(
        [hashtable]$Context = $null,
        [hashtable]$CancelFlag = $null
    )

    $sw        = [System.Diagnostics.Stopwatch]::StartNew()
    $connected = $false
    $color     = "Red"
    $text      = "Physical Link Test:`r`n"
    $dataList  = New-Object System.Collections.ArrayList

    try {
        $adapters = if ($Context -and $Context.ContainsKey("UpAdapters")) {
            @($Context.UpAdapters)
        } else {
            @(Get-NetAdapter -ErrorAction Stop | Where-Object { $_.Status -eq "Up" })
        }
        if ($adapters.Count -gt 0) {
            $text += "Connected Adapters:`r`n"
            foreach ($adapter in $adapters) {
                $signal = $null
                $text += " - $($adapter.Name): $($adapter.Status)`r`n"
                $text += " - MAC: $($adapter.MacAddress)`r`n"
                $text += " - Link Speed: $($adapter.LinkSpeed)`r`n"
                if ($adapter.Name -like "*Wi-Fi*") {
                    try {
                        $sigMatch = ((netsh wlan show interfaces) -Match '^\s+Signal' -Replace '^\s+Signal\s+:\s+', '') | Out-String
                        if (-not [string]::IsNullOrWhiteSpace($sigMatch)) {
                            $signal = $sigMatch.Trim()
                            $text  += " - Signal Strength: $signal`r`n"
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
                $color     = "Green"
            }
        } else {
            $text += "No connected adapters found.`r`n"
        }
    } catch {
        $text += "Error checking physical adapters: $($_.Exception.Message)`r`n"
        $color = "Red"
    }

    $sw.Stop()
    $elapsedSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)
    $text = $text -replace "^Physical Link Test:", "Physical Link Test (${elapsedSec}s):"

    return [PSCustomObject]@{
        Name       = "Physical Link"
        Group      = "Physical Link"
        Passed     = $connected
        Skipped    = $false
        DurationMs = [int]$sw.ElapsedMilliseconds
        Data       = $dataList.ToArray()
        Lines      = @(@{ Text = $text.TrimEnd(); Color = $color })
    }
}
