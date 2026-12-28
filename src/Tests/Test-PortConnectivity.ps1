# NetDiag v16.1 - Port Connectivity Test (UI-free modular test)

function Invoke-PortConnectivityTest {
    param(
        [hashtable]$Context = $null,
        [hashtable]$CancelFlag = $null
    )

    $sw          = [System.Diagnostics.Stopwatch]::StartNew()
    $success     = $false
    $color       = "Red"
    $text        = "Port Connectivity Test:`r`n"
    $testTargets = @(
        @{ Host = "google.com";                Port = 80;  Name = "HTTP"            },
        @{ Host = "google.com";                Port = 443; Name = "HTTPS"           },
        @{ Host = "1.1.1.1";                   Port = 53;  Name = "DNS-TCP"         },
        @{ Host = "login.microsoftonline.com"; Port = 443; Name = "Microsoft 365"   }
    )

    $tcpResults = @(Invoke-ParallelTcpConnect -Targets $testTargets -TimeoutMs 3000 -CancelFlag $CancelFlag)
    foreach ($tr in $tcpResults) {
        if ($tr.Connected) {
            $text   += " - $($tr.Name) ($($tr.Host):$($tr.Port)): PASSED ($($tr.RoundtripMs) ms)`r`n"
            $success = $true
            $color   = "Green"
        } else {
            $text   += " - $($tr.Name) ($($tr.Host):$($tr.Port)): FAILED`r`n"
        }
    }

    $sw.Stop()
    $elapsedSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)
    $text = $text -replace "^Port Connectivity Test:", "Port Connectivity Test (${elapsedSec}s):"

    return [PSCustomObject]@{
        Name       = "Port Connectivity"
        Group      = "External"
        Passed     = $success
        Skipped    = $false
        DurationMs = [int]$sw.ElapsedMilliseconds
        Data       = $tcpResults
        Lines      = @(@{ Text = $text.TrimEnd(); Color = $color })
    }
}
