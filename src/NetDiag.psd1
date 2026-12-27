@{
    RootModule        = 'NetDiag.psm1'
    ModuleVersion     = '16.2.0'
    GUID              = '9f7c8a2d-5e41-4c9b-b2c4-16a100001610'
    Author            = 'Jonathan Bullock (Jo-Labs)'
    CompanyName       = 'Jo-Labs'
    Copyright         = '(c) Jo-Labs. All rights reserved.'
    Description       = 'Multi-threaded Windows network diagnostic tests usable standalone, via CLI/RMM, or via the NetDiag GUI.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'Get-NetDiagTestRegistry',
        'Get-NetDiagInstallConfig',
        'Test-NetDiagInstalled',
        'Invoke-NetDiagInstall',
        'Invoke-NetDiagSuite',
        'Invoke-ParallelPing',
        'Invoke-ParallelDnsResolve',
        'Invoke-ParallelTcpConnect',
        'Invoke-PhysicalLinkTest',
        'Invoke-DHCPAndIPHealthTest',
        'Invoke-LocalGatewayPingTest',
        'Invoke-ISPGatewayPingTest',
        'Invoke-LatencyJitterTest',
        'Invoke-TraceRouteTest',
        'Invoke-DNSServersPerInterfaceTest',
        'Invoke-LocalDNSTest',
        'Invoke-PublicDNSTest',
        'Invoke-ExternalPingTest',
        'Invoke-PortConnectivityTest',
        'Invoke-HTTPAndCaptivePortalTest',
        'Invoke-PathMTUTest',
        'Invoke-CloudServicesTest',
        'Invoke-IPConfigTask'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
