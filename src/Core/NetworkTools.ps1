# NetDiag v16.4 - Network Remediation & Advanced Utilities
# Implements:
#   - Issue #6: Switch from Static IP/DNS to DHCP with automatic ipconfig /all backup & UAC elevation
#   - Issue #1 (comment): Multi-cycle DHCP release/renew stability check with static-IP safety guard

function Get-StaticNetworkAdapters {
    $staticList = New-Object System.Collections.ArrayList
    try {
        $adapters = @(Get-NetAdapter -ErrorAction Stop)
        foreach ($ad in $adapters) {
            # Skip host-side virtual switches (Hyper-V vEthernet, WSL, Docker, VMnet, VirtualBox Host-Only)
            # so Switch-to-DHCP never clears expected Hyper-V/WSL NAT switch IPs.
            if ($ad.Name -match '^vEthernet\b|VMnet\d+|DockerNAT|WSL|Default Switch') { continue }
            if ($ad.InterfaceDescription -match 'Hyper-V Virtual Ethernet|VirtualBox Host-Only|VMware Virtual Ethernet|KM-TEST Loopback|Windows Sandbox') { continue }

            $manualIps = @(Get-NetIPAddress -InterfaceIndex $ad.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                Where-Object { $_.PrefixOrigin -eq "Manual" -or $_.SuffixOrigin -eq "Manual" })
            $ipIface = Get-NetIPInterface -InterfaceIndex $ad.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
            $dhcpDisabled = ($ipIface -and $ipIface.Dhcp -eq "Disabled")

            if ($manualIps.Count -gt 0 -or $dhcpDisabled) {
                [void]$staticList.Add([PSCustomObject]@{
                    Name        = $ad.Name
                    Status      = $ad.Status
                    IPAddresses = @($manualIps | ForEach-Object { "$($_.IPAddress)/$($_.PrefixLength)" })
                    Dhcp        = if ($ipIface) { $ipIface.Dhcp.ToString() } else { "Unknown" }
                })
            }
        }
    } catch { }
    return $staticList.ToArray()
}

