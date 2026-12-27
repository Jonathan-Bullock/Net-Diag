# NetDiag v16.4 - PowerShell Module Entrypoint
# Allows external scripts, RMM tools, and CLI sessions to import and run NetDiag tests headlessly.

$coreDir  = Join-Path $PSScriptRoot "Core"
$testsDir = Join-Path $PSScriptRoot "Tests"

foreach ($file in @("ParallelHelpers.ps1", "TestRegistry.ps1", "Installer.ps1", "SiteConfig.ps1", "NetworkTools.ps1")) {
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
        Runs NetDiag diagnostic tests in parallel from the CLI / RMM / automation without launching the GUI.
    .PARAMETER TestId
        Optional list of specific test IDs (from Get-NetDiagTestRegistry) to run. Omit to run all standard tests.
    .PARAMETER MaxThreads
        Maximum concurrent worker runspaces. Defaults to an automatic CPU-based thread count (8..16).
    .PARAMETER AsJson
        Output the structured results as JSON for easy ingestion into external monitoring systems.
    #>
    param(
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
    } else {
        @($registry | Where-Object { $_.IncludeInRunAll })
    }

    if ($selected.Count -eq 0) {
        throw "No matching NetDiag tests found."
    }

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $results = New-Object System.Collections.ArrayList

    # Build isolated RunspacePool with all helpers, config, and test functions loaded
    $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    $fnNames = @(
        "Invoke-ParallelPing",
        "Invoke-ParallelDnsResolve",
        "Invoke-ParallelTcpConnect",
        "Get-NetDiagDataDirectory",
        "Get-NetDiagSiteConfigPath",
        "Get-NetDiagDefaultSiteConfig",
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

    try {
        # Run PhysicalLink first if included so LocalGatewayPing can reuse its result without querying twice
        $physEntry = $selected | Where-Object { $_.Id -eq "PhysicalLink" } | Select-Object -First 1
        $physConnected = $null
        if ($physEntry) {
            $physResult = Invoke-PhysicalLinkTest
            [void]$results.Add($physResult)
            $physConnected = [bool]$physResult.Passed
        }

        $remaining = @($selected | Where-Object { $_.Id -ne "PhysicalLink" })
        $jobs = New-Object System.Collections.ArrayList

        foreach ($entry in $remaining) {
            $ps = [powershell]::Create()
            $ps.RunspacePool = $pool
            [void]$ps.AddCommand($entry.Command)
            if ($entry.Id -eq "LocalGatewayPing" -and $null -ne $physConnected) {
                [void]$ps.AddParameter("PhysicalConnected", $physConnected)
            }
            $handle = $ps.BeginInvoke()
            [void]$jobs.Add([PSCustomObject]@{ Entry = $entry; PowerShell = $ps; Handle = $handle })
        }

        foreach ($job in $jobs) {
            try {
                $out = $job.PowerShell.EndInvoke($job.Handle)
                if ($out -and $out.Count -gt 0) {
                    [void]$results.Add($out[-1])
                }
            } finally {
                try { $job.PowerShell.Dispose() } catch { }
            }
        }
    } finally {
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
        Results    = $results.ToArray()
    }

    if ($AsJson) {
        return ($payload | ConvertTo-Json -Depth 6)
    }
    return $payload
}

Export-ModuleMember -Function @(
    "Get-NetDiagTestRegistry",
    "Get-NetDiagInstallConfig",
    "Test-NetDiagInstalled",
    "Invoke-NetDiagInstall",
    "Get-NetDiagDataDirectory",
    "Get-NetDiagSiteConfigPath",
    "Get-NetDiagDefaultSiteConfig",
    "Get-NetDiagSiteConfig",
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
    "Invoke-DHCPServerTrackerTest",
    "Invoke-LocalGatewayPingTest",
    "Invoke-ISPGatewayPingTest",
    "Invoke-LatencyJitterTest",
    "Invoke-TraceRouteTest",
    "Invoke-SiteTargetsTest",
    "Invoke-DNSServersPerInterfaceTest",
    "Invoke-LocalDNSTest",
    "Invoke-PublicDNSTest",
    "Invoke-ExternalPingTest",
    "Invoke-PortConnectivityTest",
    "Invoke-HTTPAndCaptivePortalTest",
    "Invoke-PathMTUTest",
    "Invoke-CloudServicesTest",
    "Invoke-ExternalPortScanTest",
    "Invoke-IPConfigTask"
)
