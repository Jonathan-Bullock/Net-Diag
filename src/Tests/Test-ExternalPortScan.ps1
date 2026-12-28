# NetDiag v16.4 - Multi-Threaded External Port Scanner (Issue #5)
# Scans common or custom TCP ports in parallel against the detected WAN IP or a specified host.

function Invoke-ExternalPortScanTest {
    param(
        [string]$Target = $null,
        [int[]]$Ports = @(),
        [int]$TimeoutMs = 2000,
        [hashtable]$Context = $null,
        [hashtable]$CancelFlag = $null
    )

    $sw = [System.Diagnostics.Stopwatch]::StartNew()

    if (-not $Ports -or $Ports.Count -eq 0) {
        if (Get-Command -Name "Get-NetDiagSiteConfig" -ErrorAction SilentlyContinue) {
            $siteCfg = Get-NetDiagSiteConfig
            if ($siteCfg -and $siteCfg.ExternalScanPorts -and $siteCfg.ExternalScanPorts.Count -gt 0) {
                $Ports = @($siteCfg.ExternalScanPorts)
            }
        }
    }
    if (-not $Ports -or $Ports.Count -eq 0) {
        $Ports = @(21, 22, 25, 53, 80, 110, 143, 443, 445, 587, 993, 3389, 8080, 8443)
    }

    $serviceNames = @{
        21   = "FTP"
        22   = "SSH"
        23   = "Telnet"
        25   = "SMTP"
        53   = "DNS"
        80   = "HTTP"
        110  = "POP3"
        143  = "IMAP"
        443  = "HTTPS"
        445  = "SMB"
        587  = "SMTP-Sub"
        993  = "IMAPS"
        995  = "POP3S"
        1433 = "MSSQL"
        3306 = "MySQL"
        3389 = "RDP"
        5900 = "VNC"
        8080 = "HTTP-Alt"
        8443 = "HTTPS-Alt"
    }

    # Auto-detect WAN IP via shared Context or ipinfo.io when no target is specified
    if ([string]::IsNullOrWhiteSpace($Target)) {
        if ($Context -and $Context.ContainsKey("WanInfo") -and $Context.WanInfo -and $Context.WanInfo.ip) {
            $Target = $Context.WanInfo.ip
        } else {
            try {
                [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
            } catch { }
            try {
                $info   = Invoke-WebRequest -Uri "https://ipinfo.io/json" -UseBasicParsing -TimeoutSec 8 -ErrorAction Stop | ConvertFrom-Json
                $Target = $info.ip
            } catch {
                $sw.Stop()
                return [PSCustomObject]@{
                    Name       = "External Port Scan"
                    Group      = "Advanced"
                    Passed     = $false
                    HasWarning = $false
                    Skipped    = $false
                    DurationMs = [int]$sw.ElapsedMilliseconds
                    Data       = $null
                    Lines      = @(@{ Text = "External Port Scan: FAILED`r`n - Could not determine WAN IP via ipinfo.io: $($_.Exception.Message)"; Color = "Red" })
                }
            }
        }
    }

    $scanTargets = @($Ports | Select-Object -Unique | Sort-Object | ForEach-Object {
        $p = [int]$_
        $svc = if ($serviceNames.ContainsKey($p)) { $serviceNames[$p] } else { "TCP/$p" }
        @{ Host = $Target; Port = $p; Name = $svc }
    })

    $tcpResults = @(Invoke-ParallelTcpConnect -Targets $scanTargets -TimeoutMs $TimeoutMs -CancelFlag $CancelFlag)

    $openPorts = New-Object System.Collections.ArrayList
    $rows      = New-Object System.Collections.ArrayList
    foreach ($tr in $tcpResults) {
        if ($tr.Connected) { [void]$openPorts.Add("$($tr.Port) ($($tr.Name))") }
        [void]$rows.Add([PSCustomObject]@{
            Port        = $tr.Port
            Service     = $tr.Name
            State       = if ($tr.Connected) { "OPEN" } else { "Closed/Filtered" }
            "Time (ms)" = if ($tr.Connected) { $tr.RoundtripMs } else { "-" }
        })
    }

    $table = ($rows | Format-Table Port, Service, State, "Time (ms)" -AutoSize | Out-String -Width 120).Trim()
    $sw.Stop()
    $elapsedSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)

    $text  = "External Port Scan (${elapsedSec}s) - Target: $Target ($($scanTargets.Count) ports):`r`n"
    $text += "$table`r`n"
    if ($openPorts.Count -gt 0) {
        $text += "Open Ports Found ($($openPorts.Count)): $($openPorts -join ', ')`r`n"
        $color = "DarkOrange"
    } else {
        $text += "No scanned ports responded as open (0 of $($scanTargets.Count) open).`r`n"
        $color = "Green"
    }

    return [PSCustomObject]@{
        Name       = "External Port Scan"
        Group      = "External"
        Passed     = $true
        Skipped    = $false
        DurationMs = [int]$sw.ElapsedMilliseconds
        Data       = [PSCustomObject]@{
            Target    = $Target
            OpenCount = $openPorts.Count
            OpenPorts = $openPorts.ToArray()
            Ports     = $rows.ToArray()
        }
        Lines      = @(@{ Text = $text.TrimEnd(); Color = $color })
    }
}