function Invoke-SwitchStaticToDHCP {
    param(
        [string[]]$AdapterNames = @()
    )

    $timestamp  = Get-Date -Format "yyyyMMdd-HH-mm"
    $backupDir  = "C:\NetDiag-Backups"
    $backupFile = Join-Path $backupDir "DHCPenabled$timestamp.txt"
    $logPath    = Join-Path $env:TEMP ("NetDiag-SwitchDHCP-" + [Guid]::NewGuid().ToString("N") + ".log")
    $tempScript = Join-Path $env:TEMP ("NetDiag-SwitchDHCP-" + [Guid]::NewGuid().ToString("N") + ".ps1")

    if (-not $AdapterNames -or $AdapterNames.Count -eq 0) {
        try {
            $AdapterNames = @(Get-NetAdapter -ErrorAction Stop | Where-Object { $_.Status -eq "Up" } | ForEach-Object { $_.Name })
        } catch {
            return [PSCustomObject]@{ Success = $false; BackupFile = $null; Message = "Failed to enumerate network adapters: $($_.Exception.Message)" }
        }
    }

    if ($AdapterNames.Count -eq 0) {
        return [PSCustomObject]@{ Success = $false; BackupFile = $null; Message = "No active adapters found to switch to DHCP." }
    }

    $quotedAdapters = ($AdapterNames | ForEach-Object { "'" + $_.Replace("'", "''") + "'" }) -join ", "
    $escBackupDir   = $backupDir.Replace("'", "''")
    $escBackupFile  = $backupFile.Replace("'", "''")
    $escLogPath     = $logPath.Replace("'", "''")

    $scriptBody = @"
`$ErrorActionPreference = 'Stop'
`$BackupDir  = '$escBackupDir'
`$BackupFile = '$escBackupFile'
`$LogPath    = '$escLogPath'
`$Adapters   = @($quotedAdapters)

try {
    if (-not (Test-Path -Path `$BackupDir)) {
        New-Item -Path `$BackupDir -ItemType Directory -Force | Out-Null
    }

    ipconfig /all | Out-File -FilePath `$BackupFile -Encoding UTF8

    `$changed = New-Object System.Collections.ArrayList
    foreach (`$name in `$Adapters) {
        netsh interface ip set address name="`$name" source=dhcp | Out-Null
        netsh interface ip set dns name="`$name" source=dhcp | Out-Null
        [void]`$changed.Add(`$name)
    }

    Set-Content -Path `$LogPath -Value ("OK|" + `$BackupFile + "|" + (`$changed -join ", ")) -Encoding UTF8
} catch {
    Set-Content -Path `$LogPath -Value ("ERROR|" + `$_.Exception.Message) -Encoding UTF8
    exit 1
}
"@

    try {
        Set-Content -Path $tempScript -Value $scriptBody -Encoding UTF8
        $psExe = Join-Path $env:WINDIR "System32\WindowsPowerShell\v1.0\powershell.exe"
        if (-not (Test-Path -Path $psExe)) { $psExe = "powershell.exe" }

        $argList = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$tempScript`""
        $isAdmin = $false
        try {
            $id = [System.Security.Principal.WindowsIdentity]::GetCurrent()
            $pr = New-Object System.Security.Principal.WindowsPrincipal($id)
            $isAdmin = $pr.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
        } catch { }

        if ($isAdmin) {
            $proc = Start-Process -FilePath $psExe -ArgumentList $argList -Wait -PassThru -WindowStyle Hidden
        } else {
            $proc = Start-Process -FilePath $psExe -ArgumentList $argList -Verb RunAs -Wait -PassThru
        }

        $logContent = if (Test-Path -Path $logPath) { (Get-Content -Path $logPath -Raw).Trim() } else { "" }
        if ($logContent.StartsWith("OK|")) {
            $parts = $logContent.Split("|")
            return [PSCustomObject]@{
                Success    = $true
                BackupFile = $parts[1]
                Message    = "Switched adapter(s) to DHCP: $($parts[2])`r`nPrevious configuration backed up to: $($parts[1])"
            }
        } elseif ($logContent.StartsWith("ERROR|")) {
            return [PSCustomObject]@{
                Success    = $false
                BackupFile = $null
                Message    = $logContent.Substring(6)
            }
        } else {
            return [PSCustomObject]@{
                Success    = $false
                BackupFile = $null
                Message    = "Operation cancelled or did not complete."
            }
        }
    } catch {
        return [PSCustomObject]@{
            Success    = $false
            BackupFile = $null
            Message    = "Switch to DHCP cancelled or failed: $($_.Exception.Message)"
        }
    } finally {
        Remove-Item -Path $tempScript -Force -ErrorAction SilentlyContinue
        Remove-Item -Path $logPath    -Force -ErrorAction SilentlyContinue
    }
}

