# NetDiag v16.1 - Installation Detection and Self-Installer
# Detects whether NetDiag is installed on Windows (matching InstallerScript.ps1 footprint)
# and installs NetDiag to Program Files with Start Menu shortcut + Add/Remove Programs entry.

function Get-NetDiagInstallConfig {
    param([string]$Version = "17.12")
    $appName    = "NetDiag"
    $exeName    = "NetDiag-V$Version.exe"
    $installDir = "C:\Program Files\$appName"
    return [PSCustomObject]@{
        AppName     = $appName
        AppVersion  = $Version
        Publisher   = "Jo-Labs"
        DownloadUrl = "https://jo-labs.net/$exeName"
        ExeName     = $exeName
        InstallDir  = $installDir
        ExePath     = Join-Path $installDir $exeName
        UninstPath  = Join-Path $installDir "uninstall.ps1"
        RegPath     = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$appName"
        StartMenu   = "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\$appName.lnk"
    }
}

function Test-NetDiagInstalled {
    param([string]$Version = "17.12")

    $cfg = Get-NetDiagInstallConfig -Version $Version
    $regCandidates = @(
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$($cfg.AppName)",
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\$($cfg.AppName)",
        "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$($cfg.AppName)"
    )

    $installedVersion = $null
    $installLocation  = $null
    $hasValidReg      = $false

    foreach ($regPath in $regCandidates) {
        if (Test-Path -Path $regPath) {
            try {
                $props = Get-ItemProperty -Path $regPath -ErrorAction Stop
                $loc = if ($props.InstallLocation) { $props.InstallLocation } else { $cfg.InstallDir }
                if ($loc -and (Test-Path -Path $loc)) {
                    $exeMatches = @(Get-ChildItem -Path $loc -Filter "NetDiag*.exe" -File -ErrorAction SilentlyContinue)
                    if ($exeMatches.Count -gt 0) {
                        $hasValidReg      = $true
                        $installedVersion = $props.DisplayVersion
                        $installLocation  = $loc
                        break
                    }
                }
            } catch { }
        }
    }

    # Fallback: check Program Files install folder directly in case it was installed without registry entry
    $hasInstallDirExe = $false
    if (-not $hasValidReg -and (Test-Path -Path $cfg.InstallDir)) {
        $dirExes = @(Get-ChildItem -Path $cfg.InstallDir -Filter "NetDiag*.exe" -File -ErrorAction SilentlyContinue)
        if ($dirExes.Count -gt 0) {
            $hasInstallDirExe = $true
            $installLocation  = $cfg.InstallDir
        }
    }

    # Check if the currently running process is already executing from inside the install directory
    $runningFromInstallDir = $false
    try {
        $procPath = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
        if ($procPath -and $installLocation) {
            $normProc = [System.IO.Path]::GetFullPath($procPath).TrimEnd('\').ToLowerInvariant()
            $normInst = [System.IO.Path]::GetFullPath($installLocation).TrimEnd('\').ToLowerInvariant()
            if ($normProc.StartsWith($normInst + "\")) {
                $runningFromInstallDir = $true
            }
        }
    } catch { }

    $isInstalled = ($hasValidReg -or $hasInstallDirExe)

    return [PSCustomObject]@{
        IsInstalled           = $isInstalled
        InstalledVersion      = $installedVersion
        InstallLocation       = $installLocation
        RunningFromInstallDir = $runningFromInstallDir
        Config                = $cfg
    }
}

function Test-IsAdministrator {
    try {
        $identity  = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object System.Security.Principal.WindowsPrincipal($identity)
        return $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

function Resolve-NetDiagSourceExe {
    param(
        [string]$Version = "17.12",
        [string]$ScriptRoot = $null
    )

    $cfg = Get-NetDiagInstallConfig -Version $Version

    # 1. If currently running as a compiled NetDiag*.exe (PS2EXE), copy the running binary itself
    try {
        $procPath = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
        $procName = [System.IO.Path]::GetFileName($procPath)
        if ($procPath -and (Test-Path -Path $procPath) -and ($procName -like "NetDiag*.exe")) {
            return $procPath
        }
    } catch { }

    # 2. Check for a local built executable beside the script or in dist/
    $searchBases = @()
    if ($ScriptRoot) {
        $searchBases += $ScriptRoot
        $parent = Split-Path -Path $ScriptRoot -Parent
        if ($parent) {
            $searchBases += $parent
            $searchBases += (Join-Path $parent "dist")
        }
        $searchBases += (Join-Path $ScriptRoot "dist")
    }

    foreach ($dir in ($searchBases | Select-Object -Unique)) {
        if ($dir -and (Test-Path -Path $dir)) {
            $candidate = Join-Path $dir $cfg.ExeName
            if (Test-Path -Path $candidate) {
                return $candidate
            }
        }
    }

    return $null
}

function Invoke-NetDiagInstall {
    param(
        [string]$Version = "17.12",
        [string]$SourceExePath = $null
    )

    $cfg = Get-NetDiagInstallConfig -Version $Version
    $logPath = Join-Path $env:TEMP ("NetDiag-Install-" + [Guid]::NewGuid().ToString("N") + ".log")
    $tempScript = Join-Path $env:TEMP ("NetDiag-Install-" + [Guid]::NewGuid().ToString("N") + ".ps1")

    $escapedSource = if ($SourceExePath) { $SourceExePath.Replace("'", "''") } else { "" }
    $escapedUrl    = $cfg.DownloadUrl.Replace("'", "''")
    $escapedDir    = $cfg.InstallDir.Replace("'", "''")
    $escapedExe    = $cfg.ExePath.Replace("'", "''")
    $escapedUninst = $cfg.UninstPath.Replace("'", "''")
    $escapedReg    = $cfg.RegPath.Replace("'", "''")
    $escapedMenu   = $cfg.StartMenu.Replace("'", "''")
    $escapedName   = $cfg.AppName.Replace("'", "''")
    $escapedVer    = $cfg.AppVersion.Replace("'", "''")
    $escapedPub    = $cfg.Publisher.Replace("'", "''")
    $escapedLog    = $logPath.Replace("'", "''")

    $installBody = @"
`$ErrorActionPreference = 'Stop'
`$LogPath    = '$escapedLog'
`$SourceExe  = '$escapedSource'
`$DownloadUrl = '$escapedUrl'
`$InstallDir = '$escapedDir'
`$ExePath    = '$escapedExe'
`$UninstPath = '$escapedUninst'
`$RegPath    = '$escapedReg'
`$StartMenu  = '$escapedMenu'
`$AppName    = '$escapedName'
`$AppVersion = '$escapedVer'
`$Publisher  = '$escapedPub'

try {
    try {
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
    } catch { }

    if (-not (Test-Path -Path `$InstallDir)) {
        New-Item -Path `$InstallDir -ItemType Directory -Force | Out-Null
    }

    if (`$SourceExe -and (Test-Path -Path `$SourceExe)) {
        Copy-Item -Path `$SourceExe -Destination `$ExePath -Force
    } else {
        Invoke-WebRequest -Uri `$DownloadUrl -OutFile `$ExePath -UseBasicParsing -TimeoutSec 30
    }

    `$UninstLines = @(
        "Remove-Item -Path '`$StartMenu' -Force -ErrorAction SilentlyContinue",
        "Remove-Item -Path '`$RegPath' -Recurse -Force -ErrorAction SilentlyContinue",
        ('Start-Process powershell -ArgumentList {0}-NoProfile -Command {1}{0}Start-Sleep -Seconds 2; Remove-Item -Path ''{2}'' -Recurse -Force{1}{0}{0} -WindowStyle Hidden' -f [char]34, [char]96, `$InstallDir)
    )
    Set-Content -Path `$UninstPath -Value (`$UninstLines -join [Environment]::NewLine) -Encoding UTF8

    New-Item -Path `$RegPath -Force | Out-Null
    New-ItemProperty -Path `$RegPath -Name "DisplayName"     -Value `$AppName -PropertyType String -Force | Out-Null
    New-ItemProperty -Path `$RegPath -Name "DisplayVersion"  -Value `$AppVersion -PropertyType String -Force | Out-Null
    New-ItemProperty -Path `$RegPath -Name "Publisher"       -Value `$Publisher -PropertyType String -Force | Out-Null
    New-ItemProperty -Path `$RegPath -Name "InstallLocation" -Value `$InstallDir -PropertyType String -Force | Out-Null
    New-ItemProperty -Path `$RegPath -Name "DisplayIcon"     -Value `$ExePath -PropertyType String -Force | Out-Null
    New-ItemProperty -Path `$RegPath -Name "UninstallString" -Value "powershell.exe -NoProfile -ExecutionPolicy Bypass -File ``"`$UninstPath``"" -PropertyType String -Force | Out-Null
    New-ItemProperty -Path `$RegPath -Name "NoModify"        -Value 1 -PropertyType DWord -Force | Out-Null
    New-ItemProperty -Path `$RegPath -Name "NoRepair"        -Value 1 -PropertyType DWord -Force | Out-Null

    `$WshShell = New-Object -ComObject WScript.Shell
    `$Shortcut = `$WshShell.CreateShortcut(`$StartMenu)
    `$Shortcut.TargetPath       = `$ExePath
    `$Shortcut.WorkingDirectory = `$InstallDir
    `$Shortcut.IconLocation     = "`$ExePath,0"
    `$Shortcut.Save()

    Set-Content -Path `$LogPath -Value "OK|`$ExePath" -Encoding UTF8
} catch {
    Set-Content -Path `$LogPath -Value ("ERROR|" + `$_.Exception.Message) -Encoding UTF8
    exit 1
}
"@

    try {
        Set-Content -Path $tempScript -Value $installBody -Encoding UTF8

        $psExe = Join-Path $env:WINDIR "System32\WindowsPowerShell\v1.0\powershell.exe"
        if (-not (Test-Path -Path $psExe)) { $psExe = "powershell.exe" }

        $argList = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$tempScript`""
        if (Test-IsAdministrator) {
            $proc = Start-Process -FilePath $psExe -ArgumentList $argList -Wait -PassThru -WindowStyle Hidden
        } else {
            $proc = Start-Process -FilePath $psExe -ArgumentList $argList -Verb RunAs -Wait -PassThru
        }

        $logContent = if (Test-Path -Path $logPath) { (Get-Content -Path $logPath -Raw).Trim() } else { "" }
        if ($logContent.StartsWith("OK|")) {
            return [PSCustomObject]@{
                Success = $true
                Message = "NetDiag v$Version was installed to $($cfg.InstallDir) and added to the Start Menu."
            }
        } elseif ($logContent.StartsWith("ERROR|")) {
            return [PSCustomObject]@{
                Success = $false
                Message = $logContent.Substring(6)
            }
        } elseif ($proc -and $proc.ExitCode -eq 0) {
            return [PSCustomObject]@{
                Success = $true
                Message = "NetDiag v$Version was installed to $($cfg.InstallDir)."
            }
        } else {
            return [PSCustomObject]@{
                Success = $false
                Message = "Installer did not complete (exit code: $(if ($proc) { $proc.ExitCode } else { 'unknown' }))."
            }
        }
    } catch {
        return [PSCustomObject]@{
            Success = $false
            Message = "Installation cancelled or failed: $($_.Exception.Message)"
        }
    } finally {
        Remove-Item -Path $tempScript -Force -ErrorAction SilentlyContinue
        Remove-Item -Path $logPath    -Force -ErrorAction SilentlyContinue
    }
}
