# NetDiag v17.0 - PowerShell Module Entrypoint
# Allows CLI sessions and external scripts to run NetDiag tests with phased shared-context execution.

$coreDir  = Join-Path $PSScriptRoot "Core"
$testsDir = Join-Path $PSScriptRoot "Tests"

foreach ($file in @("ParallelHelpers.ps1", "SharedContext.ps1", "TestRegistry.ps1", "Installer.ps1", "SiteConfig.ps1", "NetworkTools.ps1")) {
    $fullPath = Join-Path $coreDir $file
    if (Test-Path -Path $fullPath) {
        . $fullPath
    }
}

foreach ($entry in (Get-NetDiagTestRegistry)) {
    $testPath = Join-Path $testsDir $entry.File
    if (Test-Path -Path $testPath) {
        . $testPath
    }
}

function Invoke-NetDiagSuite {
    <#
    .SYNOPSIS
        Runs NetDiag diagnostic tests in parallel using the 3-phase shared-context pipeline.
    .PARAMETER IncludeAdvanced
        Include Advanced tier tests (VoIP/STUN/SIP ALG, CGNAT, DNS Hijacking, Path MTU, DHCP Server Tracker).
    .PARAMETER TestId
        Optional list of specific test IDs (from Get-NetDiagTestRegistry) to run.
    .PARAMETER MaxThreads
        Maximum concurrent worker runspaces. Defaults to 8..16 based on CPU count.
    .PARAMETER AsJson
        Output the structured results as JSON.
    #>
    param(
        [switch]$IncludeAdvanced,
        [string[]]$TestId = @(),
        [int]$MaxThreads = 0,
        [switch]$AsJson
    )

    if ($MaxThreads -le 0) {
        $MaxThreads = [Math]::Min(16, [Math]::Max(8, [Environment]::ProcessorCount * 2))
    }

    $registry = Get-NetDiagTestRegistry
    $selected = if ($TestId -and $TestId.Count -gt 0) {
        @($registry | Where-Object { $TestId -contains $_.Id -or $TestId -contains $_.Name })
    } elseif ($IncludeAdvanced) {
        @($registry | Where-Object { $_.IncludeInAdvancedSuite })
    } else {
        @($registry | Where-Object { $_.IncludeInRunAll })
    }

    if ($selected.Count -eq 0) {
        throw "No matching NetDiag tests found."
    }

    $sw      = [System.Diagnostics.Stopwatch]::StartNew()
    $results = New-Object System.Collections.ArrayList
    $context = New-NetDiagSharedContext

    $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    $fnNames = @(
        "Invoke-ParallelPing",
        "Invoke-ParallelDnsResolve",
        "Invoke-ParallelTcpConnect",
        "New-NetDiagSharedContext",
        "Get-NetDiagDataDirectory",
        "Get-NetDiagSiteConfigPath",
        "Get-NetDiagDefaultSiteConfig",
        "Import-NetDiagSiteCsv",
        "Get-NetDiagSiteConfig",
        "Get-StaticNetworkAdapters",
        "Invoke-DHCPRenewConsistencyTest"
    ) + @($registry | ForEach-Object { $_.Command })

    foreach ($fnName in ($fnNames | Select-Object -Unique)) {
        $cmd = Get-Command -Name $fnName -CommandType Function -ErrorAction Stop
        $iss.Commands.Add((New-Object System.Management.Automation.Runspaces.SessionStateFunctionEntry($fnName, $cmd.Definition)))
    }

    $pool = [runspacefactory]::CreateRunspacePool($iss)
    [void]$pool.SetMinRunspaces(1)
    [void]$pool.SetMaxRunspaces($MaxThreads)
    try { $pool.ApartmentState = "MTA" } catch { }
    try { $pool.ThreadOptions  = "ReuseThread" } catch { }
    $pool.Open()

    $allJobs = New-Object System.Collections.ArrayList
    try {
        foreach ($phaseNum in @(1, 2, 3)) {
            $phaseItems = @($selected | Where-Object { $_.Phase -eq $phaseNum })
            if ($phaseItems.Count -eq 0) { continue }

            $jobs = New-Object System.Collections.ArrayList
            foreach ($entry in $phaseItems) {
                $ps = [powershell]::Create()
                $ps.RunspacePool = $pool
                [void]$ps.AddCommand($entry.Command)
                [void]$ps.AddParameter("Context", $context)
                $handle = $ps.BeginInvoke()
                $jobObj = [PSCustomObject]@{ Entry = $entry; PowerShell = $ps; Handle = $handle; Disposed = $false }
                [void]$jobs.Add($jobObj)
                [void]$allJobs.Add($jobObj)
            }

            foreach ($job in $jobs) {
                try {
                    $out = $job.PowerShell.EndInvoke($job.Handle)
                    if ($out -and $out.Count -gt 0) {
                        [void]$results.Add($out[-1])
                    }
                } finally {
                    try { $job.PowerShell.Dispose() } catch { }
                    $job.Disposed = $true
                }
            }
        }
    } finally {
        # End-of-run cleanup: guarantee no orphaned worker pipelines remain active
        foreach ($j in @($allJobs)) {
            if ($j -and -not $j.Disposed -and $j.PowerShell) {
                try { [void]$j.PowerShell.BeginStop($null, $null) } catch { }
                try { $j.PowerShell.Dispose() } catch { }
                $j.Disposed = $true
            }
        }
        $allJobs.Clear()
        try { $pool.Close() } catch { }
        try { $pool.Dispose() } catch { }
    }

    $sw.Stop()
    $payload = [PSCustomObject]@{
        Version    = $script:NetDiagVersion
        Computer   = $env:COMPUTERNAME
        Timestamp  = (Get-Date).ToString("o")
        DurationMs = [int]$sw.ElapsedMilliseconds
        AllPassed  = (@($results | Where-Object { -not $_.Skipped -and -not $_.Passed }).Count -eq 0)
        HasWarning = (@($results | Where-Object { $_.HasWarning }).Count -gt 0)
        Results    = $results.ToArray()
    }

    if ($AsJson) {
        return ($payload | ConvertTo-Json -Depth 6)
    }
    return $payload
}

