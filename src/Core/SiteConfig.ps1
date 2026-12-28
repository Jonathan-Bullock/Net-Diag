# NetDiag v17.0 - Optional Site Setting Config File Support (Issue #8)
# Completely optional and zero-footprint by default: NetDiag runs 100% portably as a single file
# from Downloads, USB drives, or network shares without creating any files unless explicitly requested.

function Get-NetDiagDataDirectory {
    $progData = Join-Path $env:ProgramData "NetDiag"
    try {
        if (-not (Test-Path -Path $progData)) {
            New-Item -Path $progData -ItemType Directory -Force -ErrorAction Stop | Out-Null
        }
        $probe = Join-Path $progData ".write-test"
        Set-Content -Path $probe -Value "ok" -ErrorAction Stop
        Remove-Item -Path $probe -Force -ErrorAction SilentlyContinue
        return $progData
    } catch {
        $userData = Join-Path $env:APPDATA "NetDiag"
        if (-not (Test-Path -Path $userData)) {
            New-Item -Path $userData -ItemType Directory -Force -ErrorAction SilentlyContinue | Out-Null
        }
        return $userData
    }
}

function Get-NetDiagSiteConfigPath {
    param([string]$SearchRoot = $null)

    $candidates = New-Object System.Collections.ArrayList
    if ($SearchRoot) {
        [void]$candidates.Add((Join-Path $SearchRoot "netdiag-site.json"))
        $parent = Split-Path -Path $SearchRoot -Parent
        if ($parent) {
            [void]$candidates.Add((Join-Path $parent "netdiag-site.json"))
        }
    }
    try {
        $procDir = Split-Path -Path ([System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName) -Parent
        if ($procDir) { [void]$candidates.Add((Join-Path $procDir "netdiag-site.json")) }
    } catch { }
    [void]$candidates.Add((Join-Path (Join-Path $env:ProgramData "NetDiag") "netdiag-site.json"))
    [void]$candidates.Add((Join-Path (Join-Path $env:APPDATA "NetDiag") "netdiag-site.json"))

    foreach ($p in ($candidates | Select-Object -Unique)) {
        if ($p -and (Test-Path -Path $p)) {
            return $p
        }
    }
    # Do NOT touch or create any folders/files when no site config exists
    return $null
}

function Get-NetDiagDefaultSiteConfig {
    return [PSCustomObject]@{
        SiteName          = "Default Site"
        CustomTargets     = @()
        ExternalScanPorts = @(21, 22, 25, 53, 80, 110, 143, 443, 445, 587, 993, 3389, 8080, 8443)
        VoipSipServer     = ""
        DhcpBaselinePath  = ""
    }
}

function Get-NetDiagSiteConfig {
    param([string]$ConfigPath = $null)

    $resolvedPath = if ($ConfigPath) { $ConfigPath } else { Get-NetDiagSiteConfigPath }
    $defaultCfg   = Get-NetDiagDefaultSiteConfig

    if (-not $resolvedPath -or -not (Test-Path -Path $resolvedPath)) {
        return [PSCustomObject]@{
            ConfigPath        = $resolvedPath
            Exists            = $false
            SiteName          = $defaultCfg.SiteName
            CustomTargets     = @()
            ExternalScanPorts = $defaultCfg.ExternalScanPorts
            VoipSipServer     = ""
            DhcpBaselinePath  = ""
            LoadError         = $null
        }
    }

    try {
        $raw = Get-Content -Path $resolvedPath -Raw -ErrorAction Stop | ConvertFrom-Json
        $targets = @()
        if ($raw.CustomTargets) { $targets = @($raw.CustomTargets) }
        $ports = if ($raw.ExternalScanPorts -and @($raw.ExternalScanPorts).Count -gt 0) {
            @($raw.ExternalScanPorts | ForEach-Object { [int]$_ })
        } else {
            $defaultCfg.ExternalScanPorts
        }
        return [PSCustomObject]@{
            ConfigPath        = $resolvedPath
            Exists            = $true
            SiteName          = if ($raw.SiteName) { $raw.SiteName } else { $defaultCfg.SiteName }
            CustomTargets     = $targets
            ExternalScanPorts = $ports
            VoipSipServer     = if ($raw.VoipSipServer) { $raw.VoipSipServer } else { "" }
            DhcpBaselinePath  = if ($raw.DhcpBaselinePath) { $raw.DhcpBaselinePath } else { "" }
            LoadError         = $null
        }
    } catch {
        return [PSCustomObject]@{
            ConfigPath        = $resolvedPath
            Exists            = $true
            SiteName          = $defaultCfg.SiteName
            CustomTargets     = @()
            ExternalScanPorts = $defaultCfg.ExternalScanPorts
            VoipSipServer     = ""
            DhcpBaselinePath  = ""
            LoadError         = $_.Exception.Message
        }
    }
}

function Get-DiscoveredSiteTargets {
    $discovered = New-Object System.Collections.ArrayList
    $seenHosts  = New-Object System.Collections.Generic.HashSet[string]

    # 1. Default Gateway(s) (Priority 1)
    try {
        $gateways = @((Get-NetRoute -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue).NextHop |
            Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)
        $gwIdx = 1
        foreach ($gw in $gateways) {
            if ($seenHosts.Add($gw)) {
                $label = if ($gwIdx -eq 1) { "Primary Gateway" } else { "Gateway $gwIdx" }
                [void]$discovered.Add([PSCustomObject]@{ Name = $label; Host = $gw; Port = 443 })
                $gwIdx++
            }
        }
    } catch { }

    # 2. Local Interface DNS Servers (Priority 2; skip Windows IPv6 placeholders & loopback)
    try {
        $ipCfgs = @(Get-NetIPConfiguration -ErrorAction SilentlyContinue | Where-Object { $_.NetAdapter.Status -eq "Up" })
        $dnsIdx = 1
        foreach ($ic in $ipCfgs) {
            if ($ic.DNSServer -and $ic.DNSServer.ServerAddresses) {
                foreach ($srv in $ic.DNSServer.ServerAddresses) {
                    if ([string]::IsNullOrWhiteSpace($srv)) { continue }
                    if ($srv -match '^fec0:0:0:ffff::[123]$' -or $srv -eq "::1" -or $srv -like "127.*") { continue }
                    if ($seenHosts.Add($srv)) {
                        $label = if ($dnsIdx -eq 1) { "Primary DNS ($($ic.InterfaceAlias))" } else { "DNS Server $dnsIdx" }
                        [void]$discovered.Add([PSCustomObject]@{ Name = $label; Host = $srv; Port = 53 })
                        $dnsIdx++
                    }
                }
            }
        }
    } catch { }

    # 3. Active Directory Domain Controllers if domain-joined (Priority 3)
    try {
        $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction SilentlyContinue
        if ($cs -and $cs.Domain -and $cs.Domain -ne "WORKGROUP") {
            $dcs = @(Resolve-DnsName -Name $cs.Domain -Type SRV -QuickTimeout -ErrorAction SilentlyContinue |
                Where-Object { $_.NameTarget } | Select-Object -ExpandProperty NameTarget -Unique | Select-Object -First 3)
            $dcIdx = 1
            foreach ($dc in $dcs) {
                if ($seenHosts.Add($dc)) {
                    [void]$discovered.Add([PSCustomObject]@{ Name = "Domain Controller $dcIdx"; Host = $dc; Port = 389 })
                    $dcIdx++
                }
            }
        }
    } catch { }

    # 4. DHCP Server(s) if distinct from Gateway/DNS (Priority 4)
    try {
        $dhcpNics = @(Get-CimInstance -ClassName Win32_NetworkAdapterConfiguration -ErrorAction SilentlyContinue |
            Where-Object { $_.IPEnabled -and $_.DHCPEnabled -and $_.DHCPServer -and $_.DHCPServer -ne "255.255.255.255" })
        foreach ($nic in $dhcpNics) {
            if ($seenHosts.Add($nic.DHCPServer)) {
                [void]$discovered.Add([PSCustomObject]@{ Name = "DHCP Server"; Host = $nic.DHCPServer; Port = 0 })
            }
        }
    } catch { }

    return $discovered.ToArray()
}

function Save-NetDiagSiteConfig {
    param(
        [string]$SiteName = "Office Site",
        [object[]]$CustomTargets = @(),
        [int[]]$ExternalScanPorts = @(21, 22, 25, 53, 80, 110, 143, 443, 445, 587, 993, 3389, 8080, 8443),
        [string]$VoipSipServer = "",
        [string]$DhcpBaselinePath = "",
        [string]$ConfigPath = $null
    )

    $existing   = if ($ConfigPath) { $ConfigPath } else { Get-NetDiagSiteConfigPath }
    $targetPath = if ($existing) { $existing } else { Join-Path (Get-NetDiagDataDirectory) "netdiag-site.json" }

    $dir = Split-Path -Path $targetPath -Parent
    if ($dir -and -not (Test-Path -Path $dir)) {
        New-Item -Path $dir -ItemType Directory -Force | Out-Null
    }

    $obj = [PSCustomObject]@{
        SiteName          = $SiteName
        CustomTargets     = @($CustomTargets)
        ExternalScanPorts = @($ExternalScanPorts)
        VoipSipServer     = $VoipSipServer
        DhcpBaselinePath  = $DhcpBaselinePath
    }
    Set-Content -Path $targetPath -Value ($obj | ConvertTo-Json -Depth 5) -Encoding UTF8
    return $targetPath
}

function Initialize-NetDiagSiteConfigFile {
    param([string]$ConfigPath = $null)

    $existing = if ($ConfigPath) { $ConfigPath } else { Get-NetDiagSiteConfigPath }
    if ($existing -and (Test-Path -Path $existing)) {
        return $existing
    }

    $discovered = @(Get-DiscoveredSiteTargets)
    if ($discovered.Count -eq 0) {
        $discovered = @([PSCustomObject]@{ Name = "Local Router"; Host = "192.168.1.1"; Port = 443 })
    }
    return (Save-NetDiagSiteConfig -SiteName "Office Site" -CustomTargets $discovered -ConfigPath $ConfigPath)
}
