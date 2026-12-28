# NetDiag v16.1 - ISP Gateway Ping Test (UI-free modular test)

function Invoke-ISPGatewayPingTest {
    param(
        [hashtable]$Context = $null,
        [hashtable]$CancelFlag = $null
    )

    $sw         = [System.Diagnostics.Stopwatch]::StartNew()
    $lines      = New-Object System.Collections.ArrayList
    $passed     = $false
    $hasWarning = $false
    $data       = [PSCustomObject]@{
        WanIP         = $null
        ISP           = $null
        PingSuccess   = $false
        RoundtripTime = $null
        Error         = $null
    }

    try {
        try {
            [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
        } catch { }

        $response = if ($Context -and $Context.ContainsKey("WanInfo") -and $Context.WanInfo) {
            $Context.WanInfo
        } else {
            Invoke-WebRequest -Uri "https://ipinfo.io/json" -UseBasicParsing -TimeoutSec 8 -ErrorAction Stop | ConvertFrom-Json
        }
        $wanIP = $response.ip
        $isp   = $response.org

        if ($Context) {
            $Context["WanInfo"] = [PSCustomObject]@{ ip = $wanIP; org = $isp }
        }

        $data.WanIP = $wanIP
        $data.ISP   = $isp

        $pingResults = @(Invoke-ParallelPing -Targets @($wanIP) -Count 2 -TimeoutMs 1000 -CancelFlag $CancelFlag)
        $pr = if ($pingResults.Count -gt 0) { $pingResults[0] } else { $null }

        $sw.Stop()
        $elapsedSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)

        [void]$lines.Add(@{ Text = "ISP Gateway Ping Test (${elapsedSec}s):`r`n - WAN IP: ${wanIP}`r`n - ISP: ${isp}"; Color = "Black" })

        if ($pr -and $pr.Success) {
            $data.PingSuccess   = $true
            $data.RoundtripTime = $pr.RoundtripTime
            [void]$lines.Add(@{ Text = " - WAN IP Ping (${wanIP}): PASSED ($($pr.RoundtripTime) ms)"; Color = "Green" })
            $passed = $true
        } else {
            $hasWarning = $true
            [void]$lines.Add(@{
                Text  = " - WAN IP Ping (${wanIP}): FAILED`r`nNote: Failed Ping is expected for many business/Enterprise networks since they block this traffic"
                Color = "DarkOrange"
            })
        }
    } catch {
        $sw.Stop()
        $elapsedSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)
        $data.Error = $_.Exception.Message
        [void]$lines.Add(@{
            Text  = "ISP Gateway Ping Test (${elapsedSec}s): FAILED`r`nError retrieving ISP information from https://ipinfo.io/json: $($_.Exception.Message)"
            Color = "Red"
        })
    }

    return [PSCustomObject]@{
        Name       = "ISP Gateway Ping"
        Group      = "GateWay"
        Passed     = $passed
        HasWarning = $hasWarning
        Skipped    = $false
        DurationMs = [int]$sw.ElapsedMilliseconds
        Data       = $data
        Lines      = $lines.ToArray()
    }
}