Export-ModuleMember -Function @(
    "Get-NetDiagTestRegistry",
    "New-NetDiagSharedContext",
    "Get-NetDiagInstallConfig",
    "Test-NetDiagInstalled",
    "Invoke-NetDiagInstall",
    "Get-NetDiagDataDirectory",
    "Get-NetDiagSiteConfigPath",
    "Get-NetDiagDefaultSiteConfig",
    "Import-NetDiagSiteCsv",
    "Get-NetDiagSiteConfig",
    "Get-DiscoveredSiteTargets",
    "Save-NetDiagSiteConfig",
    "Add-NetDiagSiteTarget",
    "Initialize-NetDiagSiteConfigFile",
    "Get-StaticNetworkAdapters",
    "Invoke-SwitchStaticToDHCP",
    "Invoke-DHCPRenewConsistencyTest",
    "Invoke-NetDiagSuite",
    "Invoke-ParallelPing",
    "Invoke-ParallelDnsResolve",
    "Invoke-ParallelTcpConnect",
    "Invoke-PhysicalLinkTest",
    "Invoke-DHCPAndIPHealthTest",
    "Invoke-NetworkEventLogsTest",
    "Invoke-DHCPServerTrackerTest",
    "Invoke-LocalGatewayPingTest",
    "Invoke-ISPGatewayPingTest",
    "Invoke-LatencyJitterTest",
    "Invoke-TraceRouteTest",
    "Invoke-SiteTargetsTest",
    "Invoke-DNSServersPerInterfaceTest",
    "Invoke-LocalDNSTest",
    "Invoke-PublicDNSTest",
    "Invoke-DNSHijackingTest",
    "Invoke-ExternalPingTest",
    "Invoke-PortConnectivityTest",
    "Invoke-HTTPAndCaptivePortalTest",
    "Invoke-PathMTUTest",
    "Invoke-CloudServicesTest",
    "Invoke-VoIPTest",
    "Invoke-CGNATTest",
    "Invoke-ExternalPortScanTest",
    "Invoke-SwitchLLDPTest",
    "Invoke-LANSwitchDiscoveryTest",
    "Invoke-IPConfigTask"
)
