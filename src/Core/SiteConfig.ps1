# NetDiag v16.4 - Site Setting Config File Support (Issue #8)
# Loads/saves site-specific device targets, custom port scan lists, and DHCP baseline paths
# from netdiag-site.json so technicians can verify site-critical servers/printers/firewalls.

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
    return (Join-Path (Get-NetDiagDataDirectory) "netdiag-site.json")
}

function Get-NetDiagDefaultSiteConfig {
    return [PSCustomObject]@{
        SiteName          = "Default Site"
        CustomTargets     = @(
            # Add site-specific devices/services here, e.g.:
            # @{ Name = "Firewall"; Host = "192.168.1.1"; Port = 443 }
        )
        ExternalScanPorts = @(21, 22, 25, 53, 80, 110, 143, 443, 445, 587, 993, 3389, 8080, 8443)
        DhcpBaselinePath  = ""
    }
}

function Get-NetDiagSiteConfig {
    param([string]$ConfigPath = $null)

    $resolvedPath = if ($ConfigPath) { $ConfigPath } else { Get-NetDiagSiteConfigPath }
    $defaultCfg   = Get-NetDiagDefaultSiteConfig

    if (-not (Test-Path -Path $resolvedPath)) {
        return [PSCustomObject]@{
            ConfigPath        = $resolvedPath
            Exists            = $false
            SiteName          = $defaultCfg.SiteName
            CustomTargets     = @()
            ExternalScanPorts = $defaultCfg.ExternalScanPorts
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
            DhcpBaselinePath  = ""
            LoadError         = $_.Exception.Message
        }
    }
}

function Initialize-NetDiagSiteConfigFile {
    param([string]$ConfigPath = $null)

    $targetPath = if ($ConfigPath) { $ConfigPath } else { Get-NetDiagSiteConfigPath }
    if (-not (Test-Path -Path $targetPath)) {
        $dir = Split-Path -Path $targetPath -Parent
        if ($dir -and -not (Test-Path -Path $dir)) {
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
        }
        $template = [PSCustomObject]@{
            SiteName          = "Office Site"
            CustomTargets     = @(
                [PSCustomObject]@{ Name = "Local Router";    Host = "192.168.1.1"; Port = 443 },
                [PSCustomObject]@{ Name = "Internal Server"; Host = "192.168.1.10"; Port = 445 }
            )
            ExternalScanPorts = @(21, 22, 25, 53, 80, 110, 143, 443, 445, 587, 993, 3389, 8080, 8443)
            DhcpBaselinePath  = ""
        }
        $json = $template | ConvertTo-Json -Depth 4
        Set-Content -Path $targetPath -Value $json -Encoding UTF8
    }
    return $targetPath
}
