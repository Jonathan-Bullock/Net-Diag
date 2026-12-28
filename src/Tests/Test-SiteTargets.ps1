# NetDiag v17.3 - Site-Specific Device & Service Check (Issue #8)
# Reads targets from netdiag-site.csv (Name,Host,Port) or in-memory CustomTargets and tests ICMP ping + optional TCP port in parallel.

function Invoke-SiteTargetsTest {
    param(
        [string]$ConfigPath = $null,
        [object[]]$CustomTargets = $null,
        [string]$SiteName = $null,
        [hashtable]$Context = $null,
        [hashtable]$CancelFlag = $null
    )

    $sw = [System.Diagnostics.Stopwatch]::StartNew()

    # Support in-memory targets (portable, zero-file mode) OR optional netdiag-site.csv
    $siteCfg = $null
    if ($CustomTargets -and $CustomTargets.Count -gt 0) {
        $siteCfg = [PSCustomObject]@{
            ConfigPath    = "(In-Memory / Portable)"
            Exists        = $true
            SiteName      = if ($SiteName) { $SiteName } else { "Site Devices" }
            CustomTargets = @($CustomTargets)
            LoadError     = $null
        }
    } elseif (Get-Command -Name "Get-NetDiagSiteConfig" -ErrorAction SilentlyContinue) {
        $siteCfg = Get-NetDiagSiteConfig -ConfigPath $ConfigPath
    } else {
        $candidatePaths = @()
        if ($ConfigPath) { $candidatePaths += $ConfigPath }
        $candidatePaths += @(
            (Join-Path (Get-Location).Path "netdiag-site.csv"),
            (Join-Path (Join-Path $env:ProgramData "NetDiag") "netdiag-site.csv"),
            (Join-Path (Join-Path $env:APPDATA "NetDiag") "netdiag-site.csv")
        )
        $found = $candidatePaths | Where-Object { $_ -and (Test-Path -Path $_) } | Select-Object -First 1
        if ($found) {
            try {
                $rawLines = @(Get-Content -Path $found -ErrorAction Stop | Where-Object {
                    -not [string]::IsNullOrWhiteSpace($_) -and -not $_.TrimStart().StartsWith("#")
                })
                $parsedTargets = New-Object System.Collections.ArrayList
                if ($rawLines.Count -gt 0) {
                    foreach ($r in @($rawLines | ConvertFrom-Csv)) {
                        $hVal = if ($r.PSObject.Properties["Host"] -and $r.Host) { $r.Host.ToString().Trim() } elseif ($r.PSObject.Properties["IP"] -and $r.IP) { $r.IP.ToString().Trim() } else { "" }
                        if ([string]::IsNullOrWhiteSpace($hVal)) { continue }
                        $nVal = if ($r.PSObject.Properties["Name"] -and -not [string]::IsNullOrWhiteSpace("$($r.Name)")) { $r.Name.ToString().Trim() } else { $hVal }
                        $pVal = 0
                        if ($r.PSObject.Properties["Port"] -and -not [string]::IsNullOrWhiteSpace("$($r.Port)")) {
                            $tmpP = 0
                            if ([int]::TryParse($r.Port.ToString().Trim(), [ref]$tmpP) -and $tmpP -ge 0 -and $tmpP -le 65535) { $pVal = $tmpP }
                        }
                        [void]$parsedTargets.Add([PSCustomObject]@{ Name = $nVal; Host = $hVal; Port = $pVal })
                    }
                }
                $baseName = [System.IO.Path]::GetFileNameWithoutExtension($found)
                $siteLbl  = if ($baseName -and $baseName -ne "netdiag-site") { $baseName } else { "Site Devices" }
                $siteCfg = [PSCustomObject]@{
                    ConfigPath    = $found
                    Exists        = $true
                    SiteName      = $siteLbl
                    CustomTargets = $parsedTargets.ToArray()
                    LoadError     = $null
                }
            } catch {
                $siteCfg = [PSCustomObject]@{ ConfigPath = $found; Exists = $true; SiteName = "Site Devices"; CustomTargets = @(); LoadError = $_.Exception.Message }
            }
        } else {
            $siteCfg = [PSCustomObject]@{ ConfigPath = "(None)"; Exists = $false; SiteName = "Site Devices"; CustomTargets = @(); LoadError = $null }
        }
    }

    if ($siteCfg.LoadError) {
        $sw.Stop()
        return [PSCustomObject]@{
            Name       = "Site Devices"
            Group      = "Beta"
            Passed     = $false
            Skipped    = $false
            DurationMs = [int]$sw.ElapsedMilliseconds
            Data       = $siteCfg
            Lines      = @(@{ Text = "Site Devices Test: FAILED`r`n - Invalid CSV in $($siteCfg.ConfigPath): $($siteCfg.LoadError)"; Color = "Red" })
        }
    }

    $targets = @($siteCfg.CustomTargets | Where-Object { $_.Host })
    if ($targets.Count -eq 0) {
        $sw.Stop()
        return [PSCustomObject]@{
            Name       = "Site Devices"
            Group      = "Beta"
            Passed     = $false
            Skipped    = $true
            DurationMs = [int]$sw.ElapsedMilliseconds
            Data       = $siteCfg
            Lines      = @(@{
                Text  = "Site Devices Test: SKIPPED`r`n - No custom site targets configured.`r`n - Open Advanced -> Beta Tests (Admin) -> Site Devices (CSV) -> Configure & Run Site Devices..."
                Color = "Black"
            })
        }
    }

    $text = "Site Devices Test ($($siteCfg.SiteName)):`r`n"

    # Parallel ICMP ping for all configured hosts
    $hosts       = @($targets | ForEach-Object { $_.Host } | Select-Object -Unique)
    $pingResults = @(Invoke-ParallelPing -Targets $hosts -Count 2 -TimeoutMs 1000 -CancelFlag $CancelFlag)
    $pingLookup  = @{}
    foreach ($pr in $pingResults) { $pingLookup[$pr.Target] = $pr }

    # Parallel TCP connect for targets that also specify a Port > 0
    $tcpTargets = @($targets | Where-Object { $_.Port -and [int]$_.Port -gt 0 } | ForEach-Object {
        @{ Name = "$($_.Name)"; Host = "$($_.Host)"; Port = [int]$_.Port }
    })
    $tcpLookup = @{}
    if ($tcpTargets.Count -gt 0) {
        $tcpResults = @(Invoke-ParallelTcpConnect -Targets $tcpTargets -TimeoutMs 2500 -CancelFlag $CancelFlag)
        foreach ($tr in $tcpResults) {
            $tcpLookup["$($tr.Host):$($tr.Port)"] = $tr
        }
    }

    $passCount = 0
    $failCount = 0
    $rows      = New-Object System.Collections.ArrayList

    foreach ($t in $targets) {
        $pr = $pingLookup[$t.Host]
        $pingOk = ($null -ne $pr -and $pr.Success)
        $hasPort = ($t.Port -and [int]$t.Port -gt 0)
        $portOk  = $true
        $portLabel = "-"

        if ($hasPort) {
            $tr = $tcpLookup["$($t.Host):$([int]$t.Port)"]
            $portOk = ($null -ne $tr -and $tr.Connected)
            $portLabel = if ($portOk) { "$($t.Port) OPEN ($($tr.RoundtripMs)ms)" } else { "$($t.Port) CLOSED" }
        }

        $targetOk = if ($hasPort) { ($pingOk -or $portOk) -and $portOk } else { $pingOk }
        if ($targetOk) { $passCount++ } else { $failCount++ }

        [void]$rows.Add([PSCustomObject]@{
            Device = if ($t.Name) { $t.Name } else { $t.Host }
            Host   = $t.Host
            Ping   = if ($pingOk) { "PASS ($($pr.RoundtripTime)ms)" } else { "FAIL" }
            Port   = $portLabel
            Result = if ($targetOk) { "PASSED" } else { "FAILED" }
        })
    }

    $table = ($rows | Format-Table Device, Host, Ping, Port, Result -AutoSize | Out-String -Width 120).Trim()
    $text += "$table`r`n"
    $text += "Config: $($siteCfg.ConfigPath) ($passCount of $($targets.Count) reachable)`r`n"

    $sw.Stop()
    $elapsedSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)
    $text = $text -replace "^Site Devices Test", "Site Devices Test (${elapsedSec}s) -"

    $passed = ($failCount -eq 0 -and $passCount -gt 0)
    $color  = if ($passed) { "Green" } elseif ($passCount -gt 0) { "DarkOrange" } else { "Red" }

    return [PSCustomObject]@{
        Name       = "Site Devices"
        Group      = "Beta"
        Passed     = $passed
        Skipped    = $false
        DurationMs = [int]$sw.ElapsedMilliseconds
        Data       = [PSCustomObject]@{
            SiteName   = $siteCfg.SiteName
            ConfigPath = $siteCfg.ConfigPath
            Targets    = $rows.ToArray()
        }
        Lines      = @(@{ Text = $text.TrimEnd(); Color = $color })
    }
}
