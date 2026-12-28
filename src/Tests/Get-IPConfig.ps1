# NetDiag v16.1 - IP Configuration Inspector (UI-free modular task)

function Invoke-IPConfigTask {
    param(
        [hashtable]$Context = $null,
        [hashtable]$CancelFlag = $null
    )

    $sw    = [System.Diagnostics.Stopwatch]::StartNew()
    $lines = New-Object System.Collections.ArrayList
    $data  = [PSCustomObject]@{
        UpAdapters   = @()
        DownAdapters = @()
        IPConfig     = @()
    }

    try {
        $adapters     = @(Get-NetAdapter -ErrorAction Stop)
        $downList     = @($adapters | Where-Object { $_.Status -ne "Up" })
        $upList       = @($adapters | Where-Object { $_.Status -eq "Up" })
        $ipConfigObjs = @(Get-NetIPConfiguration -ErrorAction Stop)

        $data.DownAdapters = $downList
        $data.UpAdapters   = $upList
        $data.IPConfig     = $ipConfigObjs

        $downAdapters = ($downList | Format-Table Name, MacAddress, LinkSpeed, InterfaceDescription | Out-String -Width 120).Trim()
        $upAdapters   = ($upList   | Format-List Name, MediaConnectionState, MacAddress, LinkSpeed, SystemName, InterfaceDescription | Out-String -Width 120).Trim()
        $ipConfig     = ($ipConfigObjs | Out-String -Width 120).Trim()

        [void]$lines.Add(@{ Text = "=== Down Interfaces ==="; Color = "Red" })
        [void]$lines.Add(@{ Text = if ($downAdapters) { $downAdapters } else { "(None)" }; Color = "Black" })
        [void]$lines.Add(@{ Text = "=== Up Interfaces ==="; Color = "Green" })
        [void]$lines.Add(@{ Text = if ($upAdapters) { $upAdapters } else { "(None)" }; Color = "Black" })
        [void]$lines.Add(@{ Text = "=== IP Configuration ==="; Color = "Blue" })
        [void]$lines.Add(@{ Text = if ($ipConfig) { $ipConfig } else { "(None)" }; Color = "Black" })
        $passed = $true
    } catch {
        [void]$lines.Add(@{ Text = "Error retrieving IP configuration: $($_.Exception.Message)"; Color = "Red" })
        $passed = $false
    }

    $sw.Stop()
    return [PSCustomObject]@{
        Name       = "IP Configuration"
        Group      = "Advanced"
        Passed     = $passed
        Skipped    = $false
        DurationMs = [int]$sw.ElapsedMilliseconds
        Data       = $data
        Lines      = $lines.ToArray()
    }
}
