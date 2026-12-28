# NetDiag v17.5 - Connected Switch Discovery via LLDP / LLDP-MED / CDP (Beta, Requires Admin)
# Pure PowerShell zero-dependency L2 capture using Windows built-in NetEventPacketCapture
# (New-NetEventSession / Add-NetEventPacketCaptureProvider) with raw TLV decoding for:
#   - LLDP (IEEE 802.1AB): System Name, Management IP, Port ID/Desc, Capabilities, PVID/VLAN Name
#   - LLDP-MED (TIA-1057): Voice VLAN / Network Policy, Extended PoE Power/Source, Model/Serial/Firmware
#   - CDP (Cisco Discovery Protocol): Device ID, Management IP, Port ID, Platform, Native & VoIP VLAN, Duplex

function Invoke-SwitchLLDPTest {
    param(
        [int]$TimeoutSeconds = 64,
        [hashtable]$Context = $null,
        [hashtable]$CancelFlag = $null
    )

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $lines = New-Object System.Collections.ArrayList

    # 1. Check Administrator privileges
    $isAdmin = $false
    try {
        $id = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        $pr = New-Object System.Security.Principal.WindowsPrincipal($id)
        $isAdmin = $pr.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { }

    if (-not $isAdmin) {
        $sw.Stop()
        return [PSCustomObject]@{
            Name       = "Switch Discovery (LLDP/CDP)"
            Group      = "Beta"
            Passed     = $false
            HasWarning = $true
            Skipped    = $true
            DurationMs = [int]$sw.ElapsedMilliseconds
            Data       = @()
            Lines      = @(@{ Text = "Switch Discovery (LLDP / LLDP-MED / CDP): SKIPPED`r`n - Administrator privileges are required to capture L2 LLDP/CDP frames."; Color = "DarkOrange" })
        }
    }

    # Check active wired Ethernet adapters (LLDP/CDP normally only arrive on wired Ethernet ports)
    $wiredAdapters = @()
    try {
        $upAll = if ($Context -and $Context.ContainsKey("UpAdapters")) {
            @($Context.UpAdapters)
        } else {
            @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq "Up" })
        }
        $wiredAdapters = @($upAll | Where-Object {
            $n = "$($_.Name)"; $d = "$($_.InterfaceDescription)"
            ($n -notmatch 'Wi-Fi|Wireless|^vEthernet\b|VMnet\d+|DockerNAT|WSL|Default Switch') -and
            ($d -notmatch 'Wi-Fi|Wireless|802\.11|Hyper-V Virtual Ethernet|VirtualBox Host-Only|VMware Virtual Ethernet|KM-TEST Loopback')
        })
    } catch { }

    if (-not (Get-Command -Name "New-NetEventSession" -ErrorAction SilentlyContinue)) {
        $sw.Stop()
        return [PSCustomObject]@{
            Name       = "Switch Discovery (LLDP/CDP)"
            Group      = "Beta"
            Passed     = $false
            HasWarning = $true
            Skipped    = $true
            DurationMs = [int]$sw.ElapsedMilliseconds
            Data       = @()
            Lines      = @(@{ Text = "Switch Discovery (LLDP / LLDP-MED / CDP): SKIPPED`r`n - Windows NetEventPacketCapture cmdlets are unavailable on this OS."; Color = "DarkOrange" })
        }
    }

    function ConvertFrom-BigEndianUInt16 {
        param([byte[]]$Buf, [int]$Idx)
        return ([int]$Buf[$Idx] -shl 8) -bor [int]$Buf[$Idx + 1]
    }

    function Format-MacBytes {
        param([byte[]]$Buf, [int]$Idx, [int]$Len)
        $parts = New-Object System.Collections.ArrayList
        for ($k = 0; $k -lt $Len -and ($Idx + $k) -lt $Buf.Length; $k++) {
            [void]$parts.Add(("{0:X2}" -f $Buf[$Idx + $k]))
        }
        return ($parts -join ":")
    }

    function Get-CleanAscii {
        param([byte[]]$Buf, [int]$Idx, [int]$Len)
        if ($Len -le 0 -or $Idx -ge $Buf.Length) { return "" }
        $actual = [Math]::Min($Len, ($Buf.Length - $Idx))
        $str = [System.Text.Encoding]::UTF8.GetString($Buf, $Idx, $actual)
        return ($str -replace '[\x00-\x08\x0B\x0C\x0E-\x1F]', '').Trim()
    }

    function Parse-LldpFrame {
        param([byte[]]$Frame, [int]$Offset)

        $info = [ordered]@{
            Protocol       = "LLDP"
            SystemName     = ""
            ManagementIPs  = New-Object System.Collections.ArrayList
            PortId         = ""
            PortDesc       = ""
            ChassisId      = ""
            SystemDesc     = ""
            Capabilities   = ""
            NativeVlan     = ""
            VlanNames      = New-Object System.Collections.ArrayList
            VoiceVlan      = ""
            PoeInfo        = ""
            Model          = ""
            Firmware       = ""
            Serial         = ""
            Manufacturer   = ""
        }

        $pos = $Offset
        while (($pos + 2) -le $Frame.Length) {
            $tlvHdr  = ConvertFrom-BigEndianUInt16 -Buf $Frame -Idx $pos
            $tlvType = ($tlvHdr -shr 9) -band 0x7F
            $tlvLen  = $tlvHdr -band 0x1FF
            $pos    += 2

            if ($tlvType -eq 0) { break }
            if (($pos + $tlvLen) -gt $Frame.Length) { break }

            switch ($tlvType) {
                1 { # Chassis ID
                    if ($tlvLen -ge 2) {
                        $sub = $Frame[$pos]
                        if ($sub -eq 4 -and $tlvLen -eq 7) {
                            $info.ChassisId = Format-MacBytes -Buf $Frame -Idx ($pos + 1) -Len 6
                        } elseif ($sub -eq 5 -and $tlvLen -ge 6 -and $Frame[$pos + 1] -eq 1) {
                            $info.ChassisId = "$($Frame[$pos+2]).$($Frame[$pos+3]).$($Frame[$pos+4]).$($Frame[$pos+5])"
                        } else {
                            $info.ChassisId = Get-CleanAscii -Buf $Frame -Idx ($pos + 1) -Len ($tlvLen - 1)
                        }
                    }
                }
                2 { # Port ID
                    if ($tlvLen -ge 2) {
                        $sub = $Frame[$pos]
                        if ($sub -eq 3 -and $tlvLen -eq 7) {
                            $info.PortId = Format-MacBytes -Buf $Frame -Idx ($pos + 1) -Len 6
                        } else {
                            $info.PortId = Get-CleanAscii -Buf $Frame -Idx ($pos + 1) -Len ($tlvLen - 1)
                        }
                    }
                }
                4 { $info.PortDesc   = Get-CleanAscii -Buf $Frame -Idx $pos -Len $tlvLen }
                5 { $info.SystemName = Get-CleanAscii -Buf $Frame -Idx $pos -Len $tlvLen }
                6 {
                    $descRaw = (Get-CleanAscii -Buf $Frame -Idx $pos -Len $tlvLen) -replace '\r?\n', ' '
                    $info.SystemDesc = if ($descRaw.Length -gt 120) { $descRaw.Substring(0, 117) + "..." } else { $descRaw }
                }
                7 { # System Capabilities (enabled bits in bytes 2..3)
                    if ($tlvLen -ge 4) {
                        $enBits = ConvertFrom-BigEndianUInt16 -Buf $Frame -Idx ($pos + 2)
                        $caps = New-Object System.Collections.ArrayList
                        if ($enBits -band 0x0004) { [void]$caps.Add("Switch/Bridge") }
                        if ($enBits -band 0x0008) { [void]$caps.Add("WLAN AP") }
                        if ($enBits -band 0x0010) { [void]$caps.Add("Router") }
                        if ($enBits -band 0x0020) { [void]$caps.Add("Telephone") }
                        if ($enBits -band 0x0080) { [void]$caps.Add("Station") }
                        $info.Capabilities = ($caps -join ", ")
                    }
                }
                8 { # Management Address
                    if ($tlvLen -ge 6) {
                        $addrStrLen = $Frame[$pos]
                        $addrSub    = $Frame[$pos + 1]
                        if ($addrSub -eq 1 -and $addrStrLen -eq 5 -and ($pos + 6) -le $Frame.Length) {
                            $ipStr = "$($Frame[$pos+2]).$($Frame[$pos+3]).$($Frame[$pos+4]).$($Frame[$pos+5])"
                            if ($info.ManagementIPs -notcontains $ipStr) { [void]$info.ManagementIPs.Add($ipStr) }
                        } elseif ($addrSub -eq 2 -and $addrStrLen -eq 17 -and ($pos + 18) -le $Frame.Length) {
                            $ipBytes = New-Object byte[] 16
                            [Array]::Copy($Frame, $pos + 2, $ipBytes, 0, 16)
                            $ip6 = (New-Object System.Net.IPAddress(,$ipBytes)).ToString()
                            if ($info.ManagementIPs -notcontains $ip6) { [void]$info.ManagementIPs.Add($ip6) }
                        }
                    }
                }
                127 { # Organizationally Specific (IEEE 802.1 / LLDP-MED)
                    if ($tlvLen -ge 4) {
                        $oui = "{0:X2}-{1:X2}-{2:X2}" -f $Frame[$pos], $Frame[$pos + 1], $Frame[$pos + 2]
                        $orgSub = $Frame[$pos + 3]
                        $dOff   = $pos + 4
                        $dLen   = $tlvLen - 4

                        if ($oui -eq "00-80-C2") {
                            if ($orgSub -eq 1 -and $dLen -ge 2) {
                                $pvid = ConvertFrom-BigEndianUInt16 -Buf $Frame -Idx $dOff
                                if ($pvid -gt 0) { $info.NativeVlan = "$pvid" }
                            } elseif ($orgSub -eq 3 -and $dLen -ge 4) {
                                $vid   = ConvertFrom-BigEndianUInt16 -Buf $Frame -Idx $dOff
                                $vnLen = $Frame[$dOff + 2]
                                $vName = Get-CleanAscii -Buf $Frame -Idx ($dOff + 3) -Len $vnLen
                                if ($vid -gt 0) {
                                    $vEntry = if ($vName) { "$vid ($vName)" } else { "$vid" }
                                    if ($info.VlanNames -notcontains $vEntry) { [void]$info.VlanNames.Add($vEntry) }
                                }
                            }
                        } elseif ($oui -eq "00-12-BB") {
                            # LLDP-MED (TIA-1057)
                            $info.Protocol = "LLDP-MED"
                            switch ($orgSub) {
                                2 { # Network Policy (Voice VLAN)
                                    if ($dLen -ge 4) {
                                        $appType = $Frame[$dOff]
                                        $b1 = [int]$Frame[$dOff + 1]
                                        $b2 = [int]$Frame[$dOff + 2]
                                        $b3 = [int]$Frame[$dOff + 3]
                                        $unknownFlag = ($b1 -band 0x80) -ne 0
                                        $taggedFlag  = ($b1 -band 0x40) -ne 0
                                        $vlanId      = (($b1 -band 0x1F) -shl 7) -bor (($b2 -shr 1) -band 0x7F)
                                        $dscp        = $b3 -band 0x3F
                                        if ($appType -eq 1 -and -not $unknownFlag -and $vlanId -gt 0) {
                                            $tagTxt = if ($taggedFlag) { "Tagged" } else { "Untagged" }
                                            $info.VoiceVlan = "VLAN $vlanId ($tagTxt, DSCP $dscp)"
                                        }
                                    }
                                }
                                4 { # Extended Power-via-MDI (PoE)
                                    if ($dLen -ge 3) {
                                        $pwrFlags = $Frame[$dOff]
                                        $pwrType  = ($pwrFlags -shr 6) -band 0x03
                                        $pwrVal   = ConvertFrom-BigEndianUInt16 -Buf $Frame -Idx ($dOff + 1)
                                        $watts    = [Math]::Round($pwrVal / 10.0, 1)
                                        $typeLbl  = switch ($pwrType) { 0 { "PSE" } 1 { "PD" } default { "PoE" } }
                                        $info.PoeInfo = "$typeLbl ${watts}W"
                                    }
                                }
                                6  { $info.Firmware     = Get-CleanAscii -Buf $Frame -Idx $dOff -Len $dLen }
                                8  { $info.Serial       = Get-CleanAscii -Buf $Frame -Idx $dOff -Len $dLen }
                                9  { $info.Manufacturer = Get-CleanAscii -Buf $Frame -Idx $dOff -Len $dLen }
                                10 { $info.Model        = Get-CleanAscii -Buf $Frame -Idx $dOff -Len $dLen }
                            }
                        }
                    }
                }
            }
            $pos += $tlvLen
        }

        if ($info.SystemName -or $info.PortId -or $info.ManagementIPs.Count -gt 0) {
            return [PSCustomObject]$info
        }
        return $null
    }

    function Parse-CdpFrame {
        param([byte[]]$Frame, [int]$Offset)
        # Skip 4-byte CDP header (version, ttl, checksum)
        $pos = $Offset + 4
        if ($pos -ge $Frame.Length) { return $null }

        $info = [ordered]@{
            Protocol       = "CDP"
            SystemName     = ""
            ManagementIPs  = New-Object System.Collections.ArrayList
            PortId         = ""
            PortDesc       = ""
            ChassisId      = ""
            SystemDesc     = ""
            Capabilities   = ""
            NativeVlan     = ""
            VlanNames      = New-Object System.Collections.ArrayList
            VoiceVlan      = ""
            PoeInfo        = ""
            Model          = ""
            Firmware       = ""
            Serial         = ""
            Manufacturer   = "Cisco"
        }

        while (($pos + 4) -le $Frame.Length) {
            $tType = ConvertFrom-BigEndianUInt16 -Buf $Frame -Idx $pos
            $tLen  = ConvertFrom-BigEndianUInt16 -Buf $Frame -Idx ($pos + 2)
            if ($tLen -lt 4 -or ($pos + $tLen) -gt $Frame.Length) { break }
            $vOff  = $pos + 4
            $vLen  = $tLen - 4

            switch ($tType) {
                0x0001 { $info.SystemName = Get-CleanAscii -Buf $Frame -Idx $vOff -Len $vLen }
                0x0002 { # Addresses
                    if ($vLen -ge 4) {
                        $aPos = $vOff + 4
                        $aEnd = $vOff + $vLen
                        while (($aPos + 4) -le $aEnd) {
                            $pType = $Frame[$aPos]
                            $pLen  = $Frame[$aPos + 1]
                            $aPos += 2
                            if (($aPos + $pLen + 2) -gt $aEnd) { break }
                            $isIpv4 = ($pType -eq 1 -and $pLen -eq 1 -and $Frame[$aPos] -eq 0xCC)
                            $aPos += $pLen
                            $addrLen = ConvertFrom-BigEndianUInt16 -Buf $Frame -Idx $aPos
                            $aPos += 2
                            if ($isIpv4 -and $addrLen -eq 4 -and ($aPos + 4) -le $aEnd) {
                                $ipStr = "$($Frame[$aPos]).$($Frame[$aPos+1]).$($Frame[$aPos+2]).$($Frame[$aPos+3])"
                                if ($info.ManagementIPs -notcontains $ipStr) { [void]$info.ManagementIPs.Add($ipStr) }
                            }
                            $aPos += $addrLen
                        }
                    }
                }
                0x0016 { # Management Address (same encoding as 0x0002)
                    if ($vLen -ge 4) {
                        $aPos = $vOff + 4
                        $aEnd = $vOff + $vLen
                        while (($aPos + 4) -le $aEnd) {
                            $pType = $Frame[$aPos]
                            $pLen  = $Frame[$aPos + 1]
                            $aPos += 2
                            if (($aPos + $pLen + 2) -gt $aEnd) { break }
                            $isIpv4 = ($pType -eq 1 -and $pLen -eq 1 -and $Frame[$aPos] -eq 0xCC)
                            $aPos += $pLen
                            $addrLen = ConvertFrom-BigEndianUInt16 -Buf $Frame -Idx $aPos
                            $aPos += 2
                            if ($isIpv4 -and $addrLen -eq 4 -and ($aPos + 4) -le $aEnd) {
                                $ipStr = "$($Frame[$aPos]).$($Frame[$aPos+1]).$($Frame[$aPos+2]).$($Frame[$aPos+3])"
                                if ($info.ManagementIPs -notcontains $ipStr) { [void]$info.ManagementIPs.Add($ipStr) }
                            }
                            $aPos += $addrLen
                        }
                    }
                }
                0x0003 { $info.PortId = Get-CleanAscii -Buf $Frame -Idx $vOff -Len $vLen }
                0x0004 { # Capabilities (4-byte bitmask)
                    if ($vLen -ge 4) {
                        $cMask = ([int]$Frame[$vOff] -shl 24) -bor ([int]$Frame[$vOff+1] -shl 16) -bor ([int]$Frame[$vOff+2] -shl 8) -bor [int]$Frame[$vOff+3]
                        $caps = New-Object System.Collections.ArrayList
                        if ($cMask -band 0x01) { [void]$caps.Add("Router") }
                        if ($cMask -band 0x08) { [void]$caps.Add("Switch") }
                        if ($cMask -band 0x10) { [void]$caps.Add("Host") }
                        if ($cMask -band 0x20) { [void]$caps.Add("IGMP") }
                        $info.Capabilities = ($caps -join ", ")
                    }
                }
                0x0005 {
                    $verFirst = ((Get-CleanAscii -Buf $Frame -Idx $vOff -Len $vLen) -split '\r?\n')[0]
                    $info.SystemDesc = if ($verFirst.Length -gt 120) { $verFirst.Substring(0, 117) + "..." } else { $verFirst }
                }
                0x0006 { $info.Model = Get-CleanAscii -Buf $Frame -Idx $vOff -Len $vLen }
                0x000A { if ($vLen -ge 2) { $info.NativeVlan = "$(ConvertFrom-BigEndianUInt16 -Buf $Frame -Idx $vOff)" } }
                0x000E { if ($vLen -ge 3) { $info.VoiceVlan = "VLAN $(ConvertFrom-BigEndianUInt16 -Buf $Frame -Idx ($vOff + 1))" } }
            }
            $pos += $tLen
        }

        if ($info.SystemName -or $info.PortId -or $info.ManagementIPs.Count -gt 0) {
            return [PSCustomObject]$info
        }
        return $null
    }

    function Read-CapturedNeighborsFromEtl {
        param([string]$EtlFile)
        $found = New-Object System.Collections.ArrayList
        $seen  = New-Object System.Collections.Generic.HashSet[string]
        if (-not (Test-Path -Path $EtlFile)) { return $found.ToArray() }

        $events = @(Get-WinEvent -Path $EtlFile -Oldest -ErrorAction SilentlyContinue)
        foreach ($ev in $events) {
            $raw = $null
            foreach ($prop in $ev.Properties) {
                if ($prop.Value -is [byte[]] -and $prop.Value.Length -ge 20) {
                    $raw = [byte[]]$prop.Value
                }
            }
            if (-not $raw) { continue }

            $dstMac = Format-MacBytes -Buf $raw -Idx 0 -Len 6
            $ethOff = 12
            if (($ethOff + 2) -gt $raw.Length) { continue }
            $ethType = ConvertFrom-BigEndianUInt16 -Buf $raw -Idx $ethOff
            $payloadOff = 14
            if ($ethType -eq 0x8100 -and ($ethOff + 6) -le $raw.Length) {
                $ethType    = ConvertFrom-BigEndianUInt16 -Buf $raw -Idx ($ethOff + 4)
                $payloadOff = 18
            }

            $parsed = $null
            if ($ethType -eq 0x88CC) {
                $parsed = Parse-LldpFrame -Frame $raw -Offset $payloadOff
            } elseif ($dstMac -eq "01:00:0C:CC:CC:CC" -and ($payloadOff + 12) -le $raw.Length) {
                # Verify LLC/SNAP Cisco CDP signature: AA AA 03 00 00 0C 20 00
                if ($raw[$payloadOff] -eq 0xAA -and $raw[$payloadOff+1] -eq 0xAA -and $raw[$payloadOff+2] -eq 0x03 -and
                    $raw[$payloadOff+6] -eq 0x20 -and $raw[$payloadOff+7] -eq 0x00) {
                    $parsed = Parse-CdpFrame -Frame $raw -Offset ($payloadOff + 8)
                }
            }

            if ($parsed) {
                $sig = "$($parsed.Protocol)|$($parsed.SystemName)|$($parsed.PortId)|$(($parsed.ManagementIPs -join ','))"
                if ($seen.Add($sig)) {
                    [void]$found.Add($parsed)
                }
            }
        }
        return $found.ToArray()
    }

    # Two-phase listen: 33s pass (catches standard 30s LLDP quickly), then optional 31s pass for 60s CDP
    $passDurations = if ($TimeoutSeconds -gt 35) { @(33, [Math]::Max(5, ($TimeoutSeconds - 33))) } else { @($TimeoutSeconds) }
    $neighbors     = @()
    $captureError  = $null

    foreach ($passSec in $passDurations) {
        if ($CancelFlag -and $CancelFlag.Cancelled) { break }
        if ($neighbors.Count -gt 0) { break }

        $sessName = "NetDiagLLDP_" + ([Guid]::NewGuid().ToString("N").Substring(0, 8))
        $etlPath  = Join-Path $env:TEMP "$sessName.etl"

        try {
            Remove-NetEventSession -Name $sessName -ErrorAction SilentlyContinue | Out-Null
            New-NetEventSession -Name $sessName -LocalFilePath $etlPath -CaptureMode SaveToFile -ErrorAction Stop | Out-Null
            Add-NetEventPacketCaptureProvider -SessionName $sessName -CaptureType Physical -TruncationLength 1514 -LinkLayerAddress @("01-80-C2-00-00-0E", "01-80-C2-00-00-03", "01-80-C2-00-00-00", "01-00-0C-CC-CC-CC") -ErrorAction Stop | Out-Null
            Start-NetEventSession -Name $sessName -ErrorAction Stop | Out-Null

            $passSw = [System.Diagnostics.Stopwatch]::StartNew()
            while ($passSw.Elapsed.TotalSeconds -lt $passSec) {
                if ($CancelFlag -and $CancelFlag.Cancelled) { break }
                Start-Sleep -Milliseconds 250
            }

            Stop-NetEventSession -Name $sessName -ErrorAction SilentlyContinue | Out-Null
            Remove-NetEventSession -Name $sessName -ErrorAction SilentlyContinue | Out-Null

            if (-not ($CancelFlag -and $CancelFlag.Cancelled)) {
                $neighbors = @(Read-CapturedNeighborsFromEtl -EtlFile $etlPath)
            }
        } catch {
            $captureError = $_.Exception.Message
            try { Stop-NetEventSession -Name $sessName -ErrorAction SilentlyContinue | Out-Null } catch { }
            try { Remove-NetEventSession -Name $sessName -ErrorAction SilentlyContinue | Out-Null } catch { }
            break
        } finally {
            Remove-Item -Path $etlPath -Force -ErrorAction SilentlyContinue
        }
    }

    $sw.Stop()
    $elapsedSec = [Math]::Round($sw.Elapsed.TotalSeconds, 2)

    if ($captureError) {
        return [PSCustomObject]@{
            Name       = "Switch Discovery (LLDP/CDP)"
            Group      = "Beta"
            Passed     = $false
            HasWarning = $true
            Skipped    = $false
            DurationMs = [int]$sw.ElapsedMilliseconds
            Data       = @()
            Lines      = @(
                @{ Text = "Switch Discovery (LLDP / LLDP-MED / CDP) (${elapsedSec}s) [BETA]:"; Color = "Red"; Bold = $true },
                @{ Text = " - Capture error: $captureError`r`n - Note: Only one Windows NDIS Packet Capture session can run at a time."; Color = "Red" }
            )
        }
    }

    if ($neighbors.Count -gt 0) {
        [void]$lines.Add(@{ Text = "Switch Discovery (LLDP / LLDP-MED / CDP) (${elapsedSec}s) [BETA]:"; Color = "Green"; Bold = $true })
        foreach ($n in $neighbors) {
            $ipText = if ($n.ManagementIPs.Count -gt 0) { ($n.ManagementIPs -join ", ") } else { "(Not advertised in frame)" }
            $blk  = " - [$($n.Protocol)] Switch: $(if ($n.SystemName) { $n.SystemName } else { '(Unnamed)' })`r`n"
            $blk += "   - Management IP: $ipText`r`n"
            if ($n.PortId)       { $blk += "   - Switch Port:   $($n.PortId)$(if ($n.PortDesc -and $n.PortDesc -ne $n.PortId) { " ($($n.PortDesc))" })`r`n" }
            if ($n.NativeVlan)   { $blk += "   - Native VLAN:   $($n.NativeVlan)`r`n" }
            if ($n.VlanNames.Count -gt 0) { $blk += "   - Advertised VLANs: $($n.VlanNames -join ', ')`r`n" }
            if ($n.VoiceVlan)    { $blk += "   - Voice VLAN (MED): $($n.VoiceVlan)`r`n" }
            if ($n.PoeInfo)      { $blk += "   - PoE (LLDP-MED):   $($n.PoeInfo)`r`n" }
            if ($n.Model)        { $blk += "   - Model / Platform: $($n.Model)$(if ($n.Manufacturer -and $n.Model -notlike "*$($n.Manufacturer)*") { " ($($n.Manufacturer))" })`r`n" }
            if ($n.Capabilities) { $blk += "   - Capabilities:  $($n.Capabilities)`r`n" }
            if ($n.ChassisId)    { $blk += "   - Chassis ID:    $($n.ChassisId)`r`n" }
            if ($n.SystemDesc)   { $blk += "   - Description:   $($n.SystemDesc)`r`n" }
            [void]$lines.Add(@{ Text = $blk.TrimEnd(); Color = "Green" })
        }

        return [PSCustomObject]@{
            Name       = "Switch Discovery (LLDP/CDP)"
            Group      = "Beta"
            Passed     = $true
            HasWarning = $false
            Skipped    = $false
            DurationMs = [int]$sw.ElapsedMilliseconds
            Data       = $neighbors
            Lines      = $lines.ToArray()
        }
    }

    $wiredNote = if ($wiredAdapters.Count -eq 0) {
        " - Note: No active wired Ethernet adapter was detected (Wi-Fi access points typically do not forward LLDP/CDP to wireless clients)."
    } else {
        " - Wired adapter(s) monitored: $(($wiredAdapters | ForEach-Object { $_.Name }) -join ', ')`r`n - No LLDP or CDP advertisements received within ${elapsedSec}s (LLDP/CDP may be disabled on the switch port, or the NIC driver may consume LLDP in hardware)."
    }

    return [PSCustomObject]@{
        Name       = "Switch Discovery (LLDP/CDP)"
        Group      = "Beta"
        Passed     = $true
        HasWarning = $true
        Skipped    = $false
        DurationMs = [int]$sw.ElapsedMilliseconds
        Data       = @()
        Lines      = @(
            @{ Text = "Switch Discovery (LLDP / LLDP-MED / CDP) (${elapsedSec}s) [BETA]:"; Color = "DarkOrange"; Bold = $true },
            @{ Text = $wiredNote; Color = "DarkOrange" }
        )
    }
}
