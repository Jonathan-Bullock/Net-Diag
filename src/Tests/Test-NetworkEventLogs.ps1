# NetDiag v17.15 - Network Event Log Check (DHCP Collisions & Critical Network Errors)
# Scans Windows System and network operational event logs for IP/DHCP address conflicts,
# DHCP lease/NAK failures, DNS client timeouts, NDIS/TCP/IP driver errors, and WLAN errors.

function Invoke-NetworkEventLogsTest {
    param(
        [int]$LookbackDays = 3,
        [int]$MaxPerCategory = 3,
        [hashtable]$Context = $null,
        [hashtable]$CancelFlag = $null
    )

    $sw        = [System.Diagnostics.Stopwatch]::StartNew()
    $startTime = (Get-Date).AddDays(-[Math]::Abs($LookbackDays))

    function Format-EventSummary {
        param($EventRecord)
        $ts  = if ($EventRecord.TimeCreated) { $EventRecord.TimeCreated.ToString("yyyy-MM-dd HH:mm") } else { "Unknown" }
        $msg = ""
        try { $msg = "$($EventRecord.Message)" } catch { $msg = "" }
        $msg = ($msg -replace '\r?\n', ' ' -replace '\s+', ' ').Trim()
        if ([string]::IsNullOrWhiteSpace($msg)) {
            $msg = "(No event message text available)"
        } elseif ($msg.Length -gt 130) {
            $msg = $msg.Substring(0, 127) + "..."
        }
        return [PSCustomObject]@{
            Time     = $ts
            Id       = [int]$EventRecord.Id
            Provider = "$($EventRecord.ProviderName)"
            Level    = "$($EventRecord.LevelDisplayName)"
            Message  = $msg
        }
    }

    function Query-EventsSafe {
        param([hashtable]$Filter, [int]$MaxEvents = 50)
        try {
            return @(Get-WinEvent -FilterHashtable $Filter -MaxEvents $MaxEvents -ErrorAction Stop)
        } catch {
            # "No events were found that match the specified selection criteria." is expected when clean
            return @()
        }
    }

    $collisionEvents = New-Object System.Collections.ArrayList
    $dhcpEvents      = New-Object System.Collections.ArrayList
    $dnsEvents       = New-Object System.Collections.ArrayList
    $stackEvents     = New-Object System.Collections.ArrayList
    $wlanEvents      = New-Object System.Collections.ArrayList
    $seenKeys        = @{}

    function Add-UniqueEvent {
        param([System.Collections.ArrayList]$Bucket, $Ev)
        if (-not $Ev) { return }
        $recKey = "$($Ev.LogName)|$($Ev.RecordId)|$($Ev.Id)"
        if (-not $seenKeys.ContainsKey($recKey)) {
            $seenKeys[$recKey] = $true
            [void]$Bucket.Add((Format-EventSummary -EventRecord $Ev))
        }
    }

    # 1. IP / DHCP Address Collisions (Tcpip 4198/4199, Dhcp-Client 1005, DHCPv6-Client 1005)
    if (-not ($CancelFlag -and $CancelFlag.Cancelled)) {
        foreach ($ev in (Query-EventsSafe -Filter @{ LogName = 'System'; ProviderName = 'Tcpip'; Id = 4198, 4199; StartTime = $startTime })) {
            Add-UniqueEvent -Bucket $collisionEvents -Ev $ev
        }
        foreach ($ev in (Query-EventsSafe -Filter @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Dhcp-Client'; Id = 1005; StartTime = $startTime })) {
            Add-UniqueEvent -Bucket $collisionEvents -Ev $ev
        }
        foreach ($ev in (Query-EventsSafe -Filter @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-DHCPv6-Client'; Id = 1005; StartTime = $startTime })) {
            Add-UniqueEvent -Bucket $collisionEvents -Ev $ev
        }
    }

    # 2. DHCP Lease / NAK / APIPA & Critical/Error events
    if (-not ($CancelFlag -and $CancelFlag.Cancelled)) {
        foreach ($ev in (Query-EventsSafe -Filter @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Dhcp-Client'; Id = 1001, 1002, 1003, 1006, 1007; StartTime = $startTime })) {
            Add-UniqueEvent -Bucket $dhcpEvents -Ev $ev
        }
        foreach ($ev in (Query-EventsSafe -Filter @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Dhcp-Client'; Level = 1, 2; StartTime = $startTime })) {
            if ([int]$ev.Id -eq 1005) {
                Add-UniqueEvent -Bucket $collisionEvents -Ev $ev
            } else {
                Add-UniqueEvent -Bucket $dhcpEvents -Ev $ev
            }
        }
    }

    # 3. DNS Client Timeouts (1014), Dynamic Registration Failures (8015/8016/8019) & Critical/Error events
    if (-not ($CancelFlag -and $CancelFlag.Cancelled)) {
        foreach ($ev in (Query-EventsSafe -Filter @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-DNS-Client'; Id = 1014, 8015, 8016, 8019; StartTime = $startTime })) {
            Add-UniqueEvent -Bucket $dnsEvents -Ev $ev
        }
        foreach ($ev in (Query-EventsSafe -Filter @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-DNS-Client'; Level = 1, 2; StartTime = $startTime })) {
            Add-UniqueEvent -Bucket $dnsEvents -Ev $ev
        }
    }

    # 4. TCP/IP Stack, Port Exhaustion (4227/4231/4266), NDIS Resets (10400) & Critical/Error Network Driver Events
    if (-not ($CancelFlag -and $CancelFlag.Cancelled)) {
        foreach ($ev in (Query-EventsSafe -Filter @{ LogName = 'System'; ProviderName = 'Tcpip'; Id = 4227, 4231, 4266; StartTime = $startTime })) {
            Add-UniqueEvent -Bucket $stackEvents -Ev $ev
        }
        foreach ($ev in (Query-EventsSafe -Filter @{ LogName = 'System'; ProviderName = 'Tcpip'; Level = 1, 2; StartTime = $startTime })) {
            if ([int]$ev.Id -eq 4198 -or [int]$ev.Id -eq 4199) {
                Add-UniqueEvent -Bucket $collisionEvents -Ev $ev
            } else {
                Add-UniqueEvent -Bucket $stackEvents -Ev $ev
            }
        }
        foreach ($ev in (Query-EventsSafe -Filter @{ LogName = 'System'; ProviderName = 'NDIS'; Id = 10400; StartTime = $startTime })) {
            Add-UniqueEvent -Bucket $stackEvents -Ev $ev
        }
        foreach ($ev in (Query-EventsSafe -Filter @{ LogName = 'System'; ProviderName = 'NDIS'; Level = 1, 2; StartTime = $startTime })) {
            Add-UniqueEvent -Bucket $stackEvents -Ev $ev
        }
        foreach ($ev in (Query-EventsSafe -Filter @{ LogName = 'System'; ProviderName = 'NetBT'; Level = 1, 2; StartTime = $startTime })) {
            Add-UniqueEvent -Bucket $stackEvents -Ev $ev
        }
    }

    # 5. Wi-Fi / WLAN-AutoConfig Operational Critical & Error Events
    if (-not ($CancelFlag -and $CancelFlag.Cancelled)) {
        foreach ($ev in (Query-EventsSafe -Filter @{ LogName = 'Microsoft-Windows-WLAN-AutoConfig/Operational'; Level = 1, 2; StartTime = $startTime })) {
            Add-UniqueEvent -Bucket $wlanEvents -Ev $ev
        }
    }

    $sw.Stop()
    $elapsedSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)

    $totalCollisions = $collisionEvents.Count
    $totalWarnings   = $dhcpEvents.Count + $dnsEvents.Count + $stackEvents.Count + $wlanEvents.Count
    $hasCollision    = ($totalCollisions -gt 0)
    $hasWarning      = ($totalWarnings -gt 0)
    $passed          = (-not $hasCollision)

    $hdrColor = if ($hasCollision) { "Red" } elseif ($hasWarning) { "DarkOrange" } else { "Green" }
    $lines    = New-Object System.Collections.ArrayList
    [void]$lines.Add(@{ Text = "Network Event Log Check (${elapsedSec}s, last ${LookbackDays}d):"; Color = $hdrColor; Bold = $true })

    if (-not $hasCollision -and -not $hasWarning) {
        [void]$lines.Add(@{ Text = " - Clean: 0 IP/DHCP collisions or critical network errors found in the last $LookbackDays day(s)."; Color = "Green" })
    } else {
        if ($hasCollision) {
            [void]$lines.Add(@{ Text = " - [CRITICAL] IP / DHCP Address Collisions Detected: $totalCollisions event(s)!"; Color = "Red"; Bold = $true })
            foreach ($item in ($collisionEvents | Select-Object -First $MaxPerCategory)) {
                [void]$lines.Add(@{ Text = "   - [$($item.Time)] $($item.Provider) Event $($item.Id): $($item.Message)"; Color = "Red" })
            }
            if ($totalCollisions -gt $MaxPerCategory) {
                [void]$lines.Add(@{ Text = "   - ...and $($totalCollisions - $MaxPerCategory) more collision event(s)."; Color = "Red" })
            }
        } else {
            [void]$lines.Add(@{ Text = " - IP / DHCP Address Collisions: None (0)"; Color = "Green" })
        }

        $categories = @(
            @{ Label = "DHCP Lease / NAK / APIPA Errors";  Items = $dhcpEvents },
            @{ Label = "DNS Client Timeouts / Failures";   Items = $dnsEvents },
            @{ Label = "TCP/IP & NDIS / Driver Errors";    Items = $stackEvents },
            @{ Label = "Wi-Fi (WLAN-AutoConfig) Errors";   Items = $wlanEvents }
        )

        foreach ($cat in $categories) {
            $cnt = $cat.Items.Count
            if ($cnt -gt 0) {
                [void]$lines.Add(@{ Text = " - [WARNING] $($cat.Label): $cnt event(s)"; Color = "DarkOrange"; Bold = $true })
                foreach ($item in ($cat.Items | Select-Object -First $MaxPerCategory)) {
                    [void]$lines.Add(@{ Text = "   - [$($item.Time)] $($item.Provider) Event $($item.Id): $($item.Message)"; Color = "DarkOrange" })
                }
                if ($cnt -gt $MaxPerCategory) {
                    [void]$lines.Add(@{ Text = "   - ...and $($cnt - $MaxPerCategory) more event(s)."; Color = "DarkOrange" })
                }
            }
        }
    }

    return [PSCustomObject]@{
        Name       = "Network Event Logs"
        Group      = "Data Link"
        Passed     = $passed
        HasWarning = $hasWarning
        Skipped    = $false
        DurationMs = [int]$sw.ElapsedMilliseconds
        Data       = [PSCustomObject]@{
            LookbackDays    = $LookbackDays
            CollisionCount  = $totalCollisions
            DhcpErrorCount  = $dhcpEvents.Count
            DnsErrorCount   = $dnsEvents.Count
            StackErrorCount = $stackEvents.Count
            WlanErrorCount  = $wlanEvents.Count
            Collisions      = $collisionEvents.ToArray()
            DhcpErrors      = $dhcpEvents.ToArray()
            DnsErrors       = $dnsEvents.ToArray()
            StackErrors     = $stackEvents.ToArray()
            WlanErrors      = $wlanEvents.ToArray()
        }
        Lines      = $lines.ToArray()
    }
}
