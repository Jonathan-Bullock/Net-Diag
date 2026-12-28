@{
    RootModule        = 'NetDiag.psm1'
    ModuleVersion     = '17.15.0'
    GUID              = '9f7c8a2d-5e41-4c9b-b2c4-16a100001610'
    Author            = 'Jonathan Bullock (Jo-Labs)'
    CompanyName       = 'Jo-Labs'
    Copyright         = '(c) Jo-Labs. All rights reserved.'
    Description       = 'Multi-threaded Windows network diagnostic tool with phased shared-context execution, VoIP/SIP ALG/STUN, CGNAT, and PathPing.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'Get-NetDiagTestRegistry',
        'New-NetDiagSharedContext',
        'Get-NetDiagInstallConfig',
        'Test-NetDiagInstalled',
        'Invoke-NetDiagInstall',
        'Get-NetDiagDataDirectory',
        'Get-NetDiagSiteConfigPath',
        'Get-NetDiagDefaultSiteConfig',
        'Import-NetDiagSiteCsv',
        'Get-NetDiagSiteConfig',
        'Get-DiscoveredSiteTargets',
        'Save-NetDiagSiteConfig',
        'Add-NetDiagSiteTarget',
        'Initialize-NetDiagSiteConfigFile',
        'Get-StaticNetworkAdapters',
        'Invoke-SwitchStaticToDHCP',
        'Invoke-DHCPRenewConsistencyTest',
        'Invoke-NetDiagSuite',
        'Invoke-ParallelPing',
        'Invoke-ParallelDnsResolve',
        'Invoke-ParallelTcpConnect',
        'Invoke-PhysicalLinkTest',
        'Invoke-DHCPAndIPHealthTest',
        'Invoke-NetworkEventLogsTest',
        'Invoke-DHCPServerTrackerTest',
        'Invoke-LocalGatewayPingTest',
        'Invoke-ISPGatewayPingTest',
        'Invoke-LatencyJitterTest',
        'Invoke-TraceRouteTest',
        'Invoke-SiteTargetsTest',
        'Invoke-DNSServersPerInterfaceTest',
        'Invoke-LocalDNSTest',
        'Invoke-PublicDNSTest',
        'Invoke-DNSHijackingTest',
        'Invoke-ExternalPingTest',
        'Invoke-PortConnectivityTest',
        'Invoke-HTTPAndCaptivePortalTest',
        'Invoke-PathMTUTest',
        'Invoke-CloudServicesTest',
        'Invoke-VoIPTest',
        'Invoke-CGNATTest',
        'Invoke-ExternalPortScanTest',
        'Invoke-SwitchLLDPTest',
        'Invoke-LANSwitchDiscoveryTest',
        'Invoke-IPConfigTask'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