function Invoke-DHCPRenewConsistencyTest {
    param(
        [int]$Cycles = 2,
        [hashtable]$Context = $null,
        [hashtable]$CancelFlag = $null
    )

    $sw    = [System.Diagnostics.Stopwatch]::StartNew()
    $text  = "DHCP Release/Renew Consistency Test ($Cycles cycles):`r`n"
    $color = "Green"
    $passed = $true
    $snapshots = New-Object System.Collections.ArrayList

    try {
        # Safety guard: identify and skip any static adapters; only test DHCP-enabled adapters
        $staticAdapters = @(Get-StaticNetworkAdapters)
        if ($staticAdapters.Count -gt 0) {
            $names = ($staticAdapters | ForEach-Object { "$($_.Name) ($($_.IPAddresses -join ', '))" }) -join "; "
            $text += " - WARNING: Static IP adapter(s) detected and preserved (not cleared): $names`r`n"
        }

        $dhcpConfigs = @(Get-CimInstance -ClassName Win32_NetworkAdapterConfiguration -ErrorAction Stop |
            Where-Object { $_.IPEnabled -and $_.DHCPEnabled })

        if ($dhcpConfigs.Count -eq 0) {
            $text  += " - SKIPPED: No active DHCP-enabled network adapters found.`r`n"
            $sw.Stop()
            return [PSCustomObject]@{
                Name       = "DHCP Renew Consistency"
                Group      = "Physical Link"
                Passed     = $false
                Skipped    = $true
                DurationMs = [int]$sw.ElapsedMilliseconds
                Data       = @()
                Lines      = @(@{ Text = $text.TrimEnd(); Color = "Black" })
            }
        }

        $seenByAdapter = @{}
        for ($cycle = 1; $cycle -le $Cycles; $cycle++) {
            if ($CancelFlag -and $CancelFlag.Cancelled) { break }
            $text += " - Cycle ${cycle} of ${Cycles}:`r`n"

            foreach ($cfg in $dhcpConfigs) {
                $ifaceName = $cfg.Description
                try {
                    $rel = Invoke-CimMethod -InputObject $cfg -MethodName ReleaseDHCPLease -ErrorAction SilentlyContinue
                    Start-Sleep -Milliseconds 300
                    $ren = Invoke-CimMethod -InputObject $cfg -MethodName RenewDHCPLease -ErrorAction Stop
                    Start-Sleep -Milliseconds 500

                    $refreshed = Get-CimInstance -ClassName Win32_NetworkAdapterConfiguration -Filter "Index = $($cfg.Index)" -ErrorAction Stop
                    $ip   = if ($refreshed.IPAddress) { ($refreshed.IPAddress | Where-Object { $_ -notlike "*:*" } | Select-Object -First 1) } else { "-" }
                    $mask = if ($refreshed.IPSubnet)  { ($refreshed.IPSubnet  | Select-Object -First 1) } else { "-" }
                    $gw   = if ($refreshed.DefaultIPGateway) { ($refreshed.DefaultIPGateway | Select-Object -First 1) } else { "-" }
                    $srv  = if ($refreshed.DHCPServer) { $refreshed.DHCPServer } else { "-" }

                    $sig = "$srv|$mask|$gw"
                    $snap = [PSCustomObject]@{
                        Cycle      = $cycle
                        Adapter    = $ifaceName
                        IP         = $ip
                        SubnetMask = $mask
                        Gateway    = $gw
                        DhcpServer = $srv
                    }
                    [void]$snapshots.Add($snap)
                    $text += "   - ${ifaceName}: IP=$ip Mask=$mask GW=$gw DHCP=$srv`r`n"

                    if (-not $seenByAdapter.ContainsKey($ifaceName)) {
                        $seenByAdapter[$ifaceName] = $sig
                    } elseif ($seenByAdapter[$ifaceName] -ne $sig) {
                        $passed = $false
                        $color  = "Red"
                        $text  += "   - ALERT: Inconsistent DHCP response on $ifaceName! Previous=$($seenByAdapter[$ifaceName]) vs Current=$sig (possible rogue DHCP server)`r`n"
                    }
                } catch {
                    $passed = $false
                    $color  = "Red"
                    $text  += "   - ${ifaceName}: Renew failed (Administrator rights may be required): $($_.Exception.Message)`r`n"
                }
            }
        }

        if ($passed) {
            $text += " - Consistency Check: PASSED (same DHCP server, subnet mask, and gateway across all $Cycles cycles).`r`n"
        }
    } catch {
        $passed = $false
        $color  = "Red"
        $text  += " - Error running DHCP consistency test: $($_.Exception.Message)`r`n"
    }

    $sw.Stop()
    $elapsedSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)
    $text = $text -replace "^DHCP Release/Renew Consistency Test", "DHCP Release/Renew Consistency Test (${elapsedSec}s) -"

    return [PSCustomObject]@{
        Name       = "DHCP Renew Consistency"
        Group      = "Physical Link"
        Passed     = $passed
        Skipped    = $false
        DurationMs = [int]$sw.ElapsedMilliseconds
        Data       = $snapshots.ToArray()
        Lines      = @(@{ Text = $text.TrimEnd(); Color = $color })
    }
}
