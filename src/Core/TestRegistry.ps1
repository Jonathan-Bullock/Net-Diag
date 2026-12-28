# NetDiag v17.1 - Central Test Registry
# Single source of truth for Standard vs. Advanced tiers, phased execution, standalone dependencies,
# the Live Status & Quick Run drawer, and the floating Pop-Out Individual Tests window.

$script:NetDiagVersion = "17.15"

function Get-NetDiagTestRegistry {
    return @(
        # ---------------- Standard Tier (Run All Tests - fast, 100% portable, zero disk writes) ----------------
        [PSCustomObject]@{
            Id                     = "PhysicalLink"
            Name                   = "Data Link"
            Group                  = "Data Link"
            Tier                   = "Standard"
            Phase                  = 1
            Command                = "Invoke-PhysicalLinkTest"
            File                   = "Test-PhysicalLink.ps1"
            Helpers                = @()
            IncludeInRunAll        = $true
            IncludeInAdvancedSuite = $true
            IncludeInIndividual    = $true
            Description            = "Checks active wired Ethernet and Wi-Fi adapters (link speed, MAC, SSID, and Wi-Fi signal strength)."
        },
        [PSCustomObject]@{
            Id                     = "DHCPAndIPHealth"
            Name                   = "DHCP & IP Health"
            Group                  = "Data Link"
            Tier                   = "Standard"
            Phase                  = 2
            Command                = "Invoke-DHCPAndIPHealthTest"
            File                   = "Test-DHCPAndIPHealth.ps1"
            Helpers                = @()
            IncludeInRunAll        = $true
            IncludeInAdvancedSuite = $true
            IncludeInIndividual    = $true
            Description            = "Checks valid DHCP assignment (no APIPA/loopback), detects public IP on local interface, static overrides, and DHCP event log errors."
        },
        [PSCustomObject]@{
            Id                     = "NetworkEventLogs"
            Name                   = "Network Event Logs"
            Group                  = "Data Link"
            Tier                   = "Standard"
            Phase                  = 2
            Command                = "Invoke-NetworkEventLogsTest"
            File                   = "Test-NetworkEventLogs.ps1"
            Helpers                = @()
            IncludeInRunAll        = $true
            IncludeInAdvancedSuite = $true
            IncludeInIndividual    = $true
            Description            = "Scans Windows event logs (last 3 days) for IP/DHCP address collisions (4199/1005), DHCP lease/NAK failures, DNS timeouts (1014), NDIS/TCP/IP resets, and WLAN errors."
        },
        [PSCustomObject]@{
            Id                     = "LocalGatewayPing"
            Name                   = "Local Gateway Ping"
            Group                  = "GateWay"
            Tier                   = "Standard"
            Phase                  = 2
            Command                = "Invoke-LocalGatewayPingTest"
            File                   = "Test-LocalGatewayPing.ps1"
            Helpers                = @("Invoke-ParallelPing")
            IncludeInRunAll        = $true
            IncludeInAdvancedSuite = $true
            IncludeInIndividual    = $true
            Description            = "Pings all configured default gateways in parallel."
        },
        [PSCustomObject]@{
            Id                     = "ISPGatewayPing"
            Name                   = "ISP Gateway Ping"
            Group                  = "GateWay"
            Tier                   = "Standard"
            Phase                  = 2
            Command                = "Invoke-ISPGatewayPingTest"
            File                   = "Test-ISPGatewayPing.ps1"
            Helpers                = @("Invoke-ParallelPing")
            IncludeInRunAll        = $true
            IncludeInAdvancedSuite = $true
            IncludeInIndividual    = $true
            Description            = "Looks up public WAN IP/ISP via ipinfo.io (shared across phases) and pings the WAN IP."
        },
        [PSCustomObject]@{
            Id                     = "LatencyJitter"
            Name                   = "Latency & Jitter"
            Group                  = "GateWay"
            Tier                   = "Standard"
            Phase                  = 2
            Command                = "Invoke-LatencyJitterTest"
            File                   = "Test-LatencyJitter.ps1"
            Helpers                = @()
            IncludeInRunAll        = $true
            IncludeInAdvancedSuite = $true
            IncludeInIndividual    = $true
            Description            = "Sends a 10-packet burst simultaneously to Local Gateway and 1.1.1.1 to isolate LAN vs WAN loss and jitter."
        },
        [PSCustomObject]@{
            Id                     = "TraceRoute"
            Name                   = "Traceroute / PathPing"
            Group                  = "GateWay"
            Tier                   = "Standard"
            Phase                  = 2
            Command                = "Invoke-TraceRouteTest"
            File                   = "Test-TraceRoute.ps1"
            Helpers                = @()
            IncludeInRunAll        = $true
            IncludeInAdvancedSuite = $true
            IncludeInIndividual    = $true
            Description            = "Runs a 3-pass parallel PathPing/Traceroute (per-hop loss %, avg RTT, rDNS) and shares hops with CGNAT."
        },
        [PSCustomObject]@{
            Id                     = "DNSServersPerInterface"
            Name                   = "DNS Servers per Interface"
            Group                  = "DNS"
            Tier                   = "Standard"
            Phase                  = 2
            Command                = "Invoke-DNSServersPerInterfaceTest"
            File                   = "Test-DNSServersPerInterface.ps1"
            Helpers                = @("Invoke-ParallelPing")
            IncludeInRunAll        = $true
            IncludeInAdvancedSuite = $true
            IncludeInIndividual    = $true
            Description            = "Pings all configured DNS servers across active interfaces in parallel (skips IPv6 placeholders, flags loopback)."
        },
        [PSCustomObject]@{
            Id                     = "LocalDNS"
            Name                   = "Local DNS"
            Group                  = "DNS"
            Tier                   = "Standard"
            Phase                  = 2
            Command                = "Invoke-LocalDNSTest"
            File                   = "Test-LocalDNS.ps1"
            Helpers                = @("Invoke-ParallelPing", "Invoke-ParallelDnsResolve")
            IncludeInRunAll        = $true
            IncludeInAdvancedSuite = $true
            IncludeInIndividual    = $true
            Description            = "Tests localhost, interface DNS servers (with loopback warning), hosts file overrides, and Active Directory DCs."
        },
        [PSCustomObject]@{
            Id                     = "PublicDNS"
            Name                   = "Public DNS"
            Group                  = "DNS"
            Tier                   = "Standard"
            Phase                  = 2
            Command                = "Invoke-PublicDNSTest"
            File                   = "Test-PublicDNS.ps1"
            Helpers                = @("Invoke-ParallelDnsResolve")
            IncludeInRunAll        = $true
            IncludeInAdvancedSuite = $true
            IncludeInIndividual    = $true
            Description            = "Fast parallel DNS resolution using System DNS, Google (8.8.8.8), and Cloudflare (1.1.1.1)."
        },
        [PSCustomObject]@{
            Id                     = "ExternalPing"
            Name                   = "External Ping"
            Group                  = "External"
            Tier                   = "Standard"
            Phase                  = 2
            Command                = "Invoke-ExternalPingTest"
            File                   = "Test-ExternalPing.ps1"
            Helpers                = @("Invoke-ParallelPing")
            IncludeInRunAll        = $true
            IncludeInAdvancedSuite = $true
            IncludeInIndividual    = $true
            Description            = "Pings Google (8.8.8.8) and Cloudflare (1.1.1.1) public DNS servers in parallel."
        },
        [PSCustomObject]@{
            Id                     = "PortConnectivity"
            Name                   = "Port Connectivity"
            Group                  = "External"
            Tier                   = "Standard"
            Phase                  = 2
            Command                = "Invoke-PortConnectivityTest"
            File                   = "Test-PortConnectivity.ps1"
            Helpers                = @("Invoke-ParallelTcpConnect")
            IncludeInRunAll        = $true
            IncludeInAdvancedSuite = $true
            IncludeInIndividual    = $true
            Description            = "Tests outbound TCP connectivity on HTTP (80), HTTPS (443), DNS-TCP (53), and Microsoft 365 (443) in parallel."
        },
        [PSCustomObject]@{
            Id                     = "HTTPAndCaptivePortal"
            Name                   = "HTTP & Captive Portal"
            Group                  = "External"
            Tier                   = "Standard"
            Phase                  = 2
            Command                = "Invoke-HTTPAndCaptivePortalTest"
            File                   = "Test-HTTPAndCaptivePortal.ps1"
            Helpers                = @()
            IncludeInRunAll        = $true
            IncludeInAdvancedSuite = $true
            IncludeInIndividual    = $true
            Description            = "Runs real HTTP/HTTPS GET requests, checks for captive portals/block pages, proxy settings, and active VPNs."
        },
        [PSCustomObject]@{
            Id                     = "CloudServices"
            Name                   = "Cloud Services"
            Group                  = "External"
            Tier                   = "Standard"
            Phase                  = 2
            Command                = "Invoke-CloudServicesTest"
            File                   = "Test-CloudServices.ps1"
            Helpers                = @("Invoke-ParallelPing")
            IncludeInRunAll        = $true
            IncludeInAdvancedSuite = $true
            IncludeInIndividual    = $true
            Description            = "Pings 15 major cloud endpoints concurrently (>90% Great, 75-90% Acceptable, <75% Concern)."
        },

        # ---------------- Advanced Tier (Run All + Advanced Tests or run individually) ----------------
        [PSCustomObject]@{
            Id                     = "VoIP"
            Name                   = "VoIP (NAT & SIP ALG)"
            Group                  = "Advanced"
            Tier                   = "Advanced"
            Phase                  = 3
            Command                = "Invoke-VoIPTest"
            File                   = "Test-VoIP.ps1"
            Helpers                = @("Invoke-ParallelTcpConnect")
            IncludeInRunAll        = $false
            IncludeInAdvancedSuite = $true
            IncludeInIndividual    = $true
            Description            = "Tests Consistent vs. Symmetric NAT (STUN), SIP ALG / SIP Doctoring (UDP 5060), SIPS (TCP 5061), and VoIP MOS call quality."
        },
        [PSCustomObject]@{
            Id                     = "CGNAT"
            Name                   = "CGNAT Detection"
            Group                  = "External"
            Tier                   = "Advanced"
            Phase                  = 3
            Command                = "Invoke-CGNATTest"
            File                   = "Test-CGNAT.ps1"
            Helpers                = @()
            IncludeInRunAll        = $false
            IncludeInAdvancedSuite = $true
            IncludeInIndividual    = $true
            Description            = "Checks for ISP Carrier-Grade NAT (100.64.0.0/10) or Double-NAT (Warning only; notes potential SSL VPN impact)."
        },
        [PSCustomObject]@{
            Id                     = "DNSHijacking"
            Name                   = "DNS Hijacking Check"
            Group                  = "External"
            Tier                   = "Advanced"
            Phase                  = 3
            Command                = "Invoke-DNSHijackingTest"
            File                   = "Test-DNSHijacking.ps1"
            Helpers                = @("Invoke-ParallelDnsResolve")
            IncludeInRunAll        = $false
            IncludeInAdvancedSuite = $true
            IncludeInIndividual    = $true
            Description            = "Detects transparent DNS interception (5.5.5.5 probe) and ISP NXDOMAIN search-page redirection."
        },
        [PSCustomObject]@{
            Id                     = "PathMTU"
            Name                   = "Path MTU"
            Group                  = "Advanced"
            Tier                   = "Advanced"
            Phase                  = 3
            Command                = "Invoke-PathMTUTest"
            File                   = "Test-PathMTU.ps1"
            Helpers                = @()
            IncludeInRunAll        = $false
            IncludeInAdvancedSuite = $true
            IncludeInIndividual    = $true
            Description            = "Probes DontFragment payloads (1500/1428/1378/1308 MTU) in parallel to detect VPN/PPPoE MTU black holes."
        },
        [PSCustomObject]@{
            Id                     = "DHCPServerTracker"
            Name                   = "DHCP Server Tracker"
            Group                  = "Advanced"
            Tier                   = "Advanced"
            Phase                  = 3
            Command                = "Invoke-DHCPServerTrackerTest"
            File                   = "Test-DHCPServerTracker.ps1"
            Helpers                = @()
            IncludeInRunAll        = $false
            IncludeInAdvancedSuite = $true
            IncludeInIndividual    = $true
            Description            = "Logs DHCP server IP/MAC to a baseline file and alerts if the DHCP server MAC changes."
        },
        [PSCustomObject]@{
            Id                     = "ExternalPortScan"
            Name                   = "External Port Scan"
            Group                  = "Advanced"
            Tier                   = "Advanced"
            Phase                  = 3
            Command                = "Invoke-ExternalPortScanTest"
            File                   = "Test-ExternalPortScan.ps1"
            Helpers                = @("Invoke-ParallelTcpConnect")
            IncludeInRunAll        = $false
            IncludeInAdvancedSuite = $false
            IncludeInIndividual    = $true
            Description            = "Scans common external TCP ports on the WAN IP or a custom host."
        },

        # ---------------- Beta Tests (Admin-Only Field Testing) ----------------
        [PSCustomObject]@{
            Id                     = "SwitchLLDP"
            Name                   = "Switch Discovery (LLDP/CDP)"
            Group                  = "Beta"
            Tier                   = "Beta"
            Phase                  = 3
            Command                = "Invoke-SwitchLLDPTest"
            File                   = "Test-SwitchLLDP.ps1"
            Helpers                = @()
            IncludeInRunAll        = $false
            IncludeInAdvancedSuite = $false
            IncludeInIndividual    = $false
            Description            = "[BETA / Admin] Captures L2 LLDP, LLDP-MED (Voice VLAN & PoE), and Cisco CDP advertisements on wired Ethernet."
        },
        [PSCustomObject]@{
            Id                     = "LANSwitchDiscovery"
            Name                   = "LAN Switch Discovery"
            Group                  = "Beta"
            Tier                   = "Beta"
            Phase                  = 3
            Command                = "Invoke-LANSwitchDiscoveryTest"
            File                   = "Test-LANSwitchDiscovery.ps1"
            Helpers                = @("Invoke-ParallelPing", "Invoke-ParallelTcpConnect")
            IncludeInRunAll        = $false
            IncludeInAdvancedSuite = $false
            IncludeInIndividual    = $false
            Description            = "[BETA] Fast LAN scan combining Ubiquiti UDP 10001, SSDP, /24 ARP OUI vendor fingerprinting, and TLS/SSH banners."
        },
        [PSCustomObject]@{
            Id                     = "SiteTargets"
            Name                   = "Site Devices"
            Group                  = "Beta"
            Tier                   = "Beta"
            Phase                  = 3
            Command                = "Invoke-SiteTargetsTest"
            File                   = "Test-SiteTargets.ps1"
            Helpers                = @("Invoke-ParallelPing", "Invoke-ParallelTcpConnect")
            IncludeInRunAll        = $false
            IncludeInAdvancedSuite = $false
            IncludeInIndividual    = $false
            Description            = "[BETA] Tests optional site-specific devices from netdiag-site.csv (or live-verified local services)."
        },

        # ---------------- Utility ----------------
        [PSCustomObject]@{
            Id                     = "IPConfig"
            Name                   = "IP Configuration"
            Group                  = "Utility"
            Tier                   = "Utility"
            Phase                  = 1
            Command                = "Invoke-IPConfigTask"
            File                   = "Get-IPConfig.ps1"
            Helpers                = @()
            IncludeInRunAll        = $false
            IncludeInAdvancedSuite = $false
            IncludeInIndividual    = $false
            Description            = "Displays down/up network adapters and full IP configuration."
        }
    )
}
