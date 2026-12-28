# NetDiag v17.0 - Fast Public DNS Resolution Test
# Tests System DNS, Google DNS (8.8.8.8), and Cloudflare DNS (1.1.1.1) concurrently.
# (DNS Hijacking / Redirection moved to Advanced -> Test-DNSHijacking.ps1 so standard runs stay fast.)

function Invoke-PublicDNSTest {
    param(
        [hashtable]$Context = $null,
        [hashtable]$CancelFlag = $null
    )

    $sw      = [System.Diagnostics.Stopwatch]::StartNew()
    $success = $false
    $color   = "Red"
    $text    = "Public DNS Resolution Test:`r`n"

    $testDomains      = @("google.com", "cloudflare.com")
    $publicDnsServers = @("8.8.8.8", "1.1.1.1")

    $sysData = New-Object System.Collections.ArrayList
    $pubData = New-Object System.Collections.ArrayList

    # 1. Start async System DNS lookups immediately
    $sysTasks = New-Object System.Collections.ArrayList
    foreach ($domain in $testDomains) {
        try {
            $t = [System.Net.Dns]::GetHostAddressesAsync($domain)
            [void]$sysTasks.Add([PSCustomObject]@{ Domain = $domain; Task = $t; StartError = $null })
        } catch {
            [void]$sysTasks.Add([PSCustomObject]@{ Domain = $domain; Task = $null; StartError = $_.Exception.Message })
        }
    }

    # 2. Run public DNS server queries concurrently
    $dnsQueries = New-Object System.Collections.ArrayList
    foreach ($server in $publicDnsServers) {
        foreach ($domain in $testDomains) {
            [void]$dnsQueries.Add([PSCustomObject]@{
                Label        = "PUB|$server|$domain"
                Name         = $domain
                Server       = $server
                Type         = $null
                QuickTimeout = $true
                DnsOnly      = $false
            })
        }
    }

    $dnsResults = @(Invoke-ParallelDnsResolve -Queries @($dnsQueries) -MaxThreads 4 -CancelFlag $CancelFlag)
    $dnsLookup  = @{}
    foreach ($dr in $dnsResults) { $dnsLookup[$dr.Label] = $dr }

    # 3. Collect System DNS results
    foreach ($st in $sysTasks) {
        try {
            if ($st.Task) {
                $addrs = $st.Task.GetAwaiter().GetResult()
                if ($addrs -and $addrs.Count -gt 0) {
                    [void]$sysData.Add([PSCustomObject]@{ Domain = $st.Domain; Success = $true; Error = $null })
                    $text   += " - $($st.Domain) resolution (System DNS): PASSED`r`n"
                    $success = $true
                    $color   = "Green"
                } else {
                    [void]$sysData.Add([PSCustomObject]@{ Domain = $st.Domain; Success = $false; Error = "No addresses returned" })
                    $text   += " - $($st.Domain) resolution (System DNS): FAILED`r`n"
                }
            } else {
                [void]$sysData.Add([PSCustomObject]@{ Domain = $st.Domain; Success = $false; Error = $st.StartError })
                $text += " - $($st.Domain) resolution (System DNS): FAILED (Error: $($st.StartError))`r`n"
            }
        } catch {
            $errMsg = if ($_.Exception.InnerException) { $_.Exception.InnerException.Message } else { $_.Exception.Message }
            [void]$sysData.Add([PSCustomObject]@{ Domain = $st.Domain; Success = $false; Error = $errMsg })
            $text += " - $($st.Domain) resolution (System DNS): FAILED (Error: $errMsg)`r`n"
        }
    }

    # 4. Collect Public DNS server results
    foreach ($server in $publicDnsServers) {
        foreach ($domain in $testDomains) {
            $dr = $dnsLookup["PUB|$server|$domain"]
            $ok = ($null -ne $dr -and $dr.Success)
            [void]$pubData.Add([PSCustomObject]@{
                Server  = $server
                Domain  = $domain
                Success = $ok
                Error   = if ($dr) { $dr.ErrorMessage } else { $null }
            })
            if ($ok) {
                $text   += " - ${domain} resolution (DNS ${server}): PASSED`r`n"
                $success = $true
                $color   = "Green"
            } else {
                $errInfo = if ($dr -and $dr.ErrorMessage) { " (Error: $($dr.ErrorMessage))" } else { "" }
                $text   += " - ${domain} resolution (DNS ${server}): FAILED${errInfo}`r`n"
            }
        }
    }

    $sw.Stop()
    $elapsedSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)
    $text = $text -replace "^Public DNS Resolution Test:", "Public DNS Resolution Test (${elapsedSec}s):"

    return [PSCustomObject]@{
        Name       = "Public DNS"
        Group      = "DNS"
        Passed     = $success
        HasWarning = $false
        Skipped    = $false
        DurationMs = [int]$sw.ElapsedMilliseconds
        Data       = [PSCustomObject]@{
            SystemDns = $sysData.ToArray()
            PublicDns = $pubData.ToArray()
        }
        Lines      = @(@{ Text = $text.TrimEnd(); Color = $color })
    }
}
