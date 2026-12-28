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

function Initialize-NetDiagSiteConfigFile {
    param([string]$ConfigPath = $null)

    $existing   = if ($ConfigPath) { $ConfigPath } else { Get-NetDiagSiteConfigPath }
    $targetPath = if ($existing) { $existing } else { Join-Path (Get-NetDiagDataDirectory) "netdiag-site.json" }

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
            VoipSipServer     = ""
            DhcpBaselinePath  = ""
        }
        $json = $template | ConvertTo-Json -Depth 4
        Set-Content -Path $targetPath -Value $json -Encoding UTF8
    }
    return $targetPath
}
