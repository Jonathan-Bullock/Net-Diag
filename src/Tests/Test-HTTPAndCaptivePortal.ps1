# NetDiag v16.2 - HTTP Requests, Captive Portal, Proxy & VPN Test (UI-free modular test)
# Addresses Issue #17 (real HTTP/HTTPS requests to detect modem routing, block pages, and captive portals).

function Invoke-HTTPAndCaptivePortalTest {
    param(
        [int]$TimeoutMs = 5000,
        [hashtable]$Context = $null,
        [hashtable]$CancelFlag = $null
    )

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $text = "HTTP Requests, Captive Portal & Proxy Test:`r`n"
    $httpPassedCount = 0
    $captiveDetected = $false
    $hasWarning      = $false

    try {
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
    } catch { }

    $endpoints = @(
        [PSCustomObject]@{ Name = "Google HTTPS";     Url = "https://www.google.com";                       ExpectBody = $null;                    IsNcsi = $false },
        [PSCustomObject]@{ Name = "Cloudflare HTTPS"; Url = "https://www.cloudflare.com";                   ExpectBody = $null;                    IsNcsi = $false },
        [PSCustomObject]@{ Name = "Microsoft HTTPS";  Url = "https://www.microsoft.com";                    ExpectBody = $null;                    IsNcsi = $false },
        [PSCustomObject]@{ Name = "Captive Portal";   Url = "http://www.msftconnecttest.com/connecttest.txt"; ExpectBody = "Microsoft Connect Test"; IsNcsi = $true  }
    )

    # Launch all HTTP/HTTPS requests concurrently via async .NET HttpWebRequest
    $reqJobs = New-Object System.Collections.ArrayList
    foreach ($ep in $endpoints) {
        $reqSw = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            $req = [System.Net.HttpWebRequest]::Create($ep.Url)
            $req.Method = "GET"
            $req.Timeout = $TimeoutMs
            $req.ReadWriteTimeout = $TimeoutMs
            $req.AllowAutoRedirect = (-not $ep.IsNcsi)
            $req.UserAgent = "NetDiag/17.11"
            $task = $req.GetResponseAsync()
            [void]$reqJobs.Add([PSCustomObject]@{ Endpoint = $ep; Request = $req; Task = $task; Stopwatch = $reqSw; StartError = $null })
        } catch {
            $reqSw.Stop()
            [void]$reqJobs.Add([PSCustomObject]@{ Endpoint = $ep; Request = $null; Task = $null; Stopwatch = $reqSw; StartError = $_.Exception.Message })
        }
    }

    $httpResults = New-Object System.Collections.ArrayList
    $overallSw = [System.Diagnostics.Stopwatch]::StartNew()

    foreach ($job in $reqJobs) {
        $ep = $job.Endpoint
        $statusCode = $null
        $ok         = $false
        $detail     = ""
        $resp       = $null
        try {
            if ($job.Task) {
                $rem = [Math]::Max(100, $TimeoutMs - [int]$overallSw.ElapsedMilliseconds)
                if ($job.Task.Wait($rem)) {
                    $resp = $job.Task.GetAwaiter().GetResult()
                    $job.Stopwatch.Stop()
                    $statusCode = [int]$resp.StatusCode
                    if ($ep.IsNcsi) {
                        $reader = New-Object System.IO.StreamReader($resp.GetResponseStream())
                        $body   = ($reader.ReadToEnd()).Trim()
                        $reader.Close()
                        if ($statusCode -eq 200 -and $body -eq $ep.ExpectBody) {
                            $ok     = $true
                            $detail = "No captive portal detected (HTTP 200)"
                        } else {
                            $captiveDetected = $true
                            $hasWarning      = $true
                            $redir = if ($resp.Headers["Location"]) { " -> Redirect: $($resp.Headers['Location'])" } else { "" }
                            $detail = "CAPTIVE PORTAL / INTERCEPTION DETECTED (HTTP $statusCode$redir)"
                        }
                    } else {
                        if ($statusCode -ge 200 -and $statusCode -lt 400) {
                            $ok = $true
                            $httpPassedCount++
                            $detail = "HTTP $statusCode ($($job.Stopwatch.ElapsedMilliseconds) ms)"
                        } else {
                            $detail = "HTTP $statusCode"
                        }
                    }
                } else {
                    try { $job.Request.Abort() } catch { }
                    $job.Stopwatch.Stop()
                    $detail = "Timed out (${TimeoutMs}ms)"
                }
            } else {
                $detail = $job.StartError
            }
        } catch {
            $job.Stopwatch.Stop()
            $ex = if ($_.Exception.InnerException) { $_.Exception.InnerException } else { $_.Exception }
            if ($ex -is [System.Net.WebException] -and $ex.Response) {
                $statusCode = [int]$ex.Response.StatusCode
                if ($ep.IsNcsi -and ($statusCode -ge 300 -and $statusCode -lt 400)) {
                    $captiveDetected = $true
                    $hasWarning      = $true
                    $loc = $ex.Response.Headers["Location"]
                    $detail = "CAPTIVE PORTAL REDIRECT (HTTP $statusCode -> $loc)"
                } else {
                    $detail = "HTTP $statusCode ($($ex.Message))"
                }
                try { $ex.Response.Close() } catch { }
            } else {
                $detail = $ex.Message
            }
        } finally {
            if ($resp) { try { $resp.Close() } catch { } }
        }

        [void]$httpResults.Add([PSCustomObject]@{
            Name       = $ep.Name
            Url        = $ep.Url
            StatusCode = $statusCode
            Success    = $ok
            DurationMs = [int]$job.Stopwatch.ElapsedMilliseconds
            Detail     = $detail
        })

        $label = if ($ok) { "PASSED" } else { "FAILED" }
        $text += " - $($ep.Name): $label - $detail`r`n"
    }

    # Check Windows System Proxy (WinINET & WinHTTP)
    $proxyInfo = [PSCustomObject]@{ WinInetEnabled = $false; WinInetServer = $null; AutoConfigUrl = $null; WinHttpProxy = "Direct" }
    try {
        $inetKey = Get-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings" -ErrorAction SilentlyContinue
        if ($inetKey) {
            if ($inetKey.ProxyEnable -eq 1) {
                $proxyInfo.WinInetEnabled = $true
                $proxyInfo.WinInetServer  = $inetKey.ProxyServer
                $hasWarning = $true
            }
            if ($inetKey.AutoConfigURL) {
                $proxyInfo.AutoConfigUrl = $inetKey.AutoConfigURL
                $hasWarning = $true
            }
        }
        $winhttpOut = (netsh winhttp show proxy 2>$null) | Out-String
        if ($winhttpOut -match "Proxy Server\(s\)\s*:\s*(.+)") {
            $proxyInfo.WinHttpProxy = $matches[1].Trim()
            $hasWarning = $true
        }
    } catch { }

    if ($proxyInfo.WinInetEnabled -or $proxyInfo.AutoConfigUrl -or $proxyInfo.WinHttpProxy -ne "Direct") {
        $text += " - Proxy Settings: ACTIVE (WinINET=$($proxyInfo.WinInetServer); PAC=$($proxyInfo.AutoConfigUrl); WinHTTP=$($proxyInfo.WinHttpProxy))`r`n"
    } else {
        $text += " - Proxy Settings: Direct (No system proxy enabled)`r`n"
    }

    # Detect active VPN adapters (reuse Context.UpAdapters if available)
    $vpnAdapters = @()
    try {
        $upNics = if ($Context -and $Context.ContainsKey("UpAdapters")) {
            @($Context.UpAdapters)
        } else {
            @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq "Up" })
        }
        $vpnAdapters = @($upNics | Where-Object {
            $_.InterfaceDescription -match "VPN|TAP|TUN|WireGuard|ZeroTier|OpenVPN|Cisco AnyConnect|Fortinet|GlobalProtect|SonicWall|Pulse|PANGP|Tailscale|Wintun" -or
            $_.Name -match "VPN|WireGuard|Tailscale|ZeroTier"
        } | ForEach-Object { "$($_.Name) ($($_.InterfaceDescription))" })
    } catch { }

    if ($vpnAdapters.Count -gt 0) {
        $text += " - Active VPN Adapter(s): $($vpnAdapters -join '; ')`r`n"
    } else {
        $text += " - Active VPN Adapter(s): None detected`r`n"
    }

    $sw.Stop()
    $elapsedSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)
    $text = $text -replace "^HTTP Requests, Captive Portal & Proxy Test:", "HTTP Requests, Captive Portal & Proxy Test (${elapsedSec}s):"

    $passed = ($httpPassedCount -gt 0 -and -not $captiveDetected)
    $color  = if (-not $passed) { "Red" } elseif ($hasWarning) { "DarkOrange" } else { "Green" }

    return [PSCustomObject]@{
        Name       = "HTTP & Captive Portal"
        Group      = "External"
        Passed     = $passed
        HasWarning = $hasWarning
        Skipped    = $false
        DurationMs = [int]$sw.ElapsedMilliseconds
        Data       = [PSCustomObject]@{
            Requests        = $httpResults.ToArray()
            CaptiveDetected = $captiveDetected
            Proxy           = $proxyInfo
            VpnAdapters     = $vpnAdapters
        }
        Lines      = @(@{ Text = $text.TrimEnd(); Color = $color })
    }
}
