# NetDiag v16.1 - Central Test Registry
# Single source of truth for test metadata, groupings, standalone build dependencies,
# and the GUI's Advanced -> Individual Tests dropdown menu.

$script:NetDiagVersion = "16.1"

function Get-NetDiagTestRegistry {
    return @(
        [PSCustomObject]@{
            Id                  = "PhysicalLink"
            Name                = "Physical Link"
            Group               = "Physical Link"
            Command             = "Invoke-PhysicalLinkTest"
            File                = "Test-PhysicalLink.ps1"
            Helpers             = @()
            IncludeInRunAll     = $true
            IncludeInIndividual = $true
            Description         = "Checks if network adapters have a physical link and reports Wi-Fi signal strength."
        },
        [PSCustomObject]@{
            Id                  = "LocalGatewayPing"
            Name                = "Local Gateway Ping"
            Group               = "GateWay"
            Command             = "Invoke-LocalGatewayPingTest"
            File                = "Test-LocalGatewayPing.ps1"
            Helpers             = @("Invoke-ParallelPing")
            IncludeInRunAll     = $true
            IncludeInIndividual = $true
            Description         = "Pings all configured default gateways in parallel."
        },
        [PSCustomObject]@{
            Id                  = "ISPGatewayPing"
            Name                = "ISP Gateway Ping"
            Group               = "GateWay"
            Command             = "Invoke-ISPGatewayPingTest"
            File                = "Test-ISPGatewayPing.ps1"
            Helpers             = @("Invoke-ParallelPing")
            IncludeInRunAll     = $true
            IncludeInIndividual = $true
            Description         = "Looks up public WAN IP/ISP via ipinfo.io and pings the WAN IP."
        },
        [PSCustomObject]@{
            Id                  = "DNSServersPerInterface"
            Name                = "DNS Servers per Interface"
            Group               = "DNS"
            Command             = "Invoke-DNSServersPerInterfaceTest"
            File                = "Test-DNSServersPerInterface.ps1"
            Helpers             = @("Invoke-ParallelPing")
            IncludeInRunAll     = $true
            IncludeInIndividual = $true
            Description         = "Pings all configured DNS servers across active network interfaces in parallel."
        },
        [PSCustomObject]@{
            Id                  = "LocalDNS"
            Name                = "Local DNS"
            Group               = "DNS"
            Command             = "Invoke-LocalDNSTest"
            File                = "Test-LocalDNS.ps1"
            Helpers             = @("Invoke-ParallelPing", "Invoke-ParallelDnsResolve")
            IncludeInRunAll     = $true
            IncludeInIndividual = $true
            Description         = "Tests localhost resolution, interface DNS servers, and Active Directory domain controllers."
        },
        [PSCustomObject]@{
            Id                  = "PublicDNS"
            Name                = "Public DNS"
            Group               = "DNS"
            Command             = "Invoke-PublicDNSTest"
            File                = "Test-PublicDNS.ps1"
            Helpers             = @("Invoke-ParallelDnsResolve")
            IncludeInRunAll     = $true
            IncludeInIndividual = $true
            Description         = "Tests system DNS, public DNS resolvers (8.8.8.8 / 1.1.1.1), and checks for DNS hijacking."
        },
        [PSCustomObject]@{
            Id                  = "ExternalPing"
            Name                = "External Ping"
            Group               = "External"
            Command             = "Invoke-ExternalPingTest"
            File                = "Test-ExternalPing.ps1"
            Helpers             = @("Invoke-ParallelPing")
            IncludeInRunAll     = $true
            IncludeInIndividual = $true
            Description         = "Pings Google (8.8.8.8) and Cloudflare (1.1.1.1) public DNS servers in parallel."
        },
        [PSCustomObject]@{
            Id                  = "PortConnectivity"
            Name                = "Port Connectivity"
            Group               = "External"
            Command             = "Invoke-PortConnectivityTest"
            File                = "Test-PortConnectivity.ps1"
            Helpers             = @("Invoke-ParallelTcpConnect")
            IncludeInRunAll     = $true
            IncludeInIndividual = $true
            Description         = "Tests outbound TCP connectivity on HTTP (80) and HTTPS (443) in parallel."
        },
        [PSCustomObject]@{
            Id                  = "CloudServices"
            Name                = "Cloud Services"
            Group               = "External"
            Command             = "Invoke-CloudServicesTest"
            File                = "Test-CloudServices.ps1"
            Helpers             = @("Invoke-ParallelPing")
            IncludeInRunAll     = $true
            IncludeInIndividual = $true
            Description         = "Pings 15 major cloud and public infrastructure endpoints concurrently."
        },
        [PSCustomObject]@{
            Id                  = "IPConfig"
            Name                = "IP Configuration"
            Group               = "Advanced"
            Command             = "Invoke-IPConfigTask"
            File                = "Get-IPConfig.ps1"
            Helpers             = @()
            IncludeInRunAll     = $false
            IncludeInIndividual = $false
            Description         = "Displays down/up network adapters and full IP configuration."
        }
    )
}
