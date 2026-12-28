# NetDiag v17.0 - Advanced DNS Hijacking & Redirection Test
# Separated from standard Public DNS so everyday runs stay fast without waiting on intentional timeouts.
# Checks:
#   1. Querying unreachable fake DNS server 5.5.5.5 (detects transparent DNS interception e.g. Xfinity SecurityEdge)
#   2. Querying guaranteed nonexistent .invalid domain (detects ISP NXDOMAIN search-page redirection)

function Invoke-DNSHijackingTest {
    param(
        [hashtable]$Context = $null,
        [hashtable]$CancelFlag = $null
    )

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $text           = "DNS Hijacking & Redirection Test:`r`n"
    $hijackDetected = $false
    $nxRedirected   = $false

    $fakeServer   = "5.5.5.5"
    $validHost    = "google.com"
    $fakeNxDomain = "netdiag-nxcheck-" + ([Guid]::NewGuid().ToString("N").Substring(0, 10)) + ".invalid"

    $queries = @(
        [PSCustomObject]@{
            Label        = "FAKE_SERVER"
            Name         = $validHost
            Server       = $fakeServer
            Type         = $null
            QuickTimeout = $true
            DnsOnly      = $true
        },
        [PSCustomObject]@{
            Label        = "NXDOMAIN"
            Name         = $fakeNxDomain
            Server       = $null
            Type         = "A"
            QuickTimeout = $true
            DnsOnly      = $true
        }
    )

    $results = @(Invoke-ParallelDnsResolve -Queries $queries -MaxThreads 2 -CancelFlag $CancelFlag)
    $lookup  = @{}
    foreach ($r in $results) { $lookup[$r.Label] = $r }

    # 1. Fake DNS server 5.5.5.5 check
    $text += " - Transparent DNS Proxy Check (Fake Server $fakeServer -> $validHost):`r`n"
    $fakeRes = $lookup["FAKE_SERVER"]
    if ($fakeRes -and $fakeRes.Success) {
        $hijackDetected = $true
        $text += "   - WARNING: DNS Hijacking / Transparent Proxy DETECTED (e.g., Xfinity SecurityEdge, captive portal, or firewall DNS interception)`r`n"
    } elseif ($fakeRes -and $fakeRes.IsTimeout) {
        $text += "   - PASSED: Timed out as expected (no transparent DNS hijacking detected)`r`n"
    } else {
        $errInfo = if ($fakeRes -and $fakeRes.ErrorId) { $fakeRes.ErrorId } else { "No response" }
        $text += "   - PASSED/INCONCLUSIVE: Fake server did not answer ($errInfo)`r`n"
    }

    # 2. NXDOMAIN redirection check
    $text += " - NXDOMAIN Redirection Check ($fakeNxDomain):`r`n"
    $nxRes = $lookup["NXDOMAIN"]
    if ($nxRes -and $nxRes.Success) {
        $nxRedirected = $true
        $ips = @($nxRes.Records | Where-Object { $_.IPAddress } | ForEach-Object { $_.IPAddress }) -join ", "
        $text += "   - WARNING: NXDOMAIN Redirection DETECTED (nonexistent domain resolved to: $ips)`r`n"
    } else {
        $text += "   - PASSED: Nonexistent domain properly returned NXDOMAIN / unresolved`r`n"
    }

    $sw.Stop()
    $elapsedSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)
    $text = $text -replace "^DNS Hijacking & Redirection Test:", "DNS Hijacking & Redirection Test (${elapsedSec}s):"

    $hasIssue = ($hijackDetected -or $nxRedirected)
    $passed   = (-not $hasIssue)
    $color    = if ($hasIssue) { "Red" } else { "Green" }

    return [PSCustomObject]@{
        Name       = "DNS Hijacking Check"
        Group      = "External"
        Passed     = $passed
        HasWarning = $hasIssue
        Skipped    = $false
        DurationMs = [int]$sw.ElapsedMilliseconds
        Data       = [PSCustomObject]@{
            TransparentHijackDetected = $hijackDetected
            NxdomainRedirectDetected  = $nxRedirected
        }
        Lines      = @(@{ Text = $text.TrimEnd(); Color = $color })
    }
}
