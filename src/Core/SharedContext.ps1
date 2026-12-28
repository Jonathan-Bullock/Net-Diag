# NetDiag v17.0 - Optional Shared Context Collector
# Captures a thread-safe, read-only local network snapshot once in Phase 1 so Phase 2 & Phase 3
# parallel workers avoid redundant adapter/IP/route/WMI/API queries while still staying 100% standalone-capable.

function New-NetDiagSharedContext {
    param([hashtable]$CancelFlag = $null)

    $adaptersList = New-Object System.Collections.ArrayList
    $upList       = New-Object System.Collections.ArrayList
    $ipCfgList    = New-Object System.Collections.ArrayList
    $gateways     = @()
    $domain       = $null

    # 1. Project NetAdapter objects into plain thread-safe PSCustomObjects
    try {
        $rawAdapters = @(Get-NetAdapter -ErrorAction SilentlyContinue)
        foreach ($ad in $rawAdapters) {
            $obj = [PSCustomObject]@{
                Name                 = $ad.Name
                Status               = $ad.Status.ToString()
                MacAddress           = $ad.MacAddress
                LinkSpeed            = $ad.LinkSpeed
                ifIndex              = [int]$ad.ifIndex
                InterfaceDescription = $ad.InterfaceDescription
                Virtual              = [bool]$ad.Virtual
                MediaConnectionState = if ($ad.MediaConnectionState) { $ad.MediaConnectionState.ToString() } else { "" }
                SystemName           = $ad.SystemName
            }
            [void]$adaptersList.Add($obj)
            if ($obj.Status -eq "Up") {
                [void]$upList.Add($obj)
            }
        }
    } catch { }

    # 2. Project NetIPConfiguration into plain thread-safe objects
    try {
        $rawIpCfgs = @(Get-NetIPConfiguration -ErrorAction SilentlyContinue)
        foreach ($ic in $rawIpCfgs) {
            $dnsAddrs = @()
            if ($ic.DNSServer -and $ic.DNSServer.ServerAddresses) {
                $dnsAddrs = @($ic.DNSServer.ServerAddresses | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
            }
            $netStatus = if ($ic.NetAdapter -and $ic.NetAdapter.Status) { $ic.NetAdapter.Status.ToString() } else { "Unknown" }
            [void]$ipCfgList.Add([PSCustomObject]@{
                InterfaceAlias   = $ic.InterfaceAlias
                InterfaceIndex   = [int]$ic.InterfaceIndex
                NetAdapterStatus = $netStatus
                DnsServers       = $dnsAddrs
            })
        }
    } catch { }

    # 3. Default gateways (0.0.0.0/0)
    try {
        $gateways = @(
            (Get-NetRoute -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue).NextHop |
                Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
                Select-Object -Unique
        )
    } catch { }

    # 4. Computer domain (CIM with WMI fallback)
    try {
        $cs = $null
        try {
            $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
        } catch {
            $cs = Get-WmiObject -Class Win32_ComputerSystem -ErrorAction SilentlyContinue
        }
        if ($cs) { $domain = $cs.Domain }
    } catch { }

    # Thread-safe hashtable enriched across phases (Phase 1 -> Phase 2 -> Phase 3)
    return [hashtable]::Synchronized(@{
        Adapters          = $adaptersList.ToArray()
        UpAdapters        = $upList.ToArray()
        PhysicalConnected = ($upList.Count -gt 0)
        IPConfigurations  = $ipCfgList.ToArray()
        DefaultGateways   = $gateways
        Domain            = $domain
        WanInfo           = $null   # Populated by Invoke-ISPGatewayPingTest (Phase 2)
        TracerouteHops    = $null   # Populated by Invoke-TraceRouteTest (Phase 2)
        LatencyStats      = $null   # Populated by Invoke-LatencyJitterTest (Phase 2)
    })
}
