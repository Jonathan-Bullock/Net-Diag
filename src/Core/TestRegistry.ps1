# NetDiag v16.4 - Central Test Registry
# Single source of truth for test metadata, groupings, standalone build dependencies,
# the live status drawer, and the GUI's Advanced -> Individual Tests dropdown menu.

$script:NetDiagVersion = "16.4"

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
            Id                  = "DHCPAndIPHealth"
            Name                = "DHCP & IP Health"
            Group               = "Physical Link"
            Command             = "Invoke-DHCPAndIPHealthTest"
            File                = "Test-DHCPAndIPHealth.ps1"
            Helpers             = @()
            IncludeInRunAll     = $true
            IncludeInIndividual = $true
            Description         = "Checks valid DHCP assignment (no APIPA/loopback), detects public IP on local interface, static overrides, and DHCP event log errors."
        },
        [PSCustomObject]@{
            Id                  = "DHCPServerTracker"
            Name                = "DHCP Server Tracker"
            Group               = "Physical Link"
            Command             = "Invoke-DHCPServerTrackerTest"
            File                = "Test-DHCPServerTracker.ps1"
            Helpers             = @()
            IncludeInRunAll     = $true
            IncludeInIndividual = $true
            Description         = "Logs DHCP server IP/MAC to a persistent baseline file and alerts if the DHCP server MAC address changes."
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
            Id                  = "LatencyJitter"
            Name                = "Latency & Jitter"
            Group               = "GateWay"
            Command             = "Invoke-LatencyJitterTest"
            File                = "Test-LatencyJitter.ps1"
            Helpers             = @()
            IncludeInRunAll     = $true
            IncludeInIndividual = $true
            Description         = "Sends a 10-packet burst simultaneously to Local Gateway and 1.1.1.1 to isolate LAN vs WAN packet loss and jitter."
        },
        [PSCustomObject]@{
            Id                  = "TraceRoute"
            Name                = "Traceroute (1.1.1.1)"
            Group               = "GateWay"
            Command             = "Invoke-TraceRouteTest"
            File                = "Test-TraceRoute.ps1"
            Helpers             = @()
            IncludeInRunAll     = $true
            IncludeInIndividual = $true
            Description         = "Runs a fast parallel traceroute (TTL 1..20 simultaneously) with parallel reverse DNS."
        },
        [PSCustomObject]@{
            Id                  = "SiteTargets"
            Name                = "Site Devices"
            Group               = "GateWay"
            Command             = "Invoke-SiteTargetsTest"
            File                = "Test-SiteTargets.ps1"
            Helpers             = @("Invoke-ParallelPing", "Invoke-ParallelTcpConnect")
            IncludeInRunAll     = $true
            IncludeInIndividual = $true
            Description         = "Tests site-specific devices/ports configured in netdiag-site.json (skipped if none configured)."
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
            Description         = "Pings all configured DNS servers across active network interfaces in parallel and flags loopback DNS."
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
            Description         = "Tests localhost, interface DNS servers (with loopback warning), hosts file overrides, and Active Directory DCs."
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
            Description         = "Tests outbound TCP connectivity on HTTP (80), HTTPS (443), DNS-TCP (53), and Microsoft 365 (443) in parallel."
        },
        [PSCustomObject]@{
            Id                  = "HTTPAndCaptivePortal"
            Name                = "HTTP & Captive Portal"
            Group               = "External"
            Command             = "Invoke-HTTPAndCaptivePortalTest"
            File                = "Test-HTTPAndCaptivePortal.ps1"
            Helpers             = @()
            IncludeInRunAll     = $true
            IncludeInIndividual = $true
            Description         = "Runs real HTTP/HTTPS GET requests to common websites, checks for captive portals/block pages, proxy settings, and active VPNs."
        },
        [PSCustomObject]@{
            Id                  = "PathMTU"
            Name                = "Path MTU"
            Group               = "External"
            Command             = "Invoke-PathMTUTest"
            File                = "Test-PathMTU.ps1"
            Helpers             = @()
            IncludeInRunAll     = $true
            IncludeInIndividual = $true
            Description         = "Probes DontFragment payloads (1500/1428/1378/1308 MTU) in parallel to detect VPN/PPPoE MTU black holes."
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
            Id                  = "ExternalPortScan"
            Name                = "External Port Scan"
            Group               = "External"
            Command             = "Invoke-ExternalPortScanTest"
            File                = "Test-ExternalPortScan.ps1"
            Helpers             = @("Invoke-ParallelTcpConnect")
            IncludeInRunAll     = $false
            IncludeInIndividual = $true
            Description         = "Scans common external TCP ports on the detected WAN IP (or a custom host via Advanced -> Network Tools)."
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
