# NetDiag v17.15 - Multi-Threaded Modular Network Diagnostics Tool
# Compatible with Windows PowerShell 5.1, PowerShell 7+, and PS2EXE
# 100% portable as a single file (no external config files required).

try { Clear-Host } catch { }

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# Ensure TLS 1.2 is enabled on Windows PowerShell 5.1 / .NET Framework for HTTPS calls
try {
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
} catch { }

$script:SourceRoot = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }

#region MODULE_LOAD
# During development, dot-source modular core & test files from src/.
# Build-NetDiag.ps1 replaces this region with the inlined source when creating a single-file / PS2EXE bundle.
foreach ($coreFile in @("ParallelHelpers.ps1", "SharedContext.ps1", "TestRegistry.ps1", "Installer.ps1", "SiteConfig.ps1", "NetworkTools.ps1")) {
    $corePath = Join-Path (Join-Path $script:SourceRoot "Core") $coreFile
    if (-not (Test-Path -Path $corePath)) {
        throw "Missing required core module: $corePath"
    }
    . $corePath
}

foreach ($entry in (Get-NetDiagTestRegistry)) {
    $testPath = Join-Path (Join-Path $script:SourceRoot "Tests") $entry.File
    if (-not (Test-Path -Path $testPath)) {
        throw "Missing required test module: $testPath"
    }
    . $testPath
}
#endregion MODULE_LOAD

<#-----------------------------------------Thread Pool Configuration----------------------------------------#>
$script:DefaultMaxThreads = [Math]::Min(16, [Math]::Max(8, [Environment]::ProcessorCount * 2))
$script:MaxThreads        = $script:DefaultMaxThreads
$script:RunspacePool      = $null
$script:TestRegistry      = @(Get-NetDiagTestRegistry)

$script:SharedFunctionNames = @(
    "Invoke-ParallelPing",
    "Invoke-ParallelDnsResolve",
    "Invoke-ParallelTcpConnect",
    "New-NetDiagSharedContext",
    "Get-NetDiagDataDirectory",
    "Get-NetDiagSiteConfigPath",
    "Get-NetDiagDefaultSiteConfig",
    "Import-NetDiagSiteCsv",
    "Get-NetDiagSiteConfig",
    "Get-DiscoveredSiteTargets",
    "Save-NetDiagSiteConfig",
    "Add-NetDiagSiteTarget",
    "Get-StaticNetworkAdapters",
    "Invoke-DHCPRenewConsistencyTest"
) + @($script:TestRegistry | ForEach-Object { $_.Command } | Select-Object -Unique)

function Initialize-RunspacePool {
    param([int]$MaxThreads = $script:MaxThreads)

    Close-RunspacePool

    $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    foreach ($fnName in $script:SharedFunctionNames) {
        $cmd   = Get-Command -Name $fnName -CommandType Function -ErrorAction Stop
        $entry = New-Object System.Management.Automation.Runspaces.SessionStateFunctionEntry($fnName, $cmd.Definition)
        $iss.Commands.Add($entry)
    }

    # Avoid passing $Host so PS2EXE GUI builds do not depend on a custom host implementation
    $pool = [runspacefactory]::CreateRunspacePool($iss)
    [void]$pool.SetMinRunspaces(1)
    [void]$pool.SetMaxRunspaces($MaxThreads)
    try { $pool.ApartmentState = "MTA" } catch { }
    try { $pool.ThreadOptions  = "ReuseThread" } catch { }
    $pool.Open()

    $script:MaxThreads   = $MaxThreads
    $script:RunspacePool = $pool
}

function Close-RunspacePool {
    param([switch]$Async)
    if ($script:RunspacePool) {
        $pool = $script:RunspacePool
        $script:RunspacePool = $null
        if ($Async) {
            try { $pool.BeginClose($null, $null) | Out-Null } catch { }
        } else {
            try { $pool.Close() } catch { }
            try { $pool.Dispose() } catch { }
        }
    }
}

<#-----------------------------------------UI Setup----------------------------------------#>
$script:BaseFormWidth    = 620
$script:BaseFormHeight   = 735
$script:DrawerWidth      = 348
$script:DrawerOpen       = $false
$script:UserClosedDrawer = $false
$script:PopOutForm       = $null
$script:PopOutControls   = New-Object System.Collections.ArrayList
$script:PopOutStatusRows = @{}
$script:LastRunSpec      = $null
$script:LastRunLabel     = "All Standard Tests"

# Cached RichTextBox fonts for fast Bold / Underline styling (disposed on FormClosed)
$script:FontRegular       = New-Object System.Drawing.Font("Consolas", 10, [System.Drawing.FontStyle]::Regular)
$script:FontBold          = New-Object System.Drawing.Font("Consolas", 10, [System.Drawing.FontStyle]::Bold)
$script:FontUnderline     = New-Object System.Drawing.Font("Consolas", 10, [System.Drawing.FontStyle]::Underline)
$script:FontBoldUnderline = New-Object System.Drawing.Font("Consolas", 10, ([System.Drawing.FontStyle]::Bold -bor [System.Drawing.FontStyle]::Underline))
$script:DiagramTitleFont  = New-Object System.Drawing.Font("Segoe UI", 8, [System.Drawing.FontStyle]::Bold)
$script:DiagramSubFont    = New-Object System.Drawing.Font("Segoe UI", 7.25, [System.Drawing.FontStyle]::Regular)

function Open-NetDiagUrl {
    param([string]$Url)
    try {
        Start-Process -FilePath $Url
    } catch {
        [System.Windows.Forms.MessageBox]::Show("Could not open URL: $Url`n$($_.Exception.Message)", "Open Website")
    }
}

#region EMBEDDED_ICON
# Jo-Labs logo icon (sourced from https://jo-labs.net/assets/img/favicon.png; 16x16 & 32x32 BMP-DIB)
$script:EmbeddedAppIconBase64 = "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"
#endregion EMBEDDED_ICON

function Get-NetDiagAppIcon {
    # 1. When compiled to .exe via Build-NetDiag.ps1 -CompileExe, reuse the embedded .exe icon
    try {
        $procPath = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
        if ($procPath -and (Test-Path -Path $procPath)) {
            $procName = [System.IO.Path]::GetFileName($procPath).ToLowerInvariant()
            if ($procName -notin @("powershell.exe", "pwsh.exe", "powershell_ise.exe")) {
                $extracted = [System.Drawing.Icon]::ExtractAssociatedIcon($procPath)
                if ($extracted) { return $extracted }
            }
        }
    } catch { }

    # 2. When running modular src/ directly, load src/Assets/jo-labs.ico if present
    try {
        $localIco = Join-Path (Join-Path $script:SourceRoot "Assets") "jo-labs.ico"
        if (Test-Path -Path $localIco) {
            return (New-Object System.Drawing.Icon($localIco))
        }
    } catch { }

    # 3. Fallback: decode embedded Jo-Labs icon (zero external files required)
    try {
        if (-not [string]::IsNullOrWhiteSpace($script:EmbeddedAppIconBase64)) {
            $bytes = [Convert]::FromBase64String($script:EmbeddedAppIconBase64)
            $ms = New-Object System.IO.MemoryStream(,$bytes)
            try {
                $tmpIco = New-Object System.Drawing.Icon($ms)
                $cloned = [System.Drawing.Icon]$tmpIco.Clone()
                $tmpIco.Dispose()
                return $cloned
            } finally {
                $ms.Dispose()
            }
        }
    } catch { }

    return $null
}

$script:IsRunningAsAdmin = $false
try {
    $curId = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $curPr = New-Object System.Security.Principal.WindowsPrincipal($curId)
    $script:IsRunningAsAdmin = $curPr.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
} catch { }

$script:AppIcon = Get-NetDiagAppIcon

$adminSuffix = if ($script:IsRunningAsAdmin) { " [Admin]" } else { "" }
$form = New-Object System.Windows.Forms.Form
$form.Text = "Network Diagnostics Tool v$($script:NetDiagVersion) (Multi-Threaded)$adminSuffix"
$form.Size = New-Object System.Drawing.Size($script:BaseFormWidth, $script:BaseFormHeight)
$form.MinimumSize = New-Object System.Drawing.Size($script:BaseFormWidth, $script:BaseFormHeight)
$form.StartPosition = "CenterScreen"
if ($script:AppIcon) { $form.Icon = $script:AppIcon }

# Main left panel (fills available space left of the collapsible drawer)
$mainPanel = New-Object System.Windows.Forms.Panel
$mainPanel.Dock = "Fill"
$mainPanel.Size = New-Object System.Drawing.Size(604, 672)

# Output RichTextBox (color-coded with Bold, Underline & clickable URL support)
$outputBox = New-Object System.Windows.Forms.RichTextBox
$outputBox.Location = New-Object System.Drawing.Point(10, 10)
$outputBox.Size = New-Object System.Drawing.Size(584, 342)
$outputBox.Multiline = $true
$outputBox.ScrollBars = "Vertical"
$outputBox.ReadOnly = $true
$outputBox.DetectUrls = $true
$outputBox.Anchor = "Top,Left,Right,Bottom"
$outputBox.Font = $script:FontRegular
$outputBox.Add_LinkClicked({
    param($sender, $e)
    if ($e -and $e.LinkText -match '^https?://') {
        Open-NetDiagUrl -Url $e.LinkText
    }
})
$mainPanel.Controls.Add($outputBox)

# Progress bar
$progressBar = New-Object System.Windows.Forms.ProgressBar
$progressBar.Location = New-Object System.Drawing.Point(10, 360)
$progressBar.Size = New-Object System.Drawing.Size(584, 20)
$progressBar.Minimum = 0
$progressBar.Maximum = 100
$progressBar.Value = 0
$progressBar.Anchor = "Bottom, Left, Right"
$mainPanel.Controls.Add($progressBar)

# Status label
$statusLabel = New-Object System.Windows.Forms.Label
$statusLabel.Location = New-Object System.Drawing.Point(10, 386)
$statusLabel.Size = New-Object System.Drawing.Size(584, 20)
$statusLabel.Text = "Status: Idle (Threads: $($script:MaxThreads))"
$statusLabel.Anchor = "Bottom, Left, Right"
$mainPanel.Controls.Add($statusLabel)

# Dynamic button layout panel (2 neat rows of 4 buttons)
$buttonPanel = New-Object System.Windows.Forms.FlowLayoutPanel
$buttonPanel.Location = New-Object System.Drawing.Point(10, 410)
$buttonPanel.Size = New-Object System.Drawing.Size(584, 150)
$buttonPanel.FlowDirection = "LeftToRight"
$buttonPanel.WrapContents = $true
$buttonPanel.Anchor = "Bottom, Left, Right"
$buttonPanel.Padding = New-Object System.Windows.Forms.Padding(5)
$buttonPanel.AutoScroll = $true
$mainPanel.Controls.Add($buttonPanel)

<#-----------------------------------------Live Visual Network Status Diagram----------------------------------------#>
$script:DiagramNodeOrder = @("PC", "Gateway", "DNS", "ISP", "Cloud")
$script:DiagramNodeLabels = @{
    PC      = "This PC"
    Gateway = "Gateway"
    DNS     = "DNS"
    ISP     = "ISP / WAN"
    Cloud   = "Internet"
}
$script:CommandToDiagramNode = @{
    "Invoke-PhysicalLinkTest"          = "PC"
    "Invoke-DHCPAndIPHealthTest"       = "PC"
    "Invoke-NetworkEventLogsTest"      = "PC"
    "Invoke-DHCPServerTrackerTest"     = "PC"
    "Invoke-DHCPRenewConsistencyTest"  = "PC"
    "Invoke-LocalGatewayPingTest"      = "Gateway"
    "Invoke-LatencyJitterTest"         = "Gateway"
    "Invoke-SiteTargetsTest"           = "Gateway"
    "Invoke-SwitchLLDPTest"            = "Gateway"
    "Invoke-LANSwitchDiscoveryTest"    = "Gateway"
    "Invoke-DNSServersPerInterfaceTest" = "DNS"
    "Invoke-LocalDNSTest"              = "DNS"
    "Invoke-PublicDNSTest"             = "DNS"
    "Invoke-ISPGatewayPingTest"        = "ISP"
    "Invoke-TraceRouteTest"            = "ISP"
    "Invoke-CGNATTest"                 = "ISP"
    "Invoke-DNSHijackingTest"          = "ISP"
    "Invoke-PathMTUTest"               = "ISP"
    "Invoke-ExternalPingTest"          = "Cloud"
    "Invoke-PortConnectivityTest"      = "Cloud"
    "Invoke-HTTPAndCaptivePortalTest"  = "Cloud"
    "Invoke-CloudServicesTest"         = "Cloud"
    "Invoke-VoIPTest"                  = "Cloud"
    "Invoke-ExternalPortScanTest"      = "Cloud"
}
$script:DiagramNodeCmdStates = @{
    PC      = @{}
    Gateway = @{}
    DNS     = @{}
    ISP     = @{}
    Cloud   = @{}
}
$script:HoveredDiagramNode = $null
$script:DiagramNodeTooltips = @{
    PC      = "Click to re-test This PC (Data Link, DHCP Health & Event Logs)"
    Gateway = "Click to re-test Gateway (Local Gateway Ping & Latency/Jitter)"
    DNS     = "Click to re-test DNS (Interface, Local & Public DNS)"
    ISP     = "Click to re-test ISP / WAN (ISP Gateway, PathPing, CGNAT & DNS Hijacking)"
    Cloud   = "Click to re-test Internet (External Ping, Ports, HTTP & Cloud Services)"
}

function Get-DiagramNodeAggregateState {
    param([string]$NodeKey)
    $map = $script:DiagramNodeCmdStates[$NodeKey]
    if (-not $map -or $map.Count -eq 0) { return "Idle" }
    $vals = @($map.Values)
    if ($vals -contains "Running") { return "Running" }
    if ($vals -contains "Failed")  { return "Failed" }
    if ($vals -contains "Warn")    { return "Warn" }
    if ($vals -contains "Passed")  { return "Passed" }
    return "Idle"
}

function Get-DiagramStateColor {
    param([string]$State)
    switch ($State) {
        "Running" { return [System.Drawing.Color]::RoyalBlue }
        "Passed"  { return [System.Drawing.Color]::ForestGreen }
        "Warn"    { return [System.Drawing.Color]::DarkOrange }
        "Failed"  { return [System.Drawing.Color]::Firebrick }
        default   { return [System.Drawing.Color]::SlateGray }
    }
}

function Get-DiagramStateText {
    param([string]$State)
    switch ($State) {
        "Running" { return "Testing..." }
        "Passed"  { return "OK" }
        "Warn"    { return "WARN" }
        "Failed"  { return "FAILED" }
        default   { return "Idle" }
    }
}

function Update-DiagramCommandState {
    param(
        [string]$Command,
        [string]$State
    )
    if (-not $script:CommandToDiagramNode.ContainsKey($Command)) { return }
    $nodeKey = $script:CommandToDiagramNode[$Command]
    if ($State -eq "Idle") {
        $script:DiagramNodeCmdStates[$nodeKey].Remove($Command)
    } else {
        $script:DiagramNodeCmdStates[$nodeKey][$Command] = $State
    }
    if ($diagramPanel) { $diagramPanel.Invalidate() }
}

function Reset-DiagramState {
    foreach ($k in $script:DiagramNodeOrder) {
        $script:DiagramNodeCmdStates[$k] = @{}
    }
    if ($diagramPanel) { $diagramPanel.Invalidate() }
}

function Get-DiagramNodeAtPoint {
    param(
        [System.Windows.Forms.Panel]$Panel,
        [int]$X,
        [int]$Y
    )
    $w = [int]$Panel.ClientSize.Width
    $h = [int]$Panel.ClientSize.Height
    if ($w -lt 120 -or $h -lt 50 -or $Y -lt 2 -or $Y -gt ($h - 2)) { return $null }

    $count   = $script:DiagramNodeOrder.Count
    $marginX = 52
    $spanX   = [Math]::Max(40, ($w - ($marginX * 2)))
    $stepX   = $spanX / [double]($count - 1)
    $halfHit = [int][Math]::Min(46, [Math]::Floor($stepX / 2.2))

    for ($i = 0; $i -lt $count; $i++) {
        $cx = [int][Math]::Round($marginX + ($i * $stepX))
        if ($X -ge ($cx - $halfHit) -and $X -le ($cx + $halfHit)) {
            return $script:DiagramNodeOrder[$i]
        }
    }
    return $null
}

$diagramPanel = New-Object System.Windows.Forms.Panel
$diagramPanel.Location    = New-Object System.Drawing.Point(10, 565)
$diagramPanel.Size        = New-Object System.Drawing.Size(584, 82)
$diagramPanel.Anchor      = "Bottom, Left, Right"
$diagramPanel.BorderStyle = "FixedSingle"
$diagramPanel.BackColor   = [System.Drawing.Color]::FromArgb(248, 250, 252)
try {
    $dbProp = [System.Windows.Forms.Panel].GetProperty("DoubleBuffered", [System.Reflection.BindingFlags]"Instance,NonPublic")
    if ($dbProp) { $dbProp.SetValue($diagramPanel, $true, $null) }
} catch { }

$diagramPanel.Add_Resize({ $diagramPanel.Invalidate() })
$diagramPanel.Add_MouseMove({
    param($sender, $e)
    $hit = Get-DiagramNodeAtPoint -Panel $sender -X $e.X -Y $e.Y
    if ($hit -ne $script:HoveredDiagramNode) {
        $script:HoveredDiagramNode = $hit
        if ($hit -and -not $script:RunState.IsRunning) {
            $sender.Cursor = [System.Windows.Forms.Cursors]::Hand
            if ($script:DiagramNodeTooltips.ContainsKey($hit)) {
                $toolTip.SetToolTip($sender, $script:DiagramNodeTooltips[$hit])
            }
        } else {
            $sender.Cursor = [System.Windows.Forms.Cursors]::Default
            $toolTip.SetToolTip($sender, "Live network path status - click any device icon to re-test that section")
        }
        $sender.Invalidate()
    }
})
$diagramPanel.Add_MouseLeave({
    param($sender, $e)
    if ($null -ne $script:HoveredDiagramNode) {
        $script:HoveredDiagramNode = $null
        $sender.Cursor = [System.Windows.Forms.Cursors]::Default
        $sender.Invalidate()
    }
})
$diagramPanel.Add_MouseClick({
    param($sender, $e)
    if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
    if ($script:RunState.IsRunning) { return }
    $hit = Get-DiagramNodeAtPoint -Panel $sender -X $e.X -Y $e.Y
    if ($hit) {
        Start-DiagramNodeRun -NodeKey $hit
    }
})
$diagramPanel.Add_Paint({
    param($sender, $e)
    $g = $e.Graphics
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias

    $w = [int]$sender.ClientSize.Width
    $h = [int]$sender.ClientSize.Height
    if ($w -lt 120 -or $h -lt 50) { return }

    $count   = $script:DiagramNodeOrder.Count
    $marginX = 52
    $spanX   = [Math]::Max(40, ($w - ($marginX * 2)))
    $stepX   = $spanX / [double]($count - 1)
    $centerY = 26

    $nodeCenters = @()
    $nodeStates  = @()
    for ($i = 0; $i -lt $count; $i++) {
        $cx = [int][Math]::Round($marginX + ($i * $stepX))
        $nodeCenters += $cx
        $nodeStates  += (Get-DiagramNodeAggregateState -NodeKey $script:DiagramNodeOrder[$i])
    }

    # Draw connecting links between devices
    for ($i = 0; $i -lt ($count - 1); $i++) {
        $sA = $nodeStates[$i]
        $sB = $nodeStates[$i + 1]
        $linkColor = [System.Drawing.Color]::Silver
        if ($sA -eq "Failed" -or $sB -eq "Failed") {
            $linkColor = [System.Drawing.Color]::Firebrick
        } elseif ($sA -eq "Warn" -or $sB -eq "Warn") {
            $linkColor = [System.Drawing.Color]::DarkOrange
        } elseif ($sA -eq "Running" -or $sB -eq "Running") {
            $linkColor = [System.Drawing.Color]::RoyalBlue
        } elseif ($sA -eq "Passed" -and $sB -eq "Passed") {
            $linkColor = [System.Drawing.Color]::ForestGreen
        } elseif ($sA -eq "Passed" -or $sB -eq "Passed") {
            $linkColor = [System.Drawing.Color]::MediumSeaGreen
        }

        $linkPen = New-Object System.Drawing.Pen($linkColor, 2.5)
        if ($sA -eq "Failed" -or $sB -eq "Failed") {
            $linkPen.DashStyle = [System.Drawing.Drawing2D.DashStyle]::Dash
        }
        $x1 = [int]($nodeCenters[$i] + 21)
        $x2 = [int]($nodeCenters[$i + 1] - 21)
        if ($x2 -gt $x1) {
            $g.DrawLine($linkPen, $x1, $centerY, $x2, $centerY)
        }
        $linkPen.Dispose()
    }

    $sf = New-Object System.Drawing.StringFormat
    $sf.Alignment     = [System.Drawing.StringAlignment]::Center
    $sf.LineAlignment = [System.Drawing.StringAlignment]::Near

    # Draw each device icon + status halo + label
    for ($i = 0; $i -lt $count; $i++) {
        $key       = $script:DiagramNodeOrder[$i]
        $state     = $nodeStates[$i]
        $col       = Get-DiagramStateColor -State $state
        $cx        = [int]$nodeCenters[$i]
        $cy        = $centerY
        $isHovered = ($key -eq $script:HoveredDiagramNode -and -not $script:RunState.IsRunning)

        if ($isHovered) {
            $hoverBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(230, 240, 252))
            $hoverPen   = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(165, 195, 232), 1)
            try {
                $g.FillRectangle($hoverBrush, [int]($cx - 44), 3, 88, [int]($h - 6))
                $g.DrawRectangle($hoverPen, [int]($cx - 44), 3, 88, [int]($h - 6))
            } finally {
                $hoverBrush.Dispose()
                $hoverPen.Dispose()
            }
        }

        $bgColor = switch ($state) {
            "Running" { [System.Drawing.Color]::FromArgb(232, 240, 254) }
            "Passed"  { [System.Drawing.Color]::FromArgb(232, 248, 236) }
            "Warn"    { [System.Drawing.Color]::FromArgb(255, 244, 229) }
            "Failed"  { [System.Drawing.Color]::FromArgb(253, 234, 234) }
            default   { [System.Drawing.Color]::White }
        }

        $borderWidth = if ($isHovered) { 2.8 } else { 2.0 }
        $circleBrush = New-Object System.Drawing.SolidBrush($bgColor)
        $circlePen   = New-Object System.Drawing.Pen($col, $borderWidth)
        $iconPen     = New-Object System.Drawing.Pen($col, 1.7)
        $iconBrush   = New-Object System.Drawing.SolidBrush($col)
        $textBrush   = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(35, 35, 35))

        try {
            # Outer device badge circle (diameter 36)
            $g.FillEllipse($circleBrush, [int]($cx - 18), [int]($cy - 18), 36, 36)
            $g.DrawEllipse($circlePen, [int]($cx - 18), [int]($cy - 18), 36, 36)

            # Device glyph inside circle
            switch ($key) {
                "PC" {
                    # Monitor + stand
                    $g.DrawRectangle($iconPen, [int]($cx - 9), [int]($cy - 8), 18, 12)
                    $g.DrawLine($iconPen, [int]$cx, [int]($cy + 4), [int]$cx, [int]($cy + 8))
                    $g.DrawLine($iconPen, [int]($cx - 6), [int]($cy + 8), [int]($cx + 6), [int]($cy + 8))
                }
                "Gateway" {
                    # Router box + 2 antennas + status dots
                    $g.DrawRectangle($iconPen, [int]($cx - 10), [int]($cy - 1), 20, 8)
                    $g.DrawLine($iconPen, [int]($cx - 6), [int]($cy - 1), [int]($cx - 8), [int]($cy - 9))
                    $g.DrawLine($iconPen, [int]($cx + 6), [int]($cy - 1), [int]($cx + 8), [int]($cy - 9))
                    $g.FillEllipse($iconBrush, [int]($cx - 7), [int]($cy + 2), 3, 3)
                    $g.FillEllipse($iconBrush, [int]($cx - 1), [int]($cy + 2), 3, 3)
                    $g.FillEllipse($iconBrush, [int]($cx + 5), [int]($cy + 2), 3, 3)
                }
                "DNS" {
                    # Stacked server blades
                    $g.DrawRectangle($iconPen, [int]($cx - 9), [int]($cy - 9), 18, 5)
                    $g.DrawRectangle($iconPen, [int]($cx - 9), [int]($cy - 2), 18, 5)
                    $g.DrawRectangle($iconPen, [int]($cx - 9), [int]($cy + 5), 18, 5)
                    $g.FillEllipse($iconBrush, [int]($cx + 4), [int]($cy - 7), 2, 2)
                    $g.FillEllipse($iconBrush, [int]($cx + 4), [int]($cy), 2, 2)
                    $g.FillEllipse($iconBrush, [int]($cx + 4), [int]($cy + 7), 2, 2)
                }
                "ISP" {
                    # Globe / WAN ring with meridian & equator
                    $g.DrawEllipse($iconPen, [int]($cx - 9), [int]($cy - 9), 18, 18)
                    $g.DrawEllipse($iconPen, [int]($cx - 4), [int]($cy - 9), 8, 18)
                    $g.DrawLine($iconPen, [int]($cx - 9), [int]$cy, [int]($cx + 9), [int]$cy)
                }
                "Cloud" {
                    # Cloud silhouette
                    $g.DrawEllipse($iconPen, [int]($cx - 9), [int]($cy - 3), 8, 8)
                    $g.DrawEllipse($iconPen, [int]($cx - 5), [int]($cy - 8), 11, 10)
                    $g.DrawEllipse($iconPen, [int]($cx + 2), [int]($cy - 3), 8, 8)
                    $g.FillRectangle($circleBrush, [int]($cx - 6), [int]($cy - 1), 13, 6)
                    $g.DrawLine($iconPen, [int]($cx - 6), [int]($cy + 5), [int]($cx + 7), [int]($cy + 5))
                }
            }

            # Node title & live status text below badge
            $titleRect = New-Object System.Drawing.RectangleF(([float]($cx - 46)), 47.0, 92.0, 15.0)
            $subRect   = New-Object System.Drawing.RectangleF(([float]($cx - 46)), 61.0, 92.0, 15.0)
            $g.DrawString($script:DiagramNodeLabels[$key], $script:DiagramTitleFont, $textBrush, $titleRect, $sf)
            $g.DrawString((Get-DiagramStateText -State $state), $script:DiagramSubFont, $iconBrush, $subRect, $sf)
        } finally {
            $circleBrush.Dispose()
            $circlePen.Dispose()
            $iconPen.Dispose()
            $iconBrush.Dispose()
            $textBrush.Dispose()
        }
    }
    $sf.Dispose()
})
$mainPanel.Controls.Add($diagramPanel)

# Clickable website link in the lower right corner of the main panel
$creditLink = New-Object System.Windows.Forms.LinkLabel
$creditLink.Text = "jo-labs.net"
$creditLink.AutoSize = $true
$creditLink.Location = New-Object System.Drawing.Point(515, 651)
$creditLink.Anchor = "Bottom,Right"
$creditLink.Add_LinkClicked({ Open-NetDiagUrl -Url "https://jo-labs.net" })
$mainPanel.Controls.Add($creditLink)

# ToolTip configuration
$toolTip = New-Object System.Windows.Forms.ToolTip
$toolTip.AutoPopDelay = 5000
$toolTip.InitialDelay = 500
$toolTip.ReshowDelay  = 500
$toolTip.ShowAlways   = $true
$toolTip.SetToolTip($creditLink, "Visit https://jo-labs.net")
$toolTip.SetToolTip($diagramPanel, "Live network path status - click any device icon to re-test that section")

<#-----------------------------------------Unified Right-Side Live Status & Quick-Run Drawer----------------------------------------#>
# Single unified view (no separate Individual Tests tab): every test label is a clickable button
# paired with its live colored Status & Time, plus Re-Run and Pop Out buttons in the header bar.
$statusDrawerPanel = New-Object System.Windows.Forms.Panel
$statusDrawerPanel.Dock        = "Right"
$statusDrawerPanel.Width       = $script:DrawerWidth
$statusDrawerPanel.Visible     = $false
$statusDrawerPanel.BorderStyle = "FixedSingle"
$statusDrawerPanel.Padding     = New-Object System.Windows.Forms.Padding(4)

$drawerTopBar = New-Object System.Windows.Forms.Panel
$drawerTopBar.Dock    = "Top"
$drawerTopBar.Height  = 34
$drawerTopBar.Padding = New-Object System.Windows.Forms.Padding(2, 2, 2, 4)

$drawerTitleLabel = New-Object System.Windows.Forms.Label
$drawerTitleLabel.Text      = "Live Status & Quick Run"
$drawerTitleLabel.Location  = New-Object System.Drawing.Point(2, 6)
$drawerTitleLabel.Size      = New-Object System.Drawing.Size(185, 20)
$drawerTitleLabel.Font      = New-Object System.Drawing.Font("Segoe UI", 8.75, [System.Drawing.FontStyle]::Bold)
$drawerTopBar.Controls.Add($drawerTitleLabel)

$script:ReRunButton = New-Object System.Windows.Forms.Button
$script:ReRunButton.Text     = "Re-Run"
$script:ReRunButton.Size     = New-Object System.Drawing.Size(66, 26)
$script:ReRunButton.Location = New-Object System.Drawing.Point(194, 2)
$script:ReRunButton.Anchor   = "Top,Right"
$script:ReRunButton.Add_Click({ Invoke-ReRunLastTest })
$toolTip.SetToolTip($script:ReRunButton, "Re-run the last executed test or suite (All Standard Tests by default).")
$drawerTopBar.Controls.Add($script:ReRunButton)

$popOutBtn = New-Object System.Windows.Forms.Button
$popOutBtn.Text     = "Pop Out"
$popOutBtn.Size     = New-Object System.Drawing.Size(68, 26)
$popOutBtn.Location = New-Object System.Drawing.Point(264, 2)
$popOutBtn.Anchor   = "Top,Right"
$popOutBtn.Add_Click({ Show-IndividualTestsWindow })
$toolTip.SetToolTip($popOutBtn, "Opens Live Status & Individual Tests in a separate floating window beside NetDiag.")
$drawerTopBar.Controls.Add($popOutBtn)

$drawerColHeader = New-Object System.Windows.Forms.Panel
$drawerColHeader.Dock      = "Top"
$drawerColHeader.Height    = 20
$drawerColHeader.BackColor = [System.Drawing.Color]::FromArgb(236, 240, 244)

$colTestLbl = New-Object System.Windows.Forms.Label
$colTestLbl.Text     = "Test (Click to Run)"
$colTestLbl.Location = New-Object System.Drawing.Point(6, 3)
$colTestLbl.Size     = New-Object System.Drawing.Size(182, 15)
$colTestLbl.Font     = New-Object System.Drawing.Font("Segoe UI", 7.75, [System.Drawing.FontStyle]::Bold)
$drawerColHeader.Controls.Add($colTestLbl)

$colStatusLbl = New-Object System.Windows.Forms.Label
$colStatusLbl.Text      = "Status"
$colStatusLbl.Location  = New-Object System.Drawing.Point(190, 3)
$colStatusLbl.Size      = New-Object System.Drawing.Size(70, 15)
$colStatusLbl.TextAlign = "MiddleCenter"
$colStatusLbl.Font      = New-Object System.Drawing.Font("Segoe UI", 7.75, [System.Drawing.FontStyle]::Bold)
$drawerColHeader.Controls.Add($colStatusLbl)

$colTimeLbl = New-Object System.Windows.Forms.Label
$colTimeLbl.Text      = "Time"
$colTimeLbl.Location  = New-Object System.Drawing.Point(262, 3)
$colTimeLbl.Size      = New-Object System.Drawing.Size(50, 15)
$colTimeLbl.TextAlign = "MiddleRight"
$colTimeLbl.Font      = New-Object System.Drawing.Font("Segoe UI", 7.75, [System.Drawing.FontStyle]::Bold)
$drawerColHeader.Controls.Add($colTimeLbl)

$statusScrollPanel = New-Object System.Windows.Forms.FlowLayoutPanel
$statusScrollPanel.Dock          = "Fill"
$statusScrollPanel.FlowDirection = "TopDown"
$statusScrollPanel.WrapContents  = $false
$statusScrollPanel.AutoScroll    = $true
$statusScrollPanel.Padding       = New-Object System.Windows.Forms.Padding(2, 2, 2, 8)

$script:RunControls    = New-Object System.Collections.ArrayList
$script:StatusRowByKey = @{}
[void]$script:RunControls.Add($script:ReRunButton)

function Populate-LiveStatusButtons {
    param(
        [System.Windows.Forms.FlowLayoutPanel]$Container,
        [System.Collections.ArrayList]$TrackList,
        [hashtable]$StatusMap,
        [int]$RowWidth = 314
    )

    $btnWidth    = $RowWidth - 126
    $statusLeft  = $btnWidth + 4
    $timeLeft    = $statusLeft + 70
    $groups      = @("Data Link", "GateWay", "DNS", "External", "Advanced")

    foreach ($grpName in $groups) {
        $items = @($script:TestRegistry | Where-Object { $_.IncludeInIndividual -and $_.Group -eq $grpName })
        if ($items.Count -eq 0) { continue }

        $hdr = New-Object System.Windows.Forms.Label
        $hdr.Text      = if ($grpName -eq "Advanced") { "=== Advanced Tests ===" } else { "=== $grpName ===" }
        $hdr.AutoSize  = $false
        $hdr.Width     = $RowWidth
        $hdr.Height    = 19
        $hdr.Font      = New-Object System.Drawing.Font("Segoe UI", 8.25, [System.Drawing.FontStyle]::Bold)
        $hdr.ForeColor = if ($grpName -eq "Advanced") { [System.Drawing.Color]::DarkSlateBlue } else { [System.Drawing.Color]::DimGray }
        $hdr.Margin    = New-Object System.Windows.Forms.Padding(2, 6, 2, 2)
        $Container.Controls.Add($hdr)

        foreach ($entry in $items) {
            $row = New-Object System.Windows.Forms.Panel
            $row.Size   = New-Object System.Drawing.Size($RowWidth, 27)
            $row.Margin = New-Object System.Windows.Forms.Padding(0, 1, 0, 1)

            $btn = New-Object System.Windows.Forms.Button
            $btn.Location  = New-Object System.Drawing.Point(0, 0)
            $btn.Size      = New-Object System.Drawing.Size($btnWidth, 25)
            $btn.Text      = $entry.Name
            $btn.TextAlign = "MiddleLeft"
            $btn.FlatStyle = "Standard"
            $btn.Cursor    = [System.Windows.Forms.Cursors]::Hand
            $btn.Font      = New-Object System.Drawing.Font("Segoe UI", 8.25)
            $btn.Padding   = New-Object System.Windows.Forms.Padding(4, 0, 0, 0)
            $btn.Tag       = $entry
            $btn.Enabled   = (-not $script:RunState.IsRunning)
            $btn.Add_Click({
                param($sender, $e)
                Start-SingleTestRun -TestEntry $sender.Tag
            })
            $toolTip.SetToolTip($btn, "Click to run individually: $($entry.Description)")
            $row.Controls.Add($btn)
            [void]$TrackList.Add($btn)

            $lblStatus = New-Object System.Windows.Forms.Label
            $lblStatus.Location  = New-Object System.Drawing.Point($statusLeft, 0)
            $lblStatus.Size      = New-Object System.Drawing.Size(68, 25)
            $lblStatus.Text      = "Idle"
            $lblStatus.TextAlign = "MiddleCenter"
            $lblStatus.Font      = New-Object System.Drawing.Font("Segoe UI", 7.75, [System.Drawing.FontStyle]::Bold)
            $lblStatus.ForeColor = [System.Drawing.Color]::DimGray
            $row.Controls.Add($lblStatus)

            $lblTime = New-Object System.Windows.Forms.Label
            $lblTime.Location  = New-Object System.Drawing.Point($timeLeft, 0)
            $lblTime.Size      = New-Object System.Drawing.Size(50, 25)
            $lblTime.Text      = "-"
            $lblTime.TextAlign = "MiddleRight"
            $lblTime.Font      = New-Object System.Drawing.Font("Consolas", 8)
            $lblTime.ForeColor = [System.Drawing.Color]::DimGray
            $row.Controls.Add($lblTime)

            $Container.Controls.Add($row)
            $StatusMap[$entry.Command] = [PSCustomObject]@{
                Button      = $btn
                StatusLabel = $lblStatus
                TimeLabel   = $lblTime
                State       = "Idle"
            }
        }
    }
}

# Dock order inside drawer: Fill first, then Top strips in bottom-to-top order
$statusDrawerPanel.Controls.Add($statusScrollPanel)
$statusDrawerPanel.Controls.Add($drawerColHeader)
$statusDrawerPanel.Controls.Add($drawerTopBar)

function Set-StatusDrawerVisible {
    param(
        [bool]$Show,
        [bool]$FromUser = $false
    )
    if ($FromUser) {
        $script:UserClosedDrawer = (-not $Show)
    }
    if ($script:DrawerOpen -eq $Show) { return }

    $script:DrawerOpen = $Show
    if ($Show) {
        $form.MinimumSize = New-Object System.Drawing.Size(($script:BaseFormWidth + $script:DrawerWidth), $script:BaseFormHeight)
        $form.Width       = $form.Width + $script:DrawerWidth
        $statusDrawerPanel.Visible = $true
    } else {
        $statusDrawerPanel.Visible = $false
        $form.MinimumSize = New-Object System.Drawing.Size($script:BaseFormWidth, $script:BaseFormHeight)
        $form.Width       = [Math]::Max($script:BaseFormWidth, ($form.Width - $script:DrawerWidth))
    }

    if ($script:ToggleDrawerButton) {
        $script:ToggleDrawerButton.Text = if ($Show) { "<< Live Status" } else { "Live Status >>" }
    }
    if ($script:ViewStatusMenuItem) {
        $script:ViewStatusMenuItem.Checked = $Show
    }
}

function Show-IndividualTestsWindow {
    if ($script:PopOutForm -and -not $script:PopOutForm.IsDisposed) {
        $script:PopOutForm.BringToFront()
        $script:PopOutForm.Activate()
        return
    }

    $pop = New-Object System.Windows.Forms.Form
    $pop.Text            = "NetDiag v$($script:NetDiagVersion) - Live Status & Tests"
    $pop.Size            = New-Object System.Drawing.Size(365, 650)
    $pop.MinimumSize     = New-Object System.Drawing.Size(350, 440)
    $pop.StartPosition   = "Manual"
    $pop.Location        = New-Object System.Drawing.Point(($form.Location.X + $form.Width + 8), $form.Location.Y)
    $pop.FormBorderStyle = "SizableToolWindow"
    if ($script:AppIcon) { $pop.Icon = $script:AppIcon }

    $popTopBar = New-Object System.Windows.Forms.Panel
    $popTopBar.Dock    = "Top"
    $popTopBar.Height  = 34
    $popTopBar.Padding = New-Object System.Windows.Forms.Padding(6, 4, 6, 4)

    $popHeader = New-Object System.Windows.Forms.Label
    $popHeader.Text     = "Click any test to run individually:"
    $popHeader.Location = New-Object System.Drawing.Point(6, 8)
    $popHeader.Size     = New-Object System.Drawing.Size(230, 18)
    $popHeader.Font     = New-Object System.Drawing.Font("Segoe UI", 8.5, [System.Drawing.FontStyle]::Bold)
    $popTopBar.Controls.Add($popHeader)

    $popReRunBtn = New-Object System.Windows.Forms.Button
    $popReRunBtn.Text     = "Re-Run"
    $popReRunBtn.Size     = New-Object System.Drawing.Size(70, 25)
    $popReRunBtn.Location = New-Object System.Drawing.Point(268, 4)
    $popReRunBtn.Anchor   = "Top,Right"
    $popReRunBtn.Enabled  = (-not $script:RunState.IsRunning)
    $popReRunBtn.Add_Click({ Invoke-ReRunLastTest })
    $toolTip.SetToolTip($popReRunBtn, "Re-run the last executed test or suite.")
    $popTopBar.Controls.Add($popReRunBtn)

    $popFlow = New-Object System.Windows.Forms.FlowLayoutPanel
    $popFlow.Dock          = "Fill"
    $popFlow.FlowDirection = "TopDown"
    $popFlow.WrapContents  = $false
    $popFlow.AutoScroll    = $true
    $popFlow.Padding       = New-Object System.Windows.Forms.Padding(6, 2, 6, 8)

    $script:PopOutControls.Clear()
    $script:PopOutStatusRows = @{}
    [void]$script:PopOutControls.Add($popReRunBtn)
    Populate-LiveStatusButtons -Container $popFlow -TrackList $script:PopOutControls -StatusMap $script:PopOutStatusRows -RowWidth 322

    # Sync current live statuses from main drawer into newly opened pop-out window
    foreach ($cmdKey in $script:StatusRowByKey.Keys) {
        if ($script:PopOutStatusRows.ContainsKey($cmdKey)) {
            $src = $script:StatusRowByKey[$cmdKey]
            $dst = $script:PopOutStatusRows[$cmdKey]
            $dst.State                 = $src.State
            $dst.StatusLabel.Text      = $src.StatusLabel.Text
            $dst.StatusLabel.ForeColor = $src.StatusLabel.ForeColor
            $dst.TimeLabel.Text        = $src.TimeLabel.Text
            $dst.TimeLabel.ForeColor   = $src.TimeLabel.ForeColor
        }
    }

    $pop.Controls.Add($popFlow)
    $pop.Controls.Add($popTopBar)

    $pop.Add_FormClosed({
        $script:PopOutControls.Clear()
        $script:PopOutStatusRows = @{}
        $script:PopOutForm = $null
    })

    $script:PopOutForm = $pop
    $pop.Show($form)
}

function Set-TestRowState {
    param(
        [string]$Command,
        [string]$StateText,
        [string]$TimeText = "-",
        [System.Drawing.Color]$Color = [System.Drawing.Color]::Black
    )
    if ($script:StatusRowByKey.ContainsKey($Command)) {
        $row = $script:StatusRowByKey[$Command]
        $row.State                 = $StateText
        $row.StatusLabel.Text      = $StateText
        $row.StatusLabel.ForeColor = $Color
        $row.TimeLabel.Text        = $TimeText
        $row.TimeLabel.ForeColor   = $Color
    }
    if ($script:PopOutStatusRows.ContainsKey($Command)) {
        $prow = $script:PopOutStatusRows[$Command]
        $prow.State                 = $StateText
        $prow.StatusLabel.Text      = $StateText
        $prow.StatusLabel.ForeColor = $Color
        $prow.TimeLabel.Text        = $TimeText
        $prow.TimeLabel.ForeColor   = $Color
    }
}

function Reset-StatusPanelRows {
    param([string[]]$QueuedCommands = @())
    foreach ($cmdKey in $script:StatusRowByKey.Keys) {
        if ($QueuedCommands -contains $cmdKey) {
            Set-TestRowState -Command $cmdKey -StateText "Queued" -TimeText "-" -Color ([System.Drawing.Color]::SlateGray)
        }
    }
}

# Append styled & colored text to output box (UI thread only)
function Write-OutputBox {
    param(
        $Text,
        $Color = "Black",
        [bool]$Bold = $false,
        [bool]$Underline = $false
    )
    if ($null -eq $Text) { return }
    $outputBox.SelectionStart  = $outputBox.TextLength
    $outputBox.SelectionLength = 0
    try {
        $parsedColor = [System.Drawing.Color]::FromName($Color)
        if (-not $parsedColor.IsKnownColor) { $parsedColor = [System.Drawing.Color]::Black }
        $outputBox.SelectionColor = $parsedColor
    } catch {
        $outputBox.SelectionColor = [System.Drawing.Color]::Black
    }

    if ($Bold -and $Underline) {
        $outputBox.SelectionFont = $script:FontBoldUnderline
    } elseif ($Bold) {
        $outputBox.SelectionFont = $script:FontBold
    } elseif ($Underline) {
        $outputBox.SelectionFont = $script:FontUnderline
    } else {
        $outputBox.SelectionFont = $script:FontRegular
    }

    $outputBox.AppendText("$Text`r`n")
    $outputBox.SelectionColor = [System.Drawing.Color]::Black
    $outputBox.SelectionFont  = $script:FontRegular
    $outputBox.ScrollToCaret()
}

# Update progress bar and status (UI thread only)
function Update-Progress {
    param([int]$Value, [string]$StatusText)
    $clamped = [Math]::Max($progressBar.Minimum, [Math]::Min($progressBar.Maximum, $Value))
    $progressBar.Value = $clamped
    $statusLabel.Text  = "Status: $StatusText"
}

function Invoke-ReRunLastTest {
    if ($script:RunState.IsRunning) { return }
    if ($script:LastRunSpec) {
        $spec = $script:LastRunSpec
        Start-DiagnosticRun @spec
    } else {
        Start-SuiteRun
    }
}

<#-----------------------------------------Phased Async Run Orchestrator----------------------------------------#>
# Supports multi-phase execution with optional shared $Context snapshot so tests reuse local adapters,
# IP configs, default gateways, WAN IP, traceroute hops, and latency/jitter data without duplicate probes.
$script:RunState = @{
    IsRunning         = $false
    RunTitle          = ""
    Stopwatch         = $null
    ActiveJobs        = $null
    PhaseQueue        = $null
    SharedContext     = $null
    ContextJob        = $null
    TotalTasks        = 0
    CompletedTasks    = 0
    Results           = $null
    ShowSummaryDialog = $false
    CancelFlag        = $null
    CancelStopwatch   = $null
    NeedsPoolRecycle  = $false
}

$script:UiTimer = New-Object System.Windows.Forms.Timer
$script:UiTimer.Interval = 75

# Populate unified Live Status & Quick-Run drawer now that $script:RunState is initialized
Populate-LiveStatusButtons -Container $statusScrollPanel -TrackList $script:RunControls -StatusMap $script:StatusRowByKey -RowWidth 314

function Set-TestButtonsEnabled {
    param([bool]$Enabled)
    foreach ($ctrl in $script:RunControls) {
        try { $ctrl.Enabled = $Enabled } catch { }
    }
    foreach ($ctrl in $script:PopOutControls) {
        try { $ctrl.Enabled = $Enabled } catch { }
    }
    if ($script:CancelButton) {
        $script:CancelButton.Enabled = (-not $Enabled)
    }
}

function Start-TaskBatch {
    param([object[]]$TaskDefs)

    $jobs = New-Object System.Collections.ArrayList
    foreach ($def in $TaskDefs) {
        $ps = [powershell]::Create()
        $ps.RunspacePool = $script:RunspacePool
        [void]$ps.AddCommand($def.Command)
        if ($def.Parameters) {
            foreach ($k in $def.Parameters.Keys) {
                [void]$ps.AddParameter($k, $def.Parameters[$k])
            }
        }
        if ($script:RunState.SharedContext) {
            [void]$ps.AddParameter("Context", $script:RunState.SharedContext)
        }
        [void]$ps.AddParameter("CancelFlag", $script:RunState.CancelFlag)

        $jobSw  = [System.Diagnostics.Stopwatch]::StartNew()
        $handle = $ps.BeginInvoke()
        Set-TestRowState -Command $def.Command -StateText "Running..." -TimeText "0.0s" -Color ([System.Drawing.Color]::RoyalBlue)
        Update-DiagramCommandState -Command $def.Command -State "Running"

        [void]$jobs.Add([PSCustomObject]@{
            Name       = $def.Name
            Group      = $def.Group
            Command    = $def.Command
            PowerShell = $ps
            Handle     = $handle
            Stopwatch  = $jobSw
            Done       = $false
        })
    }
    $script:RunState.ActiveJobs = $jobs
}

function Start-NextQueuedPhase {
    if (-not $script:RunState.PhaseQueue -or $script:RunState.PhaseQueue.Count -eq 0) {
        return $false
    }
    $nextPhase = $script:RunState.PhaseQueue.Dequeue()
    $taskDefs  = if ($nextPhase -is [scriptblock]) {
        @(& $nextPhase $script:RunState.Results $script:RunState.SharedContext)
    } else {
        @($nextPhase)
    }
    if ($taskDefs.Count -gt 0) {
        Start-TaskBatch -TaskDefs $taskDefs
        return $true
    }
    return (Start-NextQueuedPhase)
}

function Start-DiagnosticRun {
    param(
        [string]$RunTitle,
        [object[]]$Phases,
        [string[]]$QueuedCommands = @(),
        [int]$TotalTaskCount = 0,
        [bool]$UseSharedContext = $false,
        [bool]$ShowSummaryDialog = $false,
        [string]$HeaderText = $null
    )

    if ($script:RunState.IsRunning) { return }

    if (-not $script:RunspacePool -or $script:RunState.NeedsPoolRecycle) {
        $script:RunState.NeedsPoolRecycle = $false
        Initialize-RunspacePool -MaxThreads $script:MaxThreads
    }

    # Remember this run so the right-side Re-Run button can repeat it with one click
    $script:LastRunSpec = @{
        RunTitle          = $RunTitle
        Phases            = $Phases
        QueuedCommands    = $QueuedCommands
        TotalTaskCount    = $TotalTaskCount
        UseSharedContext  = $UseSharedContext
        ShowSummaryDialog = $ShowSummaryDialog
        HeaderText        = $HeaderText
    }
    $script:LastRunLabel = $RunTitle
    if ($script:ReRunButton) {
        $toolTip.SetToolTip($script:ReRunButton, "Re-run: $RunTitle")
    }

    $effectiveTotal = if ($TotalTaskCount -gt 0) { $TotalTaskCount } else { $QueuedCommands.Count }
    if ($effectiveTotal -le 0) { $effectiveTotal = 1 }

    # Auto-pop out the Live Status drawer for multi-test runs unless user explicitly closed it
    if ($effectiveTotal -gt 1 -and -not $script:DrawerOpen -and -not $script:UserClosedDrawer) {
        Set-StatusDrawerVisible -Show $true -FromUser $false
    }

    Reset-StatusPanelRows -QueuedCommands $QueuedCommands

    if ($HeaderText) {
        Write-OutputBox $HeaderText "Black"
    }

    $queue = New-Object System.Collections.Queue
    foreach ($p in $Phases) {
        $queue.Enqueue($p)
    }

    $script:RunState.IsRunning         = $true
    $script:RunState.RunTitle          = $RunTitle
    $script:RunState.Stopwatch         = [System.Diagnostics.Stopwatch]::StartNew()
    $script:RunState.PhaseQueue        = $queue
    $script:RunState.SharedContext     = $null
    $script:RunState.ContextJob        = $null
    $script:RunState.ActiveJobs        = New-Object System.Collections.ArrayList
    $script:RunState.TotalTasks        = $effectiveTotal
    $script:RunState.CompletedTasks    = 0
    $script:RunState.Results           = New-Object System.Collections.ArrayList
    $script:RunState.ShowSummaryDialog = $ShowSummaryDialog
    $script:RunState.CancelFlag        = [hashtable]::Synchronized(@{ Cancelled = $false })
    $script:RunState.CancelStopwatch   = $null

    Set-TestButtonsEnabled -Enabled $false

    if ($UseSharedContext) {
        Update-Progress -Value 3 -StatusText "Collecting shared network snapshot for $RunTitle..."
        $ctxPs = [powershell]::Create()
        $ctxPs.RunspacePool = $script:RunspacePool
        [void]$ctxPs.AddCommand("New-NetDiagSharedContext")
        [void]$ctxPs.AddParameter("CancelFlag", $script:RunState.CancelFlag)
        $script:RunState.ContextJob = [PSCustomObject]@{
            PowerShell = $ctxPs
            Handle     = $ctxPs.BeginInvoke()
        }
    } else {
        Update-Progress -Value 5 -StatusText "Running $RunTitle (0 of $effectiveTotal complete)..."
        [void](Start-NextQueuedPhase)
    }

    $script:UiTimer.Start()
}

function Invoke-OrphanedTaskCleanup {
    param(
        [switch]$WasCancelled,
        [switch]$OnExit
    )

    $cleanedJobs = 0
    $forcedAbort = $false

    # 1. Clear any remaining queued phases
    if ($script:RunState.PhaseQueue) {
        try { $script:RunState.PhaseQueue.Clear() } catch { }
    }

    # 2. Stop & dispose any lingering shared-context snapshot pipeline
    if ($script:RunState.ContextJob) {
        $cj = $script:RunState.ContextJob
        $script:RunState.ContextJob = $null
        $cleanedJobs++
        try {
            if ($cj.Handle -and -not $cj.Handle.IsCompleted) {
                $forcedAbort = $true
                $cj.PowerShell.BeginStop($null, $null) | Out-Null
            } else {
                $cj.PowerShell.Dispose()
            }
        } catch { }
    }

    # 3. Stop & dispose any lingering worker PowerShell pipelines
    if ($script:RunState.ActiveJobs) {
        foreach ($job in @($script:RunState.ActiveJobs)) {
            if ($job -and $job.PowerShell) {
                if (-not $job.Done -or ($job.Handle -and -not $job.Handle.IsCompleted)) {
                    $cleanedJobs++
                    $forcedAbort = $true
                    try { $job.PowerShell.BeginStop($null, $null) | Out-Null } catch { }
                } else {
                    try { $job.PowerShell.Dispose() } catch { }
                }
                $job.Done = $true
                try { if ($job.Stopwatch) { $job.Stopwatch.Stop() } } catch { }
            }
        }
        try { $script:RunState.ActiveJobs.Clear() } catch { }
    }

    # Release shared context reference
    $script:RunState.SharedContext   = $null
    $script:RunState.CancelStopwatch = $null

    # If any background pipeline had to be force-abandoned, close the old pool asynchronously
    # and mark for clean re-initialization on the next run so no stuck worker thread lingers
    if ($forcedAbort -and -not $OnExit) {
        $script:RunState.NeedsPoolRecycle = $true
        Close-RunspacePool -Async
    }

    # 4. Sweep Live Status rows & live network diagram so nothing stays stuck in Running/Queued/Cancelling
    if (-not $OnExit) {
        $fallbackLabel = if ($WasCancelled) { "Cancelled" } else { "Idle" }
        $fallbackColor = if ($WasCancelled) { [System.Drawing.Color]::DarkOrange } else { [System.Drawing.Color]::DimGray }
        foreach ($cmdKey in $script:StatusRowByKey.Keys) {
            $curState = $script:StatusRowByKey[$cmdKey].State
            if ($curState -eq "Queued" -or $curState -eq "Cancelling" -or $curState -eq "Running...") {
                Set-TestRowState -Command $cmdKey -StateText $fallbackLabel -TimeText "-" -Color $fallbackColor
                Update-DiagramCommandState -Command $cmdKey -State "Idle"
            }
        }
        # Also clear any Running diagram nodes whose commands aren't in StatusRowByKey (e.g. Beta tests)
        foreach ($nodeKey in $script:DiagramNodeOrder) {
            $map = $script:DiagramNodeCmdStates[$nodeKey]
            foreach ($ck in @($map.Keys)) {
                if ($map[$ck] -eq "Running") {
                    $map.Remove($ck)
                }
            }
        }
        if ($diagramPanel) { $diagramPanel.Invalidate() }
    }

    # 5. Clean up any orphaned NetDiagLLDP_* ETW packet capture sessions or temp .etl files (Admin only)
    if ($script:IsRunningAsAdmin) {
        try {
            if (Get-Command -Name "Get-NetEventSession" -ErrorAction SilentlyContinue) {
                $orphanedSessions = @(Get-NetEventSession -Name "NetDiagLLDP_*" -ErrorAction SilentlyContinue)
                foreach ($os in $orphanedSessions) {
                    try { Stop-NetEventSession -Name $os.Name -ErrorAction SilentlyContinue | Out-Null } catch { }
                    try { Remove-NetEventSession -Name $os.Name -ErrorAction SilentlyContinue | Out-Null } catch { }
                }
            }
        } catch { }
        try {
            Get-ChildItem -Path $env:TEMP -Filter "NetDiagLLDP_*.etl" -ErrorAction SilentlyContinue |
                Remove-Item -Force -ErrorAction SilentlyContinue
        } catch { }
    }

    return $cleanedJobs
}

function Stop-DiagnosticRun {
    if (-not $script:RunState.IsRunning) { return }

    if ($script:RunState.CancelFlag) {
        $script:RunState.CancelFlag.Cancelled = $true
    }
    if (-not $script:RunState.CancelStopwatch) {
        $script:RunState.CancelStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    }
    if ($script:RunState.PhaseQueue) {
        $script:RunState.PhaseQueue.Clear()
    }
    if ($script:RunState.ContextJob) {
        try { $script:RunState.ContextJob.PowerShell.BeginStop($null, $null) | Out-Null } catch { }
    }
    if ($script:RunState.ActiveJobs) {
        foreach ($job in $script:RunState.ActiveJobs) {
            if (-not $job.Done) {
                try { $job.PowerShell.BeginStop($null, $null) | Out-Null } catch { }
                Set-TestRowState -Command $job.Command -StateText "Cancelling" -TimeText ("{0:0.0}s" -f $job.Stopwatch.Elapsed.TotalSeconds) -Color ([System.Drawing.Color]::DarkOrange)
            }
        }
    }
    Update-Progress -Value $progressBar.Value -StatusText "Cancelling $($script:RunState.RunTitle)..."
}

function Complete-DiagnosticRun {
    $script:UiTimer.Stop()
    if ($script:RunState.Stopwatch) { $script:RunState.Stopwatch.Stop() }
    $elapsedSec   = if ($script:RunState.Stopwatch) { [Math]::Round($script:RunState.Stopwatch.Elapsed.TotalSeconds, 2) } else { 0 }
    $wasCancelled = ($script:RunState.CancelFlag -and $script:RunState.CancelFlag.Cancelled)

    $script:RunState.IsRunning = $false
    Set-TestButtonsEnabled -Enabled $true

    # Guaranteed end-of-run cleanup task: verify zero orphaned pipelines, UI states, or capture sessions remain
    $cleanedCount = Invoke-OrphanedTaskCleanup -WasCancelled:$wasCancelled

    if ($wasCancelled) {
        $cleanNote = if ($cleanedCount -gt 0) { " (cleaned up $cleanedCount orphaned task(s))" } else { "" }
        Write-OutputBox "`r`n=== $($script:RunState.RunTitle) Cancelled (${elapsedSec}s)$cleanNote ===`r`n" "DarkOrange"
        Update-Progress -Value 0 -StatusText "Cancelled (Threads: $($script:MaxThreads))"
        return
    }

    if ($script:RunState.ShowSummaryDialog) {
        $summary    = "`r`n=== Test Summary (Completed in ${elapsedSec}s) ===`r`n"
        $groupOrder = @("Data Link", "GateWay", "DNS", "External", "Advanced")
        foreach ($grp in $groupOrder) {
            $grpResults = @($script:RunState.Results | Where-Object { $_.Group -eq $grp })
            if ($grpResults.Count -gt 0) {
                $summary += "[$grp]`r`n"
                foreach ($r in $grpResults) {
                    $hasWarn = ($r.PSObject.Properties["HasWarning"] -and [bool]$r.HasWarning)
                    $status  = if ($r.Skipped) { "SKIPPED" } elseif (-not $r.Passed) { "FAILED" } elseif ($hasWarn) { "WARN" } else { "PASSED" }
                    $dur     = [Math]::Round($r.DurationMs / 1000.0, 2)
                    $summary += "  - $($r.Name): $status (${dur}s)`r`n"
                }
            }
        }
        Write-OutputBox $summary "Black"
        Update-Progress -Value 100 -StatusText "$($script:RunState.RunTitle) Complete in ${elapsedSec}s (Threads: $($script:MaxThreads))"
        [System.Windows.Forms.MessageBox]::Show($summary.Trim(), "Test Results (${elapsedSec}s)")
    } else {
        Update-Progress -Value 100 -StatusText "$($script:RunState.RunTitle) Complete in ${elapsedSec}s (Threads: $($script:MaxThreads))"
    }

    # For Beta network discovery tests, show an interactive table with clickable Web UI links and per-device "+ Add to CSV" buttons
    $discResults = @($script:RunState.Results | Where-Object {
        $_ -and ($_.Name -eq "LAN Switch Discovery" -or $_.Name -eq "Switch Discovery (LLDP/CDP)") -and $_.Data -and @($_.Data).Count -gt 0
    })
    if ($discResults.Count -gt 0) {
        $allDiscDevices = New-Object System.Collections.ArrayList
        foreach ($dr in $discResults) {
            foreach ($item in @(ConvertTo-DiscoveredDeviceList -TestName $dr.Name -RawData $dr.Data)) {
                [void]$allDiscDevices.Add($item)
            }
        }
        if ($allDiscDevices.Count -gt 0) {
            $dlgTitle = if ($discResults.Count -eq 1) { $discResults[0].Name } else { "Discovered Network Devices" }
            Show-DiscoveredDevicesDialog -Title $dlgTitle -Devices $allDiscDevices.ToArray()
        }
    }
}

$script:UiTimer.Add_Tick({
    if (-not $script:RunState.IsRunning) {
        $script:UiTimer.Stop()
        return
    }

    # Cancel safety watchdog: if a cancelled socket/task hasn't stopped within 4s, force-clean it so UI never hangs
    if ($script:RunState.CancelFlag -and $script:RunState.CancelFlag.Cancelled -and
        $script:RunState.CancelStopwatch -and $script:RunState.CancelStopwatch.Elapsed.TotalSeconds -ge 4.0) {
        Complete-DiagnosticRun
        return
    }

    # Phase 0: wait for shared context snapshot before launching Phase 1
    if ($script:RunState.ContextJob) {
        if (-not $script:RunState.ContextJob.Handle.IsCompleted) {
            return
        }
        $cj = $script:RunState.ContextJob
        $script:RunState.ContextJob = $null
        try {
            $ctxOut = $cj.PowerShell.EndInvoke($cj.Handle)
            if ($ctxOut -and $ctxOut.Count -gt 0) {
                $script:RunState.SharedContext = $ctxOut[-1]
            }
        } catch {
            $script:RunState.SharedContext = $null
        } finally {
            try { $cj.PowerShell.Dispose() } catch { }
        }

        if ($script:RunState.CancelFlag -and $script:RunState.CancelFlag.Cancelled) {
            Complete-DiagnosticRun
            return
        }

        Update-Progress -Value 5 -StatusText "Running $($script:RunState.RunTitle) (0 of $($script:RunState.TotalTasks) complete)..."
        if (-not (Start-NextQueuedPhase)) {
            Complete-DiagnosticRun
        }
        return
    }

    $allDone = $true
    foreach ($job in $script:RunState.ActiveJobs) {
        if ($job.Done) { continue }

        if ($job.Handle.IsCompleted) {
            $job.Done = $true
            $job.Stopwatch.Stop()
            $taskResult = $null
            try {
                $output = $job.PowerShell.EndInvoke($job.Handle)
                if ($output -and $output.Count -gt 0) {
                    $taskResult = $output[-1]
                } elseif ($job.PowerShell.HadErrors -and $job.PowerShell.Streams.Error.Count -gt 0) {
                    $errText = ($job.PowerShell.Streams.Error | ForEach-Object { $_.ToString() }) -join "`r`n"
                    $taskResult = [PSCustomObject]@{
                        Name       = $job.Name
                        Group      = $job.Group
                        Passed     = $false
                        HasWarning = $false
                        Skipped    = $false
                        DurationMs = [int]$job.Stopwatch.ElapsedMilliseconds
                        Lines      = @(@{ Text = "$($job.Name): ERROR`r`n$errText"; Color = "Red" })
                    }
                }
            } catch {
                if (-not ($script:RunState.CancelFlag -and $script:RunState.CancelFlag.Cancelled)) {
                    $taskResult = [PSCustomObject]@{
                        Name       = $job.Name
                        Group      = $job.Group
                        Passed     = $false
                        HasWarning = $false
                        Skipped    = $false
                        DurationMs = [int]$job.Stopwatch.ElapsedMilliseconds
                        Lines      = @(@{ Text = "$($job.Name): ERROR`r`n$($_.Exception.Message)"; Color = "Red" })
                    }
                }
            } finally {
                try { $job.PowerShell.Dispose() } catch { }
            }

            if ($taskResult) {
                foreach ($line in $taskResult.Lines) {
                    $isBold  = $false
                    $isUnder = $false
                    if ($line -is [hashtable]) {
                        if ($line.ContainsKey("Bold"))      { $isBold  = [bool]$line["Bold"] }
                        if ($line.ContainsKey("Underline")) { $isUnder = [bool]$line["Underline"] }
                    } elseif ($line.PSObject) {
                        if ($line.PSObject.Properties["Bold"])      { $isBold  = [bool]$line.Bold }
                        if ($line.PSObject.Properties["Underline"]) { $isUnder = [bool]$line.Underline }
                    }
                    Write-OutputBox -Text $line.Text -Color $line.Color -Bold $isBold -Underline $isUnder
                }
                Write-OutputBox "" "Black"
                [void]$script:RunState.Results.Add($taskResult)

                $hasWarn  = ($taskResult.PSObject.Properties["HasWarning"] -and [bool]$taskResult.HasWarning)
                $durLabel = ("{0:0.00}s" -f ($taskResult.DurationMs / 1000.0))
                if ($taskResult.Skipped) {
                    Set-TestRowState -Command $job.Command -StateText "SKIPPED" -TimeText $durLabel -Color ([System.Drawing.Color]::DimGray)
                    Update-DiagramCommandState -Command $job.Command -State "Idle"
                } elseif (-not $taskResult.Passed) {
                    Set-TestRowState -Command $job.Command -StateText "FAILED" -TimeText $durLabel -Color ([System.Drawing.Color]::Firebrick)
                    Update-DiagramCommandState -Command $job.Command -State "Failed"
                } elseif ($hasWarn) {
                    Set-TestRowState -Command $job.Command -StateText "WARN" -TimeText $durLabel -Color ([System.Drawing.Color]::DarkOrange)
                    Update-DiagramCommandState -Command $job.Command -State "Warn"
                } else {
                    Set-TestRowState -Command $job.Command -StateText "PASSED" -TimeText $durLabel -Color ([System.Drawing.Color]::ForestGreen)
                    Update-DiagramCommandState -Command $job.Command -State "Passed"
                }
            } elseif ($script:RunState.CancelFlag -and $script:RunState.CancelFlag.Cancelled) {
                Set-TestRowState -Command $job.Command -StateText "Cancelled" -TimeText ("{0:0.0}s" -f $job.Stopwatch.Elapsed.TotalSeconds) -Color ([System.Drawing.Color]::DarkOrange)
                Update-DiagramCommandState -Command $job.Command -State "Idle"
            }

            $script:RunState.CompletedTasks++
            $pct = if ($script:RunState.TotalTasks -gt 0) {
                [int][Math]::Round(($script:RunState.CompletedTasks / $script:RunState.TotalTasks) * 100)
            } else { 100 }
            $runningNow = @($script:RunState.ActiveJobs | Where-Object { -not $_.Done }).Count
            $elapsedSec = [Math]::Round($script:RunState.Stopwatch.Elapsed.TotalSeconds, 1)
            Update-Progress -Value $pct -StatusText "Running $($script:RunState.RunTitle): $($script:RunState.CompletedTasks) of $($script:RunState.TotalTasks) complete ($runningNow active, ${elapsedSec}s)..."
        } else {
            $allDone = $false
            if (-not ($script:RunState.CancelFlag -and $script:RunState.CancelFlag.Cancelled)) {
                Set-TestRowState -Command $job.Command -StateText "Running..." -TimeText ("{0:0.0}s" -f $job.Stopwatch.Elapsed.TotalSeconds) -Color ([System.Drawing.Color]::RoyalBlue)
            }
        }
    }

    if ($allDone) {
        if (-not ($script:RunState.CancelFlag -and $script:RunState.CancelFlag.Cancelled)) {
            if (Start-NextQueuedPhase) {
                return
            }
        }
        Complete-DiagnosticRun
    }
})

<#-----------------------------------------Test Group Launchers----------------------------------------#>
function Start-SingleTestRun {
    param([PSCustomObject]$TestEntry)
    if ($TestEntry.Command -eq "Invoke-SiteTargetsTest") {
        $sc = Get-NetDiagSiteConfig
        if (-not $sc.Exists -or $sc.CustomTargets.Count -eq 0) {
            Show-SiteConfigForm
            return
        }
    }
    $task = @{ Name = $TestEntry.Name; Group = $TestEntry.Group; Command = $TestEntry.Command }
    Start-DiagnosticRun `
        -RunTitle $TestEntry.Name `
        -Phases @(,@($task)) `
        -QueuedCommands @($TestEntry.Command) `
        -TotalTaskCount 1 `
        -UseSharedContext $false
}

function Start-PhysicalLinkRun {
    $tasks = @(
        @{ Name = "Data Link";          Group = "Data Link"; Command = "Invoke-PhysicalLinkTest" },
        @{ Name = "DHCP & IP Health";   Group = "Data Link"; Command = "Invoke-DHCPAndIPHealthTest" },
        @{ Name = "Network Event Logs"; Group = "Data Link"; Command = "Invoke-NetworkEventLogsTest" }
    )
    Start-DiagnosticRun `
        -RunTitle "Data Link, DHCP & Event Log Tests" `
        -HeaderText "=== Running Data Link, DHCP & Network Event Log Tests (Parallel) ===" `
        -Phases @(,$tasks) `
        -QueuedCommands @($tasks | ForEach-Object { $_.Command }) `
        -TotalTaskCount $tasks.Count `
        -UseSharedContext $true
}

function Start-DNSRun {
    $tasks = @(
        @{ Name = "DNS Servers per Interface"; Group = "DNS"; Command = "Invoke-DNSServersPerInterfaceTest" },
        @{ Name = "Local DNS";                 Group = "DNS"; Command = "Invoke-LocalDNSTest" },
        @{ Name = "Public DNS";                Group = "DNS"; Command = "Invoke-PublicDNSTest" }
    )
    Start-DiagnosticRun `
        -RunTitle "DNS Tests" `
        -HeaderText "=== Running DNS Tests (Parallel) ===" `
        -Phases @(,$tasks) `
        -QueuedCommands @($tasks | ForEach-Object { $_.Command }) `
        -TotalTaskCount $tasks.Count `
        -UseSharedContext $true
}

function Start-GateWayRun {
    $p1 = @(@{ Name = "Data Link"; Group = "Data Link"; Command = "Invoke-PhysicalLinkTest" })
    $p2 = @(
        @{ Name = "Local Gateway Ping";    Group = "GateWay"; Command = "Invoke-LocalGatewayPingTest" },
        @{ Name = "ISP Gateway Ping";      Group = "GateWay"; Command = "Invoke-ISPGatewayPingTest" },
        @{ Name = "Latency & Jitter";      Group = "GateWay"; Command = "Invoke-LatencyJitterTest" },
        @{ Name = "Traceroute / PathPing"; Group = "GateWay"; Command = "Invoke-TraceRouteTest" }
    )
    $allCmds = @($p1 + $p2 | ForEach-Object { $_.Command })
    Start-DiagnosticRun `
        -RunTitle "Gateway & Routing Tests" `
        -HeaderText "=== Running Gateway & Routing Tests (Phased Parallel) ===" `
        -Phases @($p1, $p2) `
        -QueuedCommands $allCmds `
        -TotalTaskCount $allCmds.Count `
        -UseSharedContext $true
}

function Start-ExternalRun {
    $tasks = @(
        @{ Name = "External Ping";         Group = "External"; Command = "Invoke-ExternalPingTest" },
        @{ Name = "Port Connectivity";     Group = "External"; Command = "Invoke-PortConnectivityTest" },
        @{ Name = "HTTP & Captive Portal"; Group = "External"; Command = "Invoke-HTTPAndCaptivePortalTest" },
        @{ Name = "Cloud Services";        Group = "External"; Command = "Invoke-CloudServicesTest" }
    )
    Start-DiagnosticRun `
        -RunTitle "External Tests" `
        -HeaderText "=== Running External Tests (Parallel) ===" `
        -Phases @(,$tasks) `
        -QueuedCommands @($tasks | ForEach-Object { $_.Command }) `
        -TotalTaskCount $tasks.Count `
        -UseSharedContext $true
}

function Start-DiagramNodeRun {
    param([string]$NodeKey)
    switch ($NodeKey) {
        "PC" {
            Start-PhysicalLinkRun
        }
        "Gateway" {
            $tasks = @(
                @{ Name = "Local Gateway Ping"; Group = "GateWay"; Command = "Invoke-LocalGatewayPingTest" },
                @{ Name = "Latency & Jitter";   Group = "GateWay"; Command = "Invoke-LatencyJitterTest" }
            )
            Start-DiagnosticRun `
                -RunTitle "Local Gateway Tests" `
                -HeaderText "=== Re-Testing Gateway Section (Parallel) ===" `
                -Phases @(,$tasks) `
                -QueuedCommands @($tasks | ForEach-Object { $_.Command }) `
                -TotalTaskCount $tasks.Count `
                -UseSharedContext $true
        }
        "DNS" {
            Start-DNSRun
        }
        "ISP" {
            $p1 = @(
                @{ Name = "ISP Gateway Ping";      Group = "GateWay";  Command = "Invoke-ISPGatewayPingTest" },
                @{ Name = "Traceroute / PathPing"; Group = "GateWay";  Command = "Invoke-TraceRouteTest" },
                @{ Name = "DNS Hijacking Check";   Group = "External"; Command = "Invoke-DNSHijackingTest" }
            )
            $p2 = @(
                @{ Name = "CGNAT Detection";       Group = "External"; Command = "Invoke-CGNATTest" }
            )
            $allCmds = @($p1 + $p2 | ForEach-Object { $_.Command })
            Start-DiagnosticRun `
                -RunTitle "ISP / WAN Tests" `
                -HeaderText "=== Re-Testing ISP / WAN Section (ISP Gateway, PathPing, DNS Hijacking & CGNAT) ===" `
                -Phases @($p1, $p2) `
                -QueuedCommands $allCmds `
                -TotalTaskCount $allCmds.Count `
                -UseSharedContext $true
        }
        "Cloud" {
            Start-ExternalRun
        }
    }
}

function Start-SuiteRun {
    param([switch]$IncludeAdvanced)

    $selected = if ($IncludeAdvanced) {
        @($script:TestRegistry | Where-Object { $_.IncludeInAdvancedSuite })
    } else {
        @($script:TestRegistry | Where-Object { $_.IncludeInRunAll })
    }

    $phases = New-Object System.Collections.ArrayList
    foreach ($phaseNum in @(1, 2, 3)) {
        $pEntries = @($selected | Where-Object { $_.Phase -eq $phaseNum })
        if ($pEntries.Count -gt 0) {
            $pDefs = @($pEntries | ForEach-Object { @{ Name = $_.Name; Group = $_.Group; Command = $_.Command } })
            [void]$phases.Add($pDefs)
        }
    }

    $allCmds = @($selected | ForEach-Object { $_.Command })
    $title   = if ($IncludeAdvanced) { "All + Advanced Tests" } else { "All Standard Tests" }
    $header  = if ($IncludeAdvanced) {
        "=== Running All + Advanced Tests (3-Phase Multi-Threaded) ===`r`n"
    } else {
        "=== Running All Standard Tests (Phased Multi-Threaded) ===`r`n"
    }

    Start-DiagnosticRun `
        -RunTitle $title `
        -HeaderText $header `
        -Phases $phases.ToArray() `
        -QueuedCommands $allCmds `
        -TotalTaskCount $allCmds.Count `
        -UseSharedContext $true `
        -ShowSummaryDialog $true
}

<#-----------------------------------------Interactive Tool Dialogs (Issues #5, #7)----------------------------------------#>
function Show-CustomPingForm {
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text            = "Custom Ping & Connection Test"
    $dlg.Size            = New-Object System.Drawing.Size(440, 230)
    $dlg.FormBorderStyle = "FixedDialog"
    $dlg.MaximizeBox     = $false
    $dlg.MinimizeBox     = $false
    $dlg.StartPosition   = "CenterParent"

    $lblHost = New-Object System.Windows.Forms.Label
    $lblHost.Text     = "Target Host or IP:"
    $lblHost.Location = New-Object System.Drawing.Point(15, 18)
    $lblHost.AutoSize = $true
    $dlg.Controls.Add($lblHost)

    $txtHost = New-Object System.Windows.Forms.TextBox
    $txtHost.Location = New-Object System.Drawing.Point(145, 15)
    $txtHost.Size     = New-Object System.Drawing.Size(265, 22)
    $txtHost.Text     = "1.1.1.1"
    $dlg.Controls.Add($txtHost)

    $lblCount = New-Object System.Windows.Forms.Label
    $lblCount.Text     = "Ping Count:"
    $lblCount.Location = New-Object System.Drawing.Point(15, 52)
    $lblCount.AutoSize = $true
    $dlg.Controls.Add($lblCount)

    $numCount = New-Object System.Windows.Forms.NumericUpDown
    $numCount.Location = New-Object System.Drawing.Point(145, 49)
    $numCount.Size     = New-Object System.Drawing.Size(75, 22)
    $numCount.Minimum  = 1
    $numCount.Maximum  = 50
    $numCount.Value    = 4
    $dlg.Controls.Add($numCount)

    $lblPort = New-Object System.Windows.Forms.Label
    $lblPort.Text     = "Optional TCP Port:"
    $lblPort.Location = New-Object System.Drawing.Point(15, 86)
    $lblPort.AutoSize = $true
    $dlg.Controls.Add($lblPort)

    $txtPort = New-Object System.Windows.Forms.TextBox
    $txtPort.Location = New-Object System.Drawing.Point(145, 83)
    $txtPort.Size     = New-Object System.Drawing.Size(75, 22)
    $dlg.Controls.Add($txtPort)

    $chkTrace = New-Object System.Windows.Forms.CheckBox
    $chkTrace.Text     = "Also run parallel PathPing / traceroute to target"
    $chkTrace.Location = New-Object System.Drawing.Point(145, 114)
    $chkTrace.AutoSize = $true
    $dlg.Controls.Add($chkTrace)

    $btnRun = New-Object System.Windows.Forms.Button
    $btnRun.Text         = "Run Test"
    $btnRun.Location     = New-Object System.Drawing.Point(245, 150)
    $btnRun.Size         = New-Object System.Drawing.Size(80, 28)
    $btnRun.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $dlg.AcceptButton    = $btnRun
    $dlg.Controls.Add($btnRun)

    $btnCancel = New-Object System.Windows.Forms.Button
    $btnCancel.Text         = "Cancel"
    $btnCancel.Location     = New-Object System.Drawing.Point(330, 150)
    $btnCancel.Size         = New-Object System.Drawing.Size(80, 28)
    $btnCancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dlg.CancelButton       = $btnCancel
    $dlg.Controls.Add($btnCancel)

    if ($dlg.ShowDialog($form) -ne [System.Windows.Forms.DialogResult]::OK) {
        $dlg.Dispose()
        return
    }

    $targetHost = $txtHost.Text.Trim()
    $pingCount  = [int]$numCount.Value
    $portText   = $txtPort.Text.Trim()
    $doTrace    = [bool]$chkTrace.Checked
    $dlg.Dispose()

    if ([string]::IsNullOrWhiteSpace($targetHost)) {
        [System.Windows.Forms.MessageBox]::Show("Please enter a hostname or IP address.", "Custom Ping Test")
        return
    }

    $parsedPort = 0
    if ($portText -and (-not [int]::TryParse($portText, [ref]$parsedPort) -or $parsedPort -lt 1 -or $parsedPort -gt 65535)) {
        [System.Windows.Forms.MessageBox]::Show("Port must be a number between 1 and 65535.", "Custom Ping Test")
        return
    }

    $tasks = New-Object System.Collections.ArrayList
    [void]$tasks.Add(@{
        Name       = "Custom Ping ($targetHost)"
        Group      = "GateWay"
        Command    = "Invoke-LatencyJitterTest"
        Parameters = @{ WanTarget = $targetHost; Samples = $pingCount; IntervalMs = 150 }
    })
    if ($parsedPort -gt 0) {
        [void]$tasks.Add(@{
            Name       = "Custom Port ($targetHost`:$parsedPort)"
            Group      = "Advanced"
            Command    = "Invoke-ExternalPortScanTest"
            Parameters = @{ Target = $targetHost; Ports = @($parsedPort); TimeoutMs = 3000 }
        })
    }
    if ($doTrace) {
        [void]$tasks.Add(@{
            Name       = "PathPing ($targetHost)"
            Group      = "GateWay"
            Command    = "Invoke-TraceRouteTest"
            Parameters = @{ Target = $targetHost }
        })
    }

    $tArr = $tasks.ToArray()
    Start-DiagnosticRun `
        -RunTitle "Custom Test ($targetHost)" `
        -HeaderText "=== Custom Connection Test: $targetHost ===" `
        -Phases @(,$tArr) `
        -QueuedCommands @($tArr | ForEach-Object { $_.Command }) `
        -TotalTaskCount $tArr.Count `
        -UseSharedContext $false
}

function Show-ExternalPortScanForm {
    $siteCfg      = Get-NetDiagSiteConfig
    $defaultPorts = ($siteCfg.ExternalScanPorts -join ", ")

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text            = "External Port Scanner"
    $dlg.Size            = New-Object System.Drawing.Size(460, 210)
    $dlg.FormBorderStyle = "FixedDialog"
    $dlg.MaximizeBox     = $false
    $dlg.MinimizeBox     = $false
    $dlg.StartPosition   = "CenterParent"

    $lblTarget = New-Object System.Windows.Forms.Label
    $lblTarget.Text     = "Target Host/IP (blank = WAN IP):"
    $lblTarget.Location = New-Object System.Drawing.Point(15, 18)
    $lblTarget.AutoSize = $true
    $dlg.Controls.Add($lblTarget)

    $txtTarget = New-Object System.Windows.Forms.TextBox
    $txtTarget.Location = New-Object System.Drawing.Point(15, 38)
    $txtTarget.Size     = New-Object System.Drawing.Size(415, 22)
    $dlg.Controls.Add($txtTarget)

    $lblPorts = New-Object System.Windows.Forms.Label
    $lblPorts.Text     = "TCP Ports (comma-separated):"
    $lblPorts.Location = New-Object System.Drawing.Point(15, 70)
    $lblPorts.AutoSize = $true
    $dlg.Controls.Add($lblPorts)

    $txtPorts = New-Object System.Windows.Forms.TextBox
    $txtPorts.Location = New-Object System.Drawing.Point(15, 90)
    $txtPorts.Size     = New-Object System.Drawing.Size(415, 22)
    $txtPorts.Text     = $defaultPorts
    $dlg.Controls.Add($txtPorts)

    $btnScan = New-Object System.Windows.Forms.Button
    $btnScan.Text         = "Scan Ports"
    $btnScan.Location     = New-Object System.Drawing.Point(255, 130)
    $btnScan.Size         = New-Object System.Drawing.Size(85, 28)
    $btnScan.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $dlg.AcceptButton     = $btnScan
    $dlg.Controls.Add($btnScan)

    $btnCancel = New-Object System.Windows.Forms.Button
    $btnCancel.Text         = "Cancel"
    $btnCancel.Location     = New-Object System.Drawing.Point(345, 130)
    $btnCancel.Size         = New-Object System.Drawing.Size(85, 28)
    $btnCancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dlg.CancelButton       = $btnCancel
    $dlg.Controls.Add($btnCancel)

    if ($dlg.ShowDialog($form) -ne [System.Windows.Forms.DialogResult]::OK) {
        $dlg.Dispose()
        return
    }

    $scanHost = $txtTarget.Text.Trim()
    $portsRaw = $txtPorts.Text.Trim()
    $dlg.Dispose()

    $portList = New-Object System.Collections.ArrayList
    foreach ($tok in ($portsRaw -split '[,\s]+')) {
        $p = 0
        if ([int]::TryParse($tok.Trim(), [ref]$p) -and $p -ge 1 -and $p -le 65535) {
            [void]$portList.Add($p)
        }
    }
    if ($portList.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show("Please enter at least one valid TCP port (1-65535).", "External Port Scanner")
        return
    }

    $params = @{ Ports = @($portList) }
    if (-not [string]::IsNullOrWhiteSpace($scanHost)) {
        $params["Target"] = $scanHost
    }

    $label = if ($scanHost) { $scanHost } else { "Auto WAN IP" }
    $task  = @{ Name = "External Port Scan"; Group = "Advanced"; Command = "Invoke-ExternalPortScanTest"; Parameters = $params }
    Start-DiagnosticRun `
        -RunTitle "External Port Scan ($label)" `
        -HeaderText "=== Running External Port Scan ($label) ===" `
        -Phases @(,@($task)) `
        -QueuedCommands @("Invoke-ExternalPortScanTest") `
        -TotalTaskCount 1 `
        -UseSharedContext $false
}

function Show-DHCPRenewStabilityDialog {
    $staticAdapters = @(Get-StaticNetworkAdapters)
    $staticText = if ($staticAdapters.Count -gt 0) {
        "Static IP adapter(s) detected and preserved (not cleared): " + (($staticAdapters | ForEach-Object { $_.Name }) -join ", ")
    } else {
        "No static IP adapters detected. Only active DHCP adapters will be tested."
    }

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text            = "DHCP Release/Renew Stability Check"
    $dlg.Size            = New-Object System.Drawing.Size(445, 235)
    $dlg.FormBorderStyle = "FixedDialog"
    $dlg.MaximizeBox     = $false
    $dlg.MinimizeBox     = $false
    $dlg.StartPosition   = "CenterParent"

    $lblDesc = New-Object System.Windows.Forms.Label
    $lblDesc.Text     = "Releases and renews DHCP leases on active DHCP adapters to detect rogue or inconsistent DHCP servers. Network connections will briefly interrupt during each cycle."
    $lblDesc.Location = New-Object System.Drawing.Point(15, 14)
    $lblDesc.Size     = New-Object System.Drawing.Size(400, 48)
    $dlg.Controls.Add($lblDesc)

    $lblStatic = New-Object System.Windows.Forms.Label
    $lblStatic.Text      = $staticText
    $lblStatic.Location  = New-Object System.Drawing.Point(15, 66)
    $lblStatic.Size      = New-Object System.Drawing.Size(400, 34)
    $lblStatic.ForeColor = if ($staticAdapters.Count -gt 0) { [System.Drawing.Color]::DarkOrange } else { [System.Drawing.Color]::DimGray }
    $dlg.Controls.Add($lblStatic)

    $lblCycles = New-Object System.Windows.Forms.Label
    $lblCycles.Text     = "Number of Release/Renew Cycles (1-10):"
    $lblCycles.Location = New-Object System.Drawing.Point(15, 114)
    $lblCycles.AutoSize = $true
    $dlg.Controls.Add($lblCycles)

    $numCycles = New-Object System.Windows.Forms.NumericUpDown
    $numCycles.Location = New-Object System.Drawing.Point(255, 111)
    $numCycles.Size     = New-Object System.Drawing.Size(70, 22)
    $numCycles.Minimum  = 1
    $numCycles.Maximum  = 10
    $numCycles.Value    = 2
    $dlg.Controls.Add($numCycles)

    $btnRun = New-Object System.Windows.Forms.Button
    $btnRun.Text         = "Run Check"
    $btnRun.Location     = New-Object System.Drawing.Point(245, 154)
    $btnRun.Size         = New-Object System.Drawing.Size(85, 28)
    $btnRun.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $dlg.AcceptButton    = $btnRun
    $dlg.Controls.Add($btnRun)

    $btnCancel = New-Object System.Windows.Forms.Button
    $btnCancel.Text         = "Cancel"
    $btnCancel.Location     = New-Object System.Drawing.Point(335, 154)
    $btnCancel.Size         = New-Object System.Drawing.Size(80, 28)
    $btnCancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dlg.CancelButton       = $btnCancel
    $dlg.Controls.Add($btnCancel)

    if ($dlg.ShowDialog($form) -ne [System.Windows.Forms.DialogResult]::OK) {
        $dlg.Dispose()
        return
    }

    $cycles = [int]$numCycles.Value
    $dlg.Dispose()

    $task = @{
        Name       = "DHCP Renew Consistency"
        Group      = "Data Link"
        Command    = "Invoke-DHCPRenewConsistencyTest"
        Parameters = @{ Cycles = $cycles }
    }
    Start-DiagnosticRun `
        -RunTitle "DHCP Renew Consistency ($cycles cycles)" `
        -Phases @(,@($task)) `
        -QueuedCommands @("Invoke-DHCPRenewConsistencyTest") `
        -TotalTaskCount 1 `
        -UseSharedContext $false
}

function Show-SiteConfigForm {
    param([string]$ConfigPath = $null)
    $siteCfg     = Get-NetDiagSiteConfig -ConfigPath $ConfigPath
    $usingAuto   = $false
    $activeCsv   = $siteCfg.ConfigPath
    $targets     = @()

    if ($siteCfg.Exists -and $siteCfg.CustomTargets -and $siteCfg.CustomTargets.Count -gt 0) {
        $targets = @($siteCfg.CustomTargets)
    } else {
        $usingAuto = $true
    }

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text            = "Site Devices (CSV Config)"
    $dlg.Size            = New-Object System.Drawing.Size(610, 435)
    $dlg.MinimumSize     = New-Object System.Drawing.Size(560, 385)
    $dlg.FormBorderStyle = "Sizable"
    $dlg.StartPosition   = "CenterParent"
    if ($script:AppIcon) { $dlg.Icon = $script:AppIcon }

    $lblBanner = New-Object System.Windows.Forms.Label
    $lblBanner.Location  = New-Object System.Drawing.Point(14, 10)
    $lblBanner.Size      = New-Object System.Drawing.Size(566, 34)
    $lblBanner.Anchor    = "Top,Left,Right"
    if ($usingAuto) {
        $lblBanner.ForeColor = [System.Drawing.Color]::DarkSlateBlue
        $lblBanner.Text      = "Scanning local gateway, DNS, AD & DHCP services in the background..."
    } else {
        $lblBanner.ForeColor = [System.Drawing.Color]::ForestGreen
        $lblBanner.Text      = "Loaded CSV ($($targets.Count) target(s)): $activeCsv"
    }
    $dlg.Controls.Add($lblBanner)

    $lblFormat = New-Object System.Windows.Forms.Label
    $lblFormat.Text      = "CSV Columns: Name, Host, Port (use 0 for ICMP Ping Only)"
    $lblFormat.Location  = New-Object System.Drawing.Point(14, 48)
    $lblFormat.AutoSize  = $true
    $lblFormat.ForeColor = [System.Drawing.Color]::DimGray
    $dlg.Controls.Add($lblFormat)

    $grid = New-Object System.Windows.Forms.DataGridView
    $grid.Location                  = New-Object System.Drawing.Point(14, 70)
    $grid.Size                      = New-Object System.Drawing.Size(470, 265)
    $grid.Anchor                    = "Top,Bottom,Left,Right"
    $grid.AllowUserToAddRows        = $true
    $grid.AllowUserToDeleteRows     = $true
    $grid.AutoSizeColumnsMode       = "Fill"
    $grid.RowHeadersWidth           = 26
    $grid.SelectionMode             = "FullRowSelect"
    $grid.MultiSelect               = $false
    $grid.BackgroundColor           = [System.Drawing.Color]::White

    [void]$grid.Columns.Add("colName", "Device / Label")
    [void]$grid.Columns.Add("colHost", "Host or IP")
    [void]$grid.Columns.Add("colPort", "TCP Port (0=Ping)")
    $grid.Columns[0].FillWeight = 40
    $grid.Columns[1].FillWeight = 40
    $grid.Columns[2].FillWeight = 20

    foreach ($t in $targets) {
        $pVal = if ($null -ne $t.Port) { [int]$t.Port } else { 0 }
        [void]$grid.Rows.Add("$($t.Name)", "$($t.Host)", "$pVal")
    }
    $dlg.Controls.Add($grid)

    # Background discovery state (hashtable reference shared safely across closures)
    $discoverState = @{
        PowerShell = $null
        Handle     = $null
        Timer      = $null
        Cancelled  = $false
        ActiveCsv  = $activeCsv
    }

    $stopAsyncDiscovery = {
        $discoverState.Cancelled = $true
        if ($discoverState.Timer) {
            try { $discoverState.Timer.Stop() } catch { }
        }
        if ($discoverState.PowerShell) {
            $oldPs     = $discoverState.PowerShell
            $oldHandle = $discoverState.Handle
            $discoverState.PowerShell = $null
            $discoverState.Handle     = $null
            if ($oldHandle -and $oldHandle.IsCompleted) {
                try { $oldPs.Dispose() } catch { }
            } else {
                try { [void]$oldPs.BeginStop($null, $null) } catch { }
            }
        }
    }

    # Side reorder, rediscover & CSV import buttons
    $btnUp = New-Object System.Windows.Forms.Button
    $btnUp.Text     = "Move Up"
    $btnUp.Location = New-Object System.Drawing.Point(494, 70)
    $btnUp.Size     = New-Object System.Drawing.Size(86, 28)
    $btnUp.Anchor   = "Top,Right"
    $btnUp.Add_Click({
        if ($grid.CurrentRow -and -not $grid.CurrentRow.IsNewRow) {
            $idx = $grid.CurrentRow.Index
            if ($idx -gt 0) {
                $v0 = $grid.Rows[$idx].Cells[0].Value
                $v1 = $grid.Rows[$idx].Cells[1].Value
                $v2 = $grid.Rows[$idx].Cells[2].Value
                $grid.Rows.RemoveAt($idx)
                $grid.Rows.Insert(($idx - 1), [object[]]@($v0, $v1, $v2))
                $grid.ClearSelection()
                $grid.Rows[$idx - 1].Selected = $true
                $grid.CurrentCell = $grid.Rows[$idx - 1].Cells[0]
            }
        }
    })
    $dlg.Controls.Add($btnUp)

    $btnDown = New-Object System.Windows.Forms.Button
    $btnDown.Text     = "Move Down"
    $btnDown.Location = New-Object System.Drawing.Point(494, 104)
    $btnDown.Size     = New-Object System.Drawing.Size(86, 28)
    $btnDown.Anchor   = "Top,Right"
    $btnDown.Add_Click({
        if ($grid.CurrentRow -and -not $grid.CurrentRow.IsNewRow) {
            $idx = $grid.CurrentRow.Index
            $maxIdx = $grid.Rows.Count - 2 # exclude trailing new row
            if ($idx -lt $maxIdx) {
                $v0 = $grid.Rows[$idx].Cells[0].Value
                $v1 = $grid.Rows[$idx].Cells[1].Value
                $v2 = $grid.Rows[$idx].Cells[2].Value
                $grid.Rows.RemoveAt($idx)
                $grid.Rows.Insert(($idx + 1), [object[]]@($v0, $v1, $v2))
                $grid.ClearSelection()
                $grid.Rows[$idx + 1].Selected = $true
                $grid.CurrentCell = $grid.Rows[$idx + 1].Cells[0]
            }
        }
    })
    $dlg.Controls.Add($btnDown)

    $btnRediscover = New-Object System.Windows.Forms.Button
    $btnRediscover.Text     = "Rediscover"
    $btnRediscover.Location = New-Object System.Drawing.Point(494, 146)
    $btnRediscover.Size     = New-Object System.Drawing.Size(86, 28)
    $btnRediscover.Anchor   = "Top,Right"
    $dlg.Controls.Add($btnRediscover)

    $startAsyncDiscovery = {
        param([bool]$IsInitial)
        & $stopAsyncDiscovery
        $discoverState.Cancelled = $false

        $btnRediscover.Enabled = $false
        $btnRediscover.Text    = "Scanning..."
        $lblBanner.ForeColor   = [System.Drawing.Color]::DarkSlateBlue
        $lblBanner.Text        = "Scanning local gateway, DNS, AD & DHCP services..."

        try {
            if (-not $script:RunspacePool -or $script:RunspacePool.RunspacePoolStateInfo.State -ne [System.Management.Automation.Runspaces.RunspacePoolState]::Opened) {
                Initialize-RunspacePool
            }
            $ps = [powershell]::Create()
            $ps.RunspacePool = $script:RunspacePool
            [void]$ps.AddCommand("Get-DiscoveredSiteTargets")
            $discoverState.PowerShell = $ps
            $discoverState.Handle     = $ps.BeginInvoke()

            if (-not $discoverState.Timer) {
                $t = New-Object System.Windows.Forms.Timer
                $t.Interval = 60
                $t.Add_Tick({
                    if (-not $discoverState.PowerShell -or -not $discoverState.Handle) {
                        $discoverState.Timer.Stop()
                        return
                    }
                    if (-not $discoverState.Handle.IsCompleted) { return }

                    $discoverState.Timer.Stop()
                    $psDone     = $discoverState.PowerShell
                    $handleDone = $discoverState.Handle
                    $discoverState.PowerShell = $null
                    $discoverState.Handle     = $null

                    $fresh = @()
                    $errMsg = $null
                    try {
                        $rawOut = $psDone.EndInvoke($handleDone)
                        if ($rawOut) { $fresh = @($rawOut | Where-Object { $_ -and $_.Host }) }
                    } catch {
                        $errMsg = $_.Exception.Message
                    } finally {
                        try { $psDone.Dispose() } catch { }
                    }

                    if ($discoverState.Cancelled -or $dlg.IsDisposed) { return }

                    $btnRediscover.Enabled = $true
                    $btnRediscover.Text    = "Rediscover"

                    if ($errMsg) {
                        $lblBanner.ForeColor = [System.Drawing.Color]::DarkOrange
                        $lblBanner.Text      = "Auto-discovery could not complete ($errMsg). Add targets manually or click Load CSV..."
                        return
                    }

                    $grid.Rows.Clear()
                    foreach ($ft in $fresh) {
                        $pInt = if ($null -ne $ft.Port) { [int]$ft.Port } else { 0 }
                        [void]$grid.Rows.Add("$($ft.Name)", "$($ft.Host)", "$pInt")
                    }
                    if ($fresh.Count -gt 0) {
                        $lblBanner.ForeColor = [System.Drawing.Color]::DarkSlateBlue
                        $lblBanner.Text      = "Pre-populated with $($fresh.Count) verified working local service(s) in priority order. Edit or reorder rows, run portably, or save to CSV."
                    } else {
                        $lblBanner.ForeColor = [System.Drawing.Color]::DimGray
                        $lblBanner.Text      = "No responding local services auto-detected (no assumed IPs added). Add targets below or click Load CSV... to import a CSV file."
                    }
                })
                $discoverState.Timer = $t
            }
            $discoverState.Timer.Start()
        } catch {
            $btnRediscover.Enabled = $true
            $btnRediscover.Text    = "Rediscover"
            $lblBanner.ForeColor   = [System.Drawing.Color]::DarkOrange
            $lblBanner.Text        = "Could not start background discovery ($($_.Exception.Message)). Add targets manually or click Load CSV..."
        }
    }

    $btnRediscover.Add_Click({ & $startAsyncDiscovery $false })

    $btnLoadCsv = New-Object System.Windows.Forms.Button
    $btnLoadCsv.Text     = "Load CSV..."
    $btnLoadCsv.Location = New-Object System.Drawing.Point(494, 182)
    $btnLoadCsv.Size     = New-Object System.Drawing.Size(86, 28)
    $btnLoadCsv.Anchor   = "Top,Right"
    $btnLoadCsv.Add_Click({
        $ofd = New-Object System.Windows.Forms.OpenFileDialog
        $ofd.Title  = "Select Site Devices CSV"
        $ofd.Filter = "CSV Files (*.csv)|*.csv|All Files (*.*)|*.*"
        if ($discoverState.ActiveCsv -and (Test-Path -Path (Split-Path -Path $discoverState.ActiveCsv -Parent))) {
            $ofd.InitialDirectory = Split-Path -Path $discoverState.ActiveCsv -Parent
        }
        if ($ofd.ShowDialog($dlg) -eq [System.Windows.Forms.DialogResult]::OK) {
            try {
                & $stopAsyncDiscovery
                $btnRediscover.Enabled = $true
                $btnRediscover.Text    = "Rediscover"
                $loaded = @(Import-NetDiagSiteCsv -CsvPath $ofd.FileName)
                $grid.Rows.Clear()
                foreach ($lt in $loaded) {
                    [void]$grid.Rows.Add("$($lt.Name)", "$($lt.Host)", "$([int]$lt.Port)")
                }
                $discoverState.ActiveCsv = $ofd.FileName
                $lblBanner.ForeColor = [System.Drawing.Color]::ForestGreen
                $lblBanner.Text = "Loaded CSV ($($loaded.Count) target(s)): $($discoverState.ActiveCsv)"
            } catch {
                [System.Windows.Forms.MessageBox]::Show("Failed to read CSV: $($_.Exception.Message)", "Load Site CSV")
            }
        }
        $ofd.Dispose()
    })
    $dlg.Controls.Add($btnLoadCsv)

    $script:SiteDlgAction  = "Cancel"
    $script:SiteDlgTargets = @()
    $script:SiteDlgName    = ""

    $readGridTargets = {
        $grid.EndEdit()
        $collected = New-Object System.Collections.ArrayList
        foreach ($row in $grid.Rows) {
            if ($row.IsNewRow) { continue }
            $hRaw = if ($null -ne $row.Cells[1].Value) { $row.Cells[1].Value.ToString().Trim() } else { "" }
            if ([string]::IsNullOrWhiteSpace($hRaw)) { continue }
            $nRaw = if ($null -ne $row.Cells[0].Value) { $row.Cells[0].Value.ToString().Trim() } else { $hRaw }
            if ([string]::IsNullOrWhiteSpace($nRaw)) { $nRaw = $hRaw }
            $pParsed = 0
            $pRaw = if ($null -ne $row.Cells[2].Value) { $row.Cells[2].Value.ToString().Trim() } else { "0" }
            [void][int]::TryParse($pRaw, [ref]$pParsed)
            if ($pParsed -lt 0 -or $pParsed -gt 65535) { $pParsed = 0 }
            [void]$collected.Add([PSCustomObject]@{ Name = $nRaw; Host = $hRaw; Port = $pParsed })
        }
        return $collected.ToArray()
    }

    $btnRunPortable = New-Object System.Windows.Forms.Button
    $btnRunPortable.Text     = "Run Test (Portable / No Save)"
    $btnRunPortable.Location = New-Object System.Drawing.Point(14, 348)
    $btnRunPortable.Size     = New-Object System.Drawing.Size(190, 30)
    $btnRunPortable.Anchor   = "Bottom,Left"
    $btnRunPortable.Add_Click({
        $parsed = @(& $readGridTargets)
        if ($parsed.Count -eq 0) {
            [System.Windows.Forms.MessageBox]::Show("Add at least one target Host/IP (or load a CSV) to test.", "Site Devices")
            return
        }
        $script:SiteDlgTargets = $parsed
        $script:SiteDlgName    = if ($discoverState.ActiveCsv) { [System.IO.Path]::GetFileNameWithoutExtension($discoverState.ActiveCsv) } else { "Site Devices" }
        $script:SiteDlgAction  = "Run"
        $dlg.DialogResult      = [System.Windows.Forms.DialogResult]::OK
        $dlg.Close()
    })
    $dlg.Controls.Add($btnRunPortable)

    $btnSave = New-Object System.Windows.Forms.Button
    $btnSave.Text     = "Save CSV..."
    $btnSave.Location = New-Object System.Drawing.Point(214, 348)
    $btnSave.Size     = New-Object System.Drawing.Size(115, 30)
    $btnSave.Anchor   = "Bottom,Left"
    $btnSave.Add_Click({
        $parsed = @(& $readGridTargets)
        $sfd = New-Object System.Windows.Forms.SaveFileDialog
        $sfd.Title    = "Save Site Devices CSV"
        $sfd.Filter   = "CSV Files (*.csv)|*.csv|All Files (*.*)|*.*"
        $sfd.FileName = if ($discoverState.ActiveCsv) { [System.IO.Path]::GetFileName($discoverState.ActiveCsv) } else { "netdiag-site.csv" }
        if ($discoverState.ActiveCsv -and (Test-Path -Path (Split-Path -Path $discoverState.ActiveCsv -Parent))) {
            $sfd.InitialDirectory = Split-Path -Path $discoverState.ActiveCsv -Parent
        }
        if ($sfd.ShowDialog($dlg) -eq [System.Windows.Forms.DialogResult]::OK) {
            try {
                $savedPath = Save-NetDiagSiteConfig -CustomTargets $parsed -ConfigPath $sfd.FileName
                $discoverState.ActiveCsv = $savedPath
                $lblBanner.ForeColor = [System.Drawing.Color]::ForestGreen
                $lblBanner.Text = "Saved CSV ($($parsed.Count) target(s)) to: $savedPath"
                Write-OutputBox "Saved site CSV to: $savedPath" "Blue"
            } catch {
                [System.Windows.Forms.MessageBox]::Show("Failed to save CSV: $($_.Exception.Message)", "Save Site CSV")
            }
        }
        $sfd.Dispose()
    })
    $dlg.Controls.Add($btnSave)

    $btnClose = New-Object System.Windows.Forms.Button
    $btnClose.Text         = "Close"
    $btnClose.Location     = New-Object System.Drawing.Point(500, 348)
    $btnClose.Size         = New-Object System.Drawing.Size(80, 30)
    $btnClose.Anchor       = "Bottom,Right"
    $btnClose.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dlg.CancelButton      = $btnClose
    $dlg.Controls.Add($btnClose)

    if ($usingAuto) {
        $dlg.Add_Shown({ & $startAsyncDiscovery $true })
    }
    $dlg.Add_FormClosed({
        & $stopAsyncDiscovery
        if ($discoverState.Timer) {
            try { $discoverState.Timer.Dispose() } catch { }
            $discoverState.Timer = $null
        }
    })

    [void]$dlg.ShowDialog($form)
    $dlg.Dispose()

    if ($script:SiteDlgAction -eq "Run" -and $script:SiteDlgTargets.Count -gt 0) {
        $sn   = if ($script:SiteDlgName) { $script:SiteDlgName } else { "Site Devices" }
        $task = @{
            Name       = "Site Devices"
            Group      = "Beta"
            Command    = "Invoke-SiteTargetsTest"
            Parameters = @{ CustomTargets = $script:SiteDlgTargets; SiteName = $sn }
        }
        Start-DiagnosticRun `
            -RunTitle "Site Devices ($sn)" `
            -Phases @(,@($task)) `
            -QueuedCommands @("Invoke-SiteTargetsTest") `
            -TotalTaskCount 1 `
            -UseSharedContext $false
    }
}

function ConvertTo-DiscoveredDeviceList {
    param(
        [string]$TestName,
        [object[]]$RawData
    )

    $list = New-Object System.Collections.ArrayList
    if (-not $RawData -or $RawData.Count -eq 0) { return $list.ToArray() }

    if ($TestName -eq "LAN Switch Discovery") {
        foreach ($r in $RawData) {
            if (-not $r -or -not $r.IP) { continue }
            $portStr = if ($r.Ports) { "$($r.Ports)" } else { "-" }
            $portList = @($portStr -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^\d+$' } | ForEach-Object { [int]$_ })
            $prefPort = 0
            if ($portList -contains 443)     { $prefPort = 443 }
            elseif ($portList -contains 80)  { $prefPort = 80 }
            elseif ($portList -contains 22)  { $prefPort = 22 }

            $cleanType = if ($r.Type) { ("$($r.Type)" -replace '\s*\(Est\.\)', '').Trim() } else { "Network Device" }
            $vendorStr = if ($r.Vendor) { "$($r.Vendor)".Trim() } else { "" }
            $nameStr   = if ($r.Name -and "$($r.Name)" -ne "-") { "$($r.Name)".Trim() } else { "" }

            $label = if ($nameStr) {
                $nameStr
            } elseif ($vendorStr) {
                "$vendorStr $cleanType"
            } else {
                "$($r.IP)"
            }

            $detailParts = New-Object System.Collections.ArrayList
            if ($nameStr)                             { [void]$detailParts.Add("Host: $nameStr") }
            if ($r.MAC)                               { [void]$detailParts.Add("MAC: $($r.MAC)") }
            if ($r.Details -and "$($r.Details)" -ne "-") { [void]$detailParts.Add("$($r.Details)") }

            $webUrl = ""
            if ($r.PSObject.Properties["WebUI"] -and $r.WebUI) {
                $webUrl = "$($r.WebUI)"
            } elseif ($portList -contains 443) {
                $webUrl = "https://$($r.IP)"
            } elseif ($portList -contains 80) {
                $webUrl = "http://$($r.IP)"
            }

            [void]$list.Add([PSCustomObject]@{
                IP            = "$($r.IP)"
                WebUI         = $webUrl
                Type          = if ($r.Type) { "$($r.Type)" } else { "Network Device" }
                Vendor        = if ($vendorStr) { $vendorStr } else { "-" }
                Label         = $label
                Details       = if ($detailParts.Count -gt 0) { ($detailParts -join " | ") } else { "-" }
                Ports         = $portStr
                PreferredPort = $prefPort
            })
        }
    } elseif ($TestName -eq "Switch Discovery (LLDP/CDP)") {
        foreach ($n in $RawData) {
            if (-not $n) { continue }
            $proto  = if ($n.Protocol) { "$($n.Protocol)" } else { "LLDP" }
            $sysNm  = if ($n.SystemName) { "$($n.SystemName)".Trim() } else { "" }
            $mfg    = if ($n.Manufacturer) { "$($n.Manufacturer)".Trim() } else { "" }
            $model  = if ($n.Model) { "$($n.Model)".Trim() } else { "" }
            $caps   = if ($n.Capabilities) { "$($n.Capabilities)".Trim() } else { "Switch" }
            $portId = if ($n.PortId) { "Port $($n.PortId)" } else { "-" }

            $detailParts = New-Object System.Collections.ArrayList
            if ($sysNm)       { [void]$detailParts.Add("Switch: $sysNm") }
            if ($model)       { [void]$detailParts.Add("Model: $model") }
            if ($n.NativeVlan){ [void]$detailParts.Add("VLAN: $($n.NativeVlan)") }
            if ($n.VoiceVlan) { [void]$detailParts.Add("Voice: $($n.VoiceVlan)") }
            if ($n.PoeInfo)   { [void]$detailParts.Add("PoE: $($n.PoeInfo)") }
            if ($n.ChassisId) { [void]$detailParts.Add("Chassis: $($n.ChassisId)") }

            $label = if ($sysNm) { $sysNm } elseif ($model) { $model } else { "$proto Switch" }
            $ips = @()
            if ($n.ManagementIPs -and @($n.ManagementIPs).Count -gt 0) {
                $ips = @($n.ManagementIPs | Where-Object { -not [string]::IsNullOrWhiteSpace("$_") })
            }
            if ($ips.Count -eq 0) { $ips = @("") }

            foreach ($mgmtIp in $ips) {
                [void]$list.Add([PSCustomObject]@{
                    IP            = "$mgmtIp"
                    WebUI         = ""
                    Type          = "$proto ($caps)"
                    Vendor        = if ($mfg) { $mfg } elseif ($model) { $model } else { $proto }
                    Label         = $label
                    Details       = if ($detailParts.Count -gt 0) { ($detailParts -join " | ") } else { "-" }
                    Ports         = $portId
                    PreferredPort = 0
                })
            }
        }
    }

    return $list.ToArray()
}

function Show-DiscoveredDevicesDialog {
    param(
        [string]$Title = "Discovered Network Devices",
        [object[]]$Devices = @()
    )

    if (-not $Devices -or $Devices.Count -eq 0) { return }

    # Read-only lookup of existing Site Devices CSV (never creates a file until the user clicks "+ Add to CSV")
    $existingCfg = Get-NetDiagSiteConfig
    $dlgState = @{
        CsvPath        = if ($existingCfg.Exists -and $existingCfg.ConfigPath) { $existingCfg.ConfigPath } else { $null }
        CsvExists      = [bool]$existingCfg.Exists
        ExistingHosts  = @{}
        OpenSiteConfig = $false
    }
    if ($existingCfg.Exists -and $existingCfg.CustomTargets) {
        foreach ($et in $existingCfg.CustomTargets) {
            if ($et -and $et.Host) { $dlgState.ExistingHosts[$et.Host.ToString().Trim()] = $true }
        }
    }

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text            = "$Title - Discovered Devices ($($Devices.Count))"
    $dlg.Size            = New-Object System.Drawing.Size(880, 485)
    $dlg.MinimumSize     = New-Object System.Drawing.Size(690, 385)
    $dlg.FormBorderStyle = "Sizable"
    $dlg.MaximizeBox     = $true
    $dlg.MinimizeBox     = $false
    $dlg.StartPosition   = "CenterParent"
    if ($script:AppIcon) { $dlg.Icon = $script:AppIcon }

    $fntTitle = New-Object System.Drawing.Font("Segoe UI", 10.5, [System.Drawing.FontStyle]::Bold)
    $fntHdr   = New-Object System.Drawing.Font("Segoe UI", 8.75, [System.Drawing.FontStyle]::Bold)
    $fntCell  = New-Object System.Drawing.Font("Segoe UI", 8.5, [System.Drawing.FontStyle]::Regular)
    $fntBtn   = New-Object System.Drawing.Font("Segoe UI", 8.25, [System.Drawing.FontStyle]::Bold)

    $lblHeading = New-Object System.Windows.Forms.Label
    $lblHeading.Text     = "$Title - $($Devices.Count) Device(s) Found"
    $lblHeading.Font     = $fntTitle
    $lblHeading.Location = New-Object System.Drawing.Point(16, 12)
    $lblHeading.AutoSize = $true
    $dlg.Controls.Add($lblHeading)

    $lblCsvPath = New-Object System.Windows.Forms.Label
    $lblCsvPath.Location  = New-Object System.Drawing.Point(16, 38)
    $lblCsvPath.Size      = New-Object System.Drawing.Size(720, 20)
    $lblCsvPath.Anchor    = "Top,Left,Right"
    $lblCsvPath.ForeColor = [System.Drawing.Color]::DimGray
    $lblCsvPath.Text      = if ($dlgState.CsvPath) {
        "Target Site CSV: $($dlgState.CsvPath)"
    } else {
        "Target Site CSV: (Default netdiag-site.csv - created only when you click '+ Add to CSV')"
    }
    $dlg.Controls.Add($lblCsvPath)

    $btnChooseCsv = New-Object System.Windows.Forms.Button
    $btnChooseCsv.Text     = "Choose CSV..."
    $btnChooseCsv.Location = New-Object System.Drawing.Point(748, 32)
    $btnChooseCsv.Size     = New-Object System.Drawing.Size(100, 26)
    $btnChooseCsv.Anchor   = "Top,Right"
    $dlg.Controls.Add($btnChooseCsv)

    $dgv = New-Object System.Windows.Forms.DataGridView
    $dgv.Location                    = New-Object System.Drawing.Point(16, 66)
    $dgv.Size                        = New-Object System.Drawing.Size(832, 330)
    $dgv.Anchor                      = "Top,Bottom,Left,Right"
    $dgv.ReadOnly                    = $true
    $dgv.AllowUserToAddRows          = $false
    $dgv.AllowUserToDeleteRows       = $false
    $dgv.AllowUserToResizeRows       = $false
    $dgv.RowHeadersVisible           = $false
    $dgv.SelectionMode               = [System.Windows.Forms.DataGridViewSelectionMode]::FullRowSelect
    $dgv.MultiSelect                 = $false
    $dgv.BorderStyle                 = [System.Windows.Forms.BorderStyle]::FixedSingle
    $dgv.BackgroundColor             = [System.Drawing.Color]::White
    $dgv.GridColor                   = [System.Drawing.Color]::FromArgb(224, 229, 236)
    $dgv.EnableHeadersVisualStyles   = $false
    $dgv.ColumnHeadersHeightSizeMode = [System.Windows.Forms.DataGridViewColumnHeadersHeightSizeMode]::DisableResizing
    $dgv.ColumnHeadersHeight         = 28
    $dgv.ColumnHeadersBorderStyle    = [System.Windows.Forms.DataGridViewHeaderBorderStyle]::Single
    $dgv.CellBorderStyle             = [System.Windows.Forms.DataGridViewCellBorderStyle]::SingleHorizontal
    $dgv.AutoSizeRowsMode            = [System.Windows.Forms.DataGridViewAutoSizeRowsMode]::AllCells

    $dgv.ColumnHeadersDefaultCellStyle.BackColor     = [System.Drawing.Color]::FromArgb(238, 243, 249)
    $dgv.ColumnHeadersDefaultCellStyle.ForeColor     = [System.Drawing.Color]::FromArgb(25, 45, 75)
    $dgv.ColumnHeadersDefaultCellStyle.Font          = $fntHdr
    $dgv.ColumnHeadersDefaultCellStyle.Padding       = New-Object System.Windows.Forms.Padding(4, 0, 4, 0)
    $dgv.DefaultCellStyle.Font                       = $fntCell
    $dgv.DefaultCellStyle.ForeColor                  = [System.Drawing.Color]::FromArgb(30, 35, 42)
    $dgv.DefaultCellStyle.Padding                    = New-Object System.Windows.Forms.Padding(5, 4, 5, 4)
    $dgv.DefaultCellStyle.WrapMode                   = [System.Windows.Forms.DataGridViewTriState]::True
    $dgv.DefaultCellStyle.SelectionBackColor         = [System.Drawing.Color]::FromArgb(232, 242, 254)
    $dgv.DefaultCellStyle.SelectionForeColor         = [System.Drawing.Color]::FromArgb(20, 25, 35)
    $dgv.AlternatingRowsDefaultCellStyle.BackColor   = [System.Drawing.Color]::FromArgb(248, 250, 253)

    $colIp = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
    $colIp.HeaderText = "IP / Web UI"
    $colIp.Width      = 168
    $colIp.SortMode   = [System.Windows.Forms.DataGridViewColumnSortMode]::NotSortable

    $colType = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
    $colType.HeaderText = "Type"
    $colType.Width      = 140
    $colType.SortMode   = [System.Windows.Forms.DataGridViewColumnSortMode]::NotSortable

    $colVendor = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
    $colVendor.HeaderText = "Vendor"
    $colVendor.Width      = 100
    $colVendor.SortMode   = [System.Windows.Forms.DataGridViewColumnSortMode]::NotSortable

    $colDetails = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
    $colDetails.HeaderText   = "Name / Details"
    $colDetails.AutoSizeMode = [System.Windows.Forms.DataGridViewAutoSizeColumnMode]::Fill
    $colDetails.MinimumWidth = 165
    $colDetails.SortMode     = [System.Windows.Forms.DataGridViewColumnSortMode]::NotSortable

    $colPorts = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
    $colPorts.HeaderText = "Ports"
    $colPorts.Width      = 84
    $colPorts.SortMode   = [System.Windows.Forms.DataGridViewColumnSortMode]::NotSortable

    $colAdd = New-Object System.Windows.Forms.DataGridViewButtonColumn
    $colAdd.HeaderText                  = "Site CSV"
    $colAdd.Width                       = 114
    $colAdd.SortMode                    = [System.Windows.Forms.DataGridViewColumnSortMode]::NotSortable
    $colAdd.UseColumnTextForButtonValue = $false
    $colAdd.FlatStyle                   = [System.Windows.Forms.FlatStyle]::Standard
    $colAdd.DefaultCellStyle.Font       = $fntBtn
    $colAdd.DefaultCellStyle.Alignment  = [System.Windows.Forms.DataGridViewContentAlignment]::MiddleCenter

    [void]$dgv.Columns.Add($colIp)
    [void]$dgv.Columns.Add($colType)
    [void]$dgv.Columns.Add($colVendor)
    [void]$dgv.Columns.Add($colDetails)
    [void]$dgv.Columns.Add($colPorts)
    [void]$dgv.Columns.Add($colAdd)

    $refreshButtonLabels = {
        foreach ($row in $dgv.Rows) {
            $dev = $row.Tag
            if (-not $dev) { continue }
            $btnCell = $row.Cells[5]
            if ([string]::IsNullOrWhiteSpace($dev.IP)) {
                $btnCell.Value = "No IP"
                $btnCell.Style.ForeColor = [System.Drawing.Color]::DimGray
            } elseif ($dlgState.ExistingHosts.ContainsKey($dev.IP)) {
                $btnCell.Value = "In CSV"
                $btnCell.Style.ForeColor = [System.Drawing.Color]::ForestGreen
            } else {
                $btnCell.Value = "+ Add to CSV"
                $btnCell.Style.ForeColor = [System.Drawing.Color]::FromArgb(20, 75, 150)
            }
        }
    }

    foreach ($dev in $Devices) {
        $ipDisplay = if (-not [string]::IsNullOrWhiteSpace($dev.WebUI)) {
            $dev.WebUI
        } elseif (-not [string]::IsNullOrWhiteSpace($dev.IP)) {
            $dev.IP
        } else {
            "(No Management IP)"
        }

        $rowIdx = $dgv.Rows.Add($ipDisplay, $dev.Type, $dev.Vendor, $dev.Details, $dev.Ports, "+ Add to CSV")
        $rowObj = $dgv.Rows[$rowIdx]
        $rowObj.Tag = $dev

        # Upgrade IP cell to a clickable link when port 443 or 80 is open
        if (-not [string]::IsNullOrWhiteSpace($dev.WebUI)) {
            $linkCell = New-Object System.Windows.Forms.DataGridViewLinkCell
            $linkCell.Value             = $dev.WebUI
            $linkCell.Tag               = $dev.WebUI
            $linkCell.LinkColor         = [System.Drawing.Color]::RoyalBlue
            $linkCell.ActiveLinkColor   = [System.Drawing.Color]::DarkBlue
            $linkCell.VisitedLinkColor  = [System.Drawing.Color]::RoyalBlue
            $linkCell.TrackVisitedState = $false
            $linkCell.LinkBehavior      = [System.Windows.Forms.LinkBehavior]::AlwaysUnderline
            $linkCell.ToolTipText       = "Open $($dev.WebUI) in your browser"
            $rowObj.Cells[0] = $linkCell
        }
    }
    & $refreshButtonLabels

    $lblStatus = New-Object System.Windows.Forms.Label
    $lblStatus.Text      = "Click '+ Add to CSV' next to any device to add it to your Site Devices CSV list (or click any http/https IP to open its web UI)."
    $lblStatus.ForeColor = [System.Drawing.Color]::DimGray
    $lblStatus.Location  = New-Object System.Drawing.Point(16, 412)
    $lblStatus.Size      = New-Object System.Drawing.Size(580, 22)
    $lblStatus.Anchor    = "Bottom,Left,Right"
    $dlg.Controls.Add($lblStatus)

    $btnChooseCsv.Add_Click({
        $sfd = New-Object System.Windows.Forms.SaveFileDialog
        $sfd.Title           = "Select or Create Target Site Devices CSV"
        $sfd.Filter          = "CSV Files (*.csv)|*.csv|All Files (*.*)|*.*"
        $sfd.OverwritePrompt = $false
        $sfd.FileName        = if ($dlgState.CsvPath) { [System.IO.Path]::GetFileName($dlgState.CsvPath) } else { "netdiag-site.csv" }
        if ($dlgState.CsvPath -and (Test-Path -Path (Split-Path -Path $dlgState.CsvPath -Parent))) {
            $sfd.InitialDirectory = Split-Path -Path $dlgState.CsvPath -Parent
        }
        if ($sfd.ShowDialog($dlg) -eq [System.Windows.Forms.DialogResult]::OK) {
            $dlgState.CsvPath   = $sfd.FileName
            $dlgState.CsvExists = (Test-Path -Path $sfd.FileName)
            $dlgState.ExistingHosts.Clear()
            if ($dlgState.CsvExists) {
                try {
                    foreach ($et in @(Import-NetDiagSiteCsv -CsvPath $sfd.FileName)) {
                        if ($et -and $et.Host) { $dlgState.ExistingHosts[$et.Host.ToString().Trim()] = $true }
                    }
                } catch { }
            }
            $lblCsvPath.Text = "Target Site CSV: $($dlgState.CsvPath)"
            & $refreshButtonLabels
        }
        $sfd.Dispose()
    })

    $dgv.Add_CellContentClick({
        param($sender, $e)
        if ($e.RowIndex -lt 0) { return }

        # Clickable IP / Web UI link (Column 0)
        if ($e.ColumnIndex -eq 0) {
            $cell = $sender.Rows[$e.RowIndex].Cells[0]
            if ($cell -is [System.Windows.Forms.DataGridViewLinkCell]) {
                $targetUrl = if ($cell.Tag) { [string]$cell.Tag } else { [string]$cell.Value }
                if ($targetUrl -match '^https?://') {
                    Open-NetDiagUrl -Url $targetUrl
                }
            }
            return
        }

        # "+ Add to CSV" button (Column 5)
        if ($e.ColumnIndex -eq 5) {
            $row = $sender.Rows[$e.RowIndex]
            $dev = $row.Tag
            if (-not $dev -or [string]::IsNullOrWhiteSpace($dev.IP)) {
                $lblStatus.ForeColor = [System.Drawing.Color]::DarkOrange
                $lblStatus.Text      = "Cannot add device: no Management IP was advertised."
                return
            }
            try {
                $res = Add-NetDiagSiteTarget -Name $dev.Label -HostAddress $dev.IP -Port ([int]$dev.PreferredPort) -ConfigPath $dlgState.CsvPath
                $dlgState.CsvPath   = $res.Path
                $dlgState.CsvExists = $true
                $dlgState.ExistingHosts[$dev.IP] = $true
                $lblCsvPath.Text = "Target Site CSV: $($res.Path)"

                $btnCell = $row.Cells[5]
                if ($res.Added) {
                    $btnCell.Value = "Added"
                    $btnCell.Style.ForeColor = [System.Drawing.Color]::ForestGreen
                    $portInfo = if ([int]$dev.PreferredPort -gt 0) { ":$($dev.PreferredPort)" } else { " (ICMP)" }
                    $lblStatus.ForeColor = [System.Drawing.Color]::ForestGreen
                    $lblStatus.Text      = "Added '$($dev.Label)' ($($dev.IP)$portInfo) to $($res.Path)"
                    Write-OutputBox "Added '$($dev.Label)' ($($dev.IP)$portInfo) to Site Devices CSV: $($res.Path)" "Blue"
                } else {
                    $btnCell.Value = "In CSV"
                    $btnCell.Style.ForeColor = [System.Drawing.Color]::ForestGreen
                    $lblStatus.ForeColor = [System.Drawing.Color]::DarkSlateBlue
                    $lblStatus.Text      = "'$($dev.IP)' is already in $($res.Path)"
                }
            } catch {
                $lblStatus.ForeColor = [System.Drawing.Color]::Red
                $lblStatus.Text      = "Failed to update CSV: $($_.Exception.Message)"
                [System.Windows.Forms.MessageBox]::Show("Could not add device to CSV: $($_.Exception.Message)", "Site Devices CSV")
            }
        }
    })
    $dgv.Add_CellMouseEnter({
        param($sender, $e)
        if ($e.RowIndex -ge 0) {
            if ($e.ColumnIndex -eq 5) {
                $dev = $sender.Rows[$e.RowIndex].Tag
                if ($dev -and -not [string]::IsNullOrWhiteSpace($dev.IP)) {
                    $sender.Cursor = [System.Windows.Forms.Cursors]::Hand
                    return
                }
            } elseif ($e.ColumnIndex -eq 0 -and ($sender.Rows[$e.RowIndex].Cells[0] -is [System.Windows.Forms.DataGridViewLinkCell])) {
                $sender.Cursor = [System.Windows.Forms.Cursors]::Hand
                return
            }
        }
        $sender.Cursor = [System.Windows.Forms.Cursors]::Default
    })
    $dgv.Add_CellMouseLeave({
        param($sender, $e)
        $sender.Cursor = [System.Windows.Forms.Cursors]::Default
    })
    $dlg.Controls.Add($dgv)

    $btnOpenSite = New-Object System.Windows.Forms.Button
    $btnOpenSite.Text     = "Open Site Devices..."
    $btnOpenSite.Location = New-Object System.Drawing.Point(616, 406)
    $btnOpenSite.Size     = New-Object System.Drawing.Size(140, 28)
    $btnOpenSite.Anchor   = "Bottom,Right"
    $btnOpenSite.Add_Click({
        $dlgState.OpenSiteConfig = $true
        $dlg.Close()
    })
    $dlg.Controls.Add($btnOpenSite)

    $btnClose = New-Object System.Windows.Forms.Button
    $btnClose.Text         = "Close"
    $btnClose.Location     = New-Object System.Drawing.Point(764, 406)
    $btnClose.Size         = New-Object System.Drawing.Size(84, 28)
    $btnClose.Anchor       = "Bottom,Right"
    $btnClose.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $dlg.AcceptButton      = $btnClose
    $dlg.CancelButton      = $btnClose
    $dlg.Controls.Add($btnClose)

    $dlg.Add_Shown({ $dgv.ClearSelection() })

    try {
        [void]$dlg.ShowDialog($form)
    } finally {
        $dlg.Dispose()
        foreach ($f in @($fntTitle, $fntHdr, $fntCell, $fntBtn)) {
            try { if ($f) { $f.Dispose() } } catch { }
        }
    }

    if ($dlgState.OpenSiteConfig) {
        Show-SiteConfigForm -ConfigPath $dlgState.CsvPath
    }
}

function Show-CreditsDialog {
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text            = "About NetDiag & Public Service Credits"
    $dlg.Size            = New-Object System.Drawing.Size(800, 565)
    $dlg.MinimumSize     = New-Object System.Drawing.Size(660, 440)
    $dlg.FormBorderStyle = "Sizable"
    $dlg.MaximizeBox     = $true
    $dlg.MinimizeBox     = $false
    $dlg.StartPosition   = "CenterParent"
    if ($script:AppIcon) { $dlg.Icon = $script:AppIcon }

    $fntTitle   = New-Object System.Drawing.Font("Segoe UI", 11.5, [System.Drawing.FontStyle]::Bold)
    $fntSec     = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)
    $fntHdr     = New-Object System.Drawing.Font("Segoe UI", 8.75, [System.Drawing.FontStyle]::Bold)
    $fntCell    = New-Object System.Drawing.Font("Segoe UI", 8.5, [System.Drawing.FontStyle]::Regular)
    $fntSvcBold = New-Object System.Drawing.Font("Segoe UI", 8.5, [System.Drawing.FontStyle]::Bold)

    $lblTitle = New-Object System.Windows.Forms.Label
    $lblTitle.Text     = "NetDiag v$($script:NetDiagVersion) (Multi-Threaded)"
    $lblTitle.Font     = $fntTitle
    $lblTitle.Location = New-Object System.Drawing.Point(18, 14)
    $lblTitle.AutoSize = $true
    $dlg.Controls.Add($lblTitle)

    $lblDev = New-Object System.Windows.Forms.Label
    $lblDev.Text      = "Developed by Jo-Labs"
    $lblDev.ForeColor = [System.Drawing.Color]::DimGray
    $lblDev.Location  = New-Object System.Drawing.Point(18, 40)
    $lblDev.AutoSize  = $true
    $dlg.Controls.Add($lblDev)

    $lblWebPrefix = New-Object System.Windows.Forms.Label
    $lblWebPrefix.Text     = "Website:"
    $lblWebPrefix.Location = New-Object System.Drawing.Point(18, 64)
    $lblWebPrefix.AutoSize = $true
    $dlg.Controls.Add($lblWebPrefix)

    $lnkWeb = New-Object System.Windows.Forms.LinkLabel
    $lnkWeb.Text     = "https://jo-labs.net"
    $lnkWeb.Location = New-Object System.Drawing.Point(76, 64)
    $lnkWeb.AutoSize = $true
    $lnkWeb.Add_LinkClicked({ Open-NetDiagUrl -Url "https://jo-labs.net" })
    $dlg.Controls.Add($lnkWeb)

    $lblRepoPrefix = New-Object System.Windows.Forms.Label
    $lblRepoPrefix.Text     = "GitHub:"
    $lblRepoPrefix.Location = New-Object System.Drawing.Point(240, 64)
    $lblRepoPrefix.AutoSize = $true
    $dlg.Controls.Add($lblRepoPrefix)

    $lnkRepo = New-Object System.Windows.Forms.LinkLabel
    $lnkRepo.Text     = "https://github.com/Jonathan-Bullock/Net-Diag"
    $lnkRepo.Location = New-Object System.Drawing.Point(290, 64)
    $lnkRepo.AutoSize = $true
    $lnkRepo.Add_LinkClicked({ Open-NetDiagUrl -Url "https://github.com/Jonathan-Bullock/Net-Diag" })
    $dlg.Controls.Add($lnkRepo)

    $lblServices = New-Object System.Windows.Forms.Label
    $lblServices.Text      = "Public Services & Diagnostic Endpoints:"
    $lblServices.Font      = $fntSec
    $lblServices.ForeColor = [System.Drawing.Color]::FromArgb(25, 45, 75)
    $lblServices.Location  = New-Object System.Drawing.Point(18, 94)
    $lblServices.AutoSize  = $true
    $dlg.Controls.Add($lblServices)

    $dgv = New-Object System.Windows.Forms.DataGridView
    $dgv.Location                    = New-Object System.Drawing.Point(18, 118)
    $dgv.Size                        = New-Object System.Drawing.Size(748, 360)
    $dgv.Anchor                      = "Top, Bottom, Left, Right"
    $dgv.ReadOnly                    = $true
    $dgv.AllowUserToAddRows          = $false
    $dgv.AllowUserToDeleteRows       = $false
    $dgv.AllowUserToResizeRows       = $false
    $dgv.RowHeadersVisible           = $false
    $dgv.SelectionMode               = [System.Windows.Forms.DataGridViewSelectionMode]::FullRowSelect
    $dgv.MultiSelect                 = $false
    $dgv.BorderStyle                 = [System.Windows.Forms.BorderStyle]::FixedSingle
    $dgv.BackgroundColor             = [System.Drawing.Color]::White
    $dgv.GridColor                   = [System.Drawing.Color]::FromArgb(224, 229, 236)
    $dgv.EnableHeadersVisualStyles   = $false
    $dgv.ColumnHeadersHeightSizeMode = [System.Windows.Forms.DataGridViewColumnHeadersHeightSizeMode]::DisableResizing
    $dgv.ColumnHeadersHeight         = 28
    $dgv.ColumnHeadersBorderStyle    = [System.Windows.Forms.DataGridViewHeaderBorderStyle]::Single
    $dgv.CellBorderStyle             = [System.Windows.Forms.DataGridViewCellBorderStyle]::SingleHorizontal
    $dgv.AutoSizeRowsMode            = [System.Windows.Forms.DataGridViewAutoSizeRowsMode]::AllCells

    $dgv.ColumnHeadersDefaultCellStyle.BackColor          = [System.Drawing.Color]::FromArgb(238, 243, 249)
    $dgv.ColumnHeadersDefaultCellStyle.ForeColor          = [System.Drawing.Color]::FromArgb(25, 45, 75)
    $dgv.ColumnHeadersDefaultCellStyle.Font               = $fntHdr
    $dgv.ColumnHeadersDefaultCellStyle.Padding            = New-Object System.Windows.Forms.Padding(4, 0, 4, 0)
    $dgv.DefaultCellStyle.Font                            = $fntCell
    $dgv.DefaultCellStyle.ForeColor                       = [System.Drawing.Color]::FromArgb(30, 35, 42)
    $dgv.DefaultCellStyle.Padding                         = New-Object System.Windows.Forms.Padding(5, 4, 5, 4)
    $dgv.DefaultCellStyle.WrapMode                        = [System.Windows.Forms.DataGridViewTriState]::True
    $dgv.DefaultCellStyle.SelectionBackColor              = [System.Drawing.Color]::FromArgb(232, 242, 254)
    $dgv.DefaultCellStyle.SelectionForeColor              = [System.Drawing.Color]::FromArgb(20, 25, 35)
    $dgv.AlternatingRowsDefaultCellStyle.BackColor        = [System.Drawing.Color]::FromArgb(248, 250, 253)

    $colSvc = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
    $colSvc.HeaderText            = "Service"
    $colSvc.Width                 = 138
    $colSvc.SortMode              = [System.Windows.Forms.DataGridViewColumnSortMode]::NotSortable
    $colSvc.DefaultCellStyle.Font = $fntSvcBold

    $colUse = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
    $colUse.HeaderText    = "Used In / Purpose"
    $colUse.AutoSizeMode  = [System.Windows.Forms.DataGridViewAutoSizeColumnMode]::Fill
    $colUse.MinimumWidth  = 185
    $colUse.SortMode      = [System.Windows.Forms.DataGridViewColumnSortMode]::NotSortable

    $colEp = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
    $colEp.HeaderText = "Endpoints"
    $colEp.Width      = 205
    $colEp.SortMode   = [System.Windows.Forms.DataGridViewColumnSortMode]::NotSortable

    $colUrl = New-Object System.Windows.Forms.DataGridViewLinkColumn
    $colUrl.HeaderText                = "Website"
    $colUrl.Width                     = 175
    $colUrl.SortMode                  = [System.Windows.Forms.DataGridViewColumnSortMode]::NotSortable
    $colUrl.LinkColor                 = [System.Drawing.Color]::RoyalBlue
    $colUrl.ActiveLinkColor           = [System.Drawing.Color]::DarkBlue
    $colUrl.VisitedLinkColor          = [System.Drawing.Color]::RoyalBlue
    $colUrl.TrackVisitedState         = $false
    $colUrl.LinkBehavior              = [System.Windows.Forms.LinkBehavior]::AlwaysUnderline
    $colUrl.UseColumnTextForLinkValue = $false

    [void]$dgv.Columns.Add($colSvc)
    [void]$dgv.Columns.Add($colUse)
    [void]$dgv.Columns.Add($colEp)
    [void]$dgv.Columns.Add($colUrl)

    $publicServices = @(
        @{ Service = "IPinfo";                  Purpose = "WAN IP, ISP, ASN & geo lookup (ISP Gateway, CGNAT, External Port Scan)";          Endpoints = "ipinfo.io/json";                                                        Label = "ipinfo.io";                 Url = "https://ipinfo.io" },
        @{ Service = "Cloudflare";              Purpose = "Public DNS, External Ping, Latency/Jitter, Traceroute, Path MTU, STUN, HTTPS";     Endpoints = "1.1.1.1, cloudflare.com, stun.cloudflare.com:3478";                     Label = "cloudflare.com";            Url = "https://www.cloudflare.com" },
        @{ Service = "Google";                  Purpose = "Public DNS, External Ping, Ports 80/443, HTTPS, VoIP STUN, Cloud Services";        Endpoints = "8.8.8.8, google.com, stun.l.google.com:19302";                          Label = "developers.google.com/dns"; Url = "https://developers.google.com/speed/public-dns" },
        @{ Service = "Microsoft";               Purpose = "Captive Portal NCSI check, M365 Port 443, HTTPS, Cloud Services";                  Endpoints = "msftconnecttest.com, login.microsoftonline.com, microsoft.com, bing.com"; Label = "microsoft.com";             Url = "https://www.microsoft.com" },
        @{ Service = "Quad9";                   Purpose = "Cloud Services Reachability DNS probe";                                            Endpoints = "9.9.9.9";                                                               Label = "quad9.net";                 Url = "https://www.quad9.net" },
        @{ Service = "Cisco OpenDNS";           Purpose = "Cloud Services Reachability DNS probe";                                            Endpoints = "208.67.222.222";                                                        Label = "opendns.com";               Url = "https://www.opendns.com" },
        @{ Service = "Linphone (Belledonne)";   Purpose = "Public VoIP SIP OPTIONS & SIPS TLS (5061) signaling test";                        Endpoints = "sip.linphone.org (_sip._udp / TCP 5061)";                               Label = "linphone.org";              Url = "https://www.linphone.org" },
        @{ Service = "SIP2SIP (AG Projects)";   Purpose = "Public VoIP SIP OPTIONS signaling fallback";                                       Endpoints = "sip2sip.info (_sip._udp)";                                              Label = "sip2sip.info";              Url = "https://sip2sip.info" },
        @{ Service = "iptel.org";               Purpose = "Public VoIP SIP OPTIONS signaling fallback";                                       Endpoints = "iptel.org (_sip._udp)";                                                 Label = "iptel.org";                 Url = "https://www.iptel.org" },
        @{ Service = "BlackBerry VoIP STUN";    Purpose = "Public VoIP STUN NAT mapping fallback";                                            Endpoints = "stun.voip.blackberry.com:3478";                                         Label = "blackberry.com";            Url = "https://www.blackberry.com" },
        @{ Service = "NTP Pool Project";        Purpose = "Cloud Services Reachability NTP endpoint probe";                                   Endpoints = "pool.ntp.org";                                                          Label = "ntppool.org";               Url = "https://www.ntppool.org" },
        @{ Service = "GitHub";                  Purpose = "Cloud Services Reachability & NetDiag repository hosting";                         Endpoints = "github.com";                                                            Label = "github.com";                Url = "https://github.com" },
        @{ Service = "Amazon";                  Purpose = "Cloud Services Reachability probe";                                                Endpoints = "amazon.com";                                                            Label = "amazon.com";                Url = "https://www.amazon.com" },
        @{ Service = "Apple";                   Purpose = "Cloud Services Reachability probe";                                                Endpoints = "apple.com";                                                             Label = "apple.com";                 Url = "https://www.apple.com" },
        @{ Service = "Wikipedia";               Purpose = "Cloud Services Reachability probe";                                                Endpoints = "wikipedia.org";                                                         Label = "wikipedia.org";             Url = "https://www.wikipedia.org" },
        @{ Service = "Meta (Facebook)";         Purpose = "Cloud Services Reachability probe";                                                Endpoints = "facebook.com";                                                          Label = "facebook.com";              Url = "https://www.facebook.com" },
        @{ Service = "X";                       Purpose = "Cloud Services Reachability probe";                                                Endpoints = "x.com";                                                                 Label = "x.com";                     Url = "https://x.com" }
    )

    foreach ($svc in $publicServices) {
        $rowIdx = $dgv.Rows.Add($svc.Service, $svc.Purpose, $svc.Endpoints, $svc.Label)
        $linkCell = $dgv.Rows[$rowIdx].Cells[3]
        $linkCell.Tag         = $svc.Url
        $linkCell.ToolTipText = "Open $($svc.Url)"
    }

    $dgv.Add_CellContentClick({
        param($sender, $e)
        if ($e.RowIndex -ge 0 -and $e.ColumnIndex -eq 3) {
            $cell = $sender.Rows[$e.RowIndex].Cells[3]
            $targetUrl = if ($cell.Tag) { [string]$cell.Tag } else { [string]$cell.Value }
            if ($targetUrl -match '^https?://') {
                Open-NetDiagUrl -Url $targetUrl
            }
        }
    })
    $dgv.Add_CellMouseEnter({
        param($sender, $e)
        if ($e.RowIndex -ge 0 -and $e.ColumnIndex -eq 3) {
            $sender.Cursor = [System.Windows.Forms.Cursors]::Hand
        } else {
            $sender.Cursor = [System.Windows.Forms.Cursors]::Default
        }
    })
    $dgv.Add_CellMouseLeave({
        param($sender, $e)
        $sender.Cursor = [System.Windows.Forms.Cursors]::Default
    })
    $dlg.Controls.Add($dgv)

    $lblNote = New-Object System.Windows.Forms.Label
    $lblNote.Text      = "Click any link in the Website column to open the provider's page in your browser."
    $lblNote.ForeColor = [System.Drawing.Color]::DimGray
    $lblNote.Location  = New-Object System.Drawing.Point(18, 492)
    $lblNote.AutoSize  = $true
    $lblNote.Anchor    = "Bottom, Left"
    $dlg.Controls.Add($lblNote)

    $btnOk = New-Object System.Windows.Forms.Button
    $btnOk.Text         = "OK"
    $btnOk.Location     = New-Object System.Drawing.Point(686, 486)
    $btnOk.Size         = New-Object System.Drawing.Size(80, 28)
    $btnOk.Anchor       = "Bottom, Right"
    $btnOk.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $dlg.AcceptButton   = $btnOk
    $dlg.Controls.Add($btnOk)

    $dlg.Add_Shown({ $dgv.ClearSelection() })

    try {
        [void]$dlg.ShowDialog($form)
    } finally {
        $dlg.Dispose()
        foreach ($f in @($fntTitle, $fntSec, $fntHdr, $fntCell, $fntSvcBold)) {
            try { if ($f) { $f.Dispose() } } catch { }
        }
    }
}

function Show-DonationsDialog {
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text            = "Support Jo-Labs"
    $dlg.Size            = New-Object System.Drawing.Size(380, 170)
    $dlg.FormBorderStyle = "FixedDialog"
    $dlg.MaximizeBox     = $false
    $dlg.MinimizeBox     = $false
    $dlg.StartPosition   = "CenterParent"

    $lblMsg = New-Object System.Windows.Forms.Label
    $lblMsg.Text     = "Support for Jo-Labs is appreciated! Visit our website for updates and support information:"
    $lblMsg.Location = New-Object System.Drawing.Point(18, 16)
    $lblMsg.Size     = New-Object System.Drawing.Size(335, 36)
    $dlg.Controls.Add($lblMsg)

    $lnkSite = New-Object System.Windows.Forms.LinkLabel
    $lnkSite.Text     = "https://jo-labs.net"
    $lnkSite.Location = New-Object System.Drawing.Point(18, 60)
    $lnkSite.AutoSize = $true
    $lnkSite.Font     = New-Object System.Drawing.Font("Segoe UI", 9.5, [System.Drawing.FontStyle]::Bold)
    $lnkSite.Add_LinkClicked({ Open-NetDiagUrl -Url "https://jo-labs.net" })
    $dlg.Controls.Add($lnkSite)

    $btnOk = New-Object System.Windows.Forms.Button
    $btnOk.Text         = "OK"
    $btnOk.Location     = New-Object System.Drawing.Point(272, 92)
    $btnOk.Size         = New-Object System.Drawing.Size(80, 28)
    $btnOk.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $dlg.AcceptButton   = $btnOk
    $dlg.Controls.Add($btnOk)

    [void]$dlg.ShowDialog($form)
    $dlg.Dispose()
}

<#-----------------------------------------Optional Outage Alert Monitor (Issue #14, Beta)----------------------------------------#>
$script:OutageMonitorEnabled = $false
$script:LastNetworkAvailable = $true
$script:TrayIcon             = $null
$script:OutagePopupForm      = $null
$script:OutageTimer          = New-Object System.Windows.Forms.Timer
$script:OutageTimer.Interval = 3000

function Test-NetDiagRealConnectivity {
    # Checks for at least one active (Up) non-virtual-switch network adapter with an IPv4 gateway or valid non-APIPA IPv4.
    # Unlike NetworkInterface.GetIsNetworkAvailable(), this ignores Hyper-V vEthernet / WSL / VMnet / VirtualBox switches
    # so disabling Wi-Fi or unplugging Ethernet on a Hyper-V host immediately triggers an outage alert.
    try {
        $nics = [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()
        foreach ($nic in $nics) {
            if ($nic.OperationalStatus -ne [System.Net.NetworkInformation.OperationalStatus]::Up) { continue }
            if ($nic.NetworkInterfaceType -eq [System.Net.NetworkInformation.NetworkInterfaceType]::Loopback) { continue }
            if ($nic.NetworkInterfaceType -eq [System.Net.NetworkInformation.NetworkInterfaceType]::Tunnel)   { continue }

            $nName = "$($nic.Name)"
            $nDesc = "$($nic.Description)"
            if ($nName -match '^vEthernet\b|VMnet\d+|DockerNAT|WSL|Default Switch') { continue }
            if ($nDesc -match 'Hyper-V Virtual Ethernet|VirtualBox Host-Only|VMware Virtual Ethernet|KM-TEST Loopback|Windows Sandbox|Bluetooth Device') { continue }

            $ipProps = $nic.GetIPProperties()
            if (-not $ipProps) { continue }

            # Prefer checking for an active IPv4 default gateway (most reliable indicator of real LAN/WAN link)
            $hasGw = $false
            foreach ($gw in $ipProps.GatewayAddresses) {
                if ($gw.Address -and $gw.Address.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork) {
                    $gwStr = $gw.Address.ToString()
                    if ($gwStr -and $gwStr -ne "0.0.0.0") {
                        $hasGw = $true
                        break
                    }
                }
            }
            if ($hasGw) { return $true }

            # Fallback: valid non-APIPA, non-loopback IPv4 on a real interface
            foreach ($ua in $ipProps.UnicastAddresses) {
                if ($ua.Address -and $ua.Address.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork) {
                    $ipStr = $ua.Address.ToString()
                    if ($ipStr -and $ipStr -notlike "169.254.*" -and $ipStr -notlike "127.*" -and $ipStr -ne "0.0.0.0") {
                        return $true
                    }
                }
            }
        }
        return $false
    } catch {
        return $true
    }
}

function Show-OutageAlertPopup {
    param([string]$Timestamp)
    try {
        if ($script:OutagePopupForm -and -not $script:OutagePopupForm.IsDisposed) {
            $script:OutagePopupForm.BringToFront()
            return
        }

        $pop = New-Object System.Windows.Forms.Form
        $pop.Text            = "NetDiag Outage Alert"
        $pop.Size            = New-Object System.Drawing.Size(360, 145)
        $pop.FormBorderStyle = "FixedToolWindow"
        $pop.TopMost         = $true
        $pop.ShowInTaskbar   = $true
        $pop.StartPosition   = "Manual"
        $pop.BackColor       = [System.Drawing.Color]::FromArgb(255, 248, 238)
        if ($script:AppIcon) { $pop.Icon = $script:AppIcon }

        $wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
        $pop.Location = New-Object System.Drawing.Point(($wa.Right - $pop.Width - 14), ($wa.Bottom - $pop.Height - 14))

        $lblHdr = New-Object System.Windows.Forms.Label
        $lblHdr.Text      = "Network Disconnected ($Timestamp)"
        $lblHdr.Font      = New-Object System.Drawing.Font("Segoe UI", 9.5, [System.Drawing.FontStyle]::Bold)
        $lblHdr.ForeColor = [System.Drawing.Color]::Firebrick
        $lblHdr.Location  = New-Object System.Drawing.Point(14, 12)
        $lblHdr.AutoSize  = $true
        $pop.Controls.Add($lblHdr)

        $lblBody = New-Object System.Windows.Forms.Label
        $lblBody.Text     = "No active physical/Wi-Fi network adapter or default gateway was detected."
        $lblBody.Location = New-Object System.Drawing.Point(14, 36)
        $lblBody.Size     = New-Object System.Drawing.Size(324, 34)
        $pop.Controls.Add($lblBody)

        $btnDiag = New-Object System.Windows.Forms.Button
        $btnDiag.Text     = "Run Diagnostics"
        $btnDiag.Location = New-Object System.Drawing.Point(14, 76)
        $btnDiag.Size     = New-Object System.Drawing.Size(125, 28)
        $btnDiag.Add_Click({
            $pop.Close()
            $form.WindowState = [System.Windows.Forms.FormWindowState]::Normal
            $form.Activate()
            if (-not $script:RunState.IsRunning) {
                Start-SuiteRun
            }
        })
        $pop.Controls.Add($btnDiag)

        $btnDismiss = New-Object System.Windows.Forms.Button
        $btnDismiss.Text     = "Dismiss"
        $btnDismiss.Location = New-Object System.Drawing.Point(258, 76)
        $btnDismiss.Size     = New-Object System.Drawing.Size(80, 28)
        $btnDismiss.Add_Click({ $pop.Close() })
        $pop.Controls.Add($btnDismiss)

        $pop.Add_FormClosed({ $script:OutagePopupForm = $null })
        $script:OutagePopupForm = $pop
        $pop.Show()
    } catch { }
}

$script:OutageTimer.Add_Tick({
    if (-not $script:OutageMonitorEnabled) { return }
    try {
        $isAvail = Test-NetDiagRealConnectivity
        $nowStr  = Get-Date -Format "HH:mm:ss"

        if ($script:LastNetworkAvailable -and -not $isAvail) {
            if ($script:TrayIcon) {
                $script:TrayIcon.BalloonTipTitle = "NetDiag: Network Disconnected"
                $script:TrayIcon.BalloonTipText  = "Network connectivity was lost at $nowStr. Click here to run NetDiag diagnostics."
                $script:TrayIcon.BalloonTipIcon  = [System.Windows.Forms.ToolTipIcon]::Warning
                $script:TrayIcon.ShowBalloonTip(8000)
            }
            Show-OutageAlertPopup -Timestamp $nowStr
            Write-OutputBox "[$nowStr] Outage Monitor: Network connectivity lost." "DarkOrange"
        } elseif (-not $script:LastNetworkAvailable -and $isAvail) {
            if ($script:OutagePopupForm -and -not $script:OutagePopupForm.IsDisposed) {
                try { $script:OutagePopupForm.Close() } catch { }
            }
            if ($script:TrayIcon) {
                $script:TrayIcon.BalloonTipTitle = "NetDiag: Network Restored"
                $script:TrayIcon.BalloonTipText  = "Network connectivity was restored at $nowStr."
                $script:TrayIcon.BalloonTipIcon  = [System.Windows.Forms.ToolTipIcon]::Info
                $script:TrayIcon.ShowBalloonTip(5000)
            }
            Write-OutputBox "[$nowStr] Outage Monitor: Network connectivity restored." "Green"
        }
        $script:LastNetworkAvailable = $isAvail
    } catch { }
})

function Set-OutageMonitorEnabled {
    param([bool]$Enabled)
    $script:OutageMonitorEnabled = $Enabled
    if ($Enabled) {
        $script:LastNetworkAvailable = Test-NetDiagRealConnectivity
        if (-not $script:TrayIcon) {
            $script:TrayIcon         = New-Object System.Windows.Forms.NotifyIcon
            $script:TrayIcon.Icon    = if ($script:AppIcon) { $script:AppIcon } else { [System.Drawing.SystemIcons]::Information }
            $script:TrayIcon.Text    = "NetDiag v$($script:NetDiagVersion) Outage Monitor"
            $script:TrayIcon.Visible = $true
            $script:TrayIcon.Add_BalloonTipClicked({
                $form.WindowState = [System.Windows.Forms.FormWindowState]::Normal
                $form.Activate()
                if (-not $script:RunState.IsRunning) {
                    Start-SuiteRun
                }
            })
        } else {
            $script:TrayIcon.Visible = $true
        }
        $script:OutageTimer.Start()
        $initState = if ($script:LastNetworkAvailable) { "Online" } else { "Offline" }
        Write-OutputBox "Outage Alert Monitor enabled (checks physical/Wi-Fi adapters every 3s, ignoring virtual switches; current state: $initState)." "Blue"
        if (-not $script:LastNetworkAvailable) {
            Show-OutageAlertPopup -Timestamp (Get-Date -Format "HH:mm:ss")
        }
    } else {
        $script:OutageTimer.Stop()
        if ($script:OutagePopupForm -and -not $script:OutagePopupForm.IsDisposed) {
            try { $script:OutagePopupForm.Close() } catch { }
        }
        if ($script:TrayIcon) {
            $script:TrayIcon.Visible = $false
        }
        Write-OutputBox "Outage Alert Monitor disabled." "Blue"
    }
}

<#-----------------------------------------Menu Bar----------------------------------------#>
$menuStrip = New-Object System.Windows.Forms.MenuStrip
$menuStrip.Dock = "Top"
$menuStrip.ShowItemToolTips = $true

# 1. Advanced Menu
$advancedMenu = New-Object System.Windows.Forms.ToolStripMenuItem
$advancedMenu.Text = "&Advanced"

# 1a. Run All + Advanced Tests
$runAllAdvItem = New-Object System.Windows.Forms.ToolStripMenuItem
$runAllAdvItem.Text        = "Run All + Advanced Tests"
$runAllAdvItem.ToolTipText = "Runs all standard tests plus VoIP (Consistent NAT & SIP ALG), CGNAT, DNS Hijacking, Path MTU, and DHCP Server Tracker."
$runAllAdvItem.Add_Click({ Start-SuiteRun -IncludeAdvanced })
[void]$script:RunControls.Add($runAllAdvItem)

# 1b. Individual Tests submenu (auto-populated from TestRegistry)
$individualTestsMenu = New-Object System.Windows.Forms.ToolStripMenuItem
$individualTestsMenu.Text        = "Individual Tests"
$individualTestsMenu.ToolTipText = "Run any single standard or advanced diagnostic test on its own."

$individualEntries = @($script:TestRegistry | Where-Object { $_.IncludeInIndividual })
$lastGroup = $null
foreach ($entry in $individualEntries) {
    if ($lastGroup -and $entry.Group -ne $lastGroup) {
        $individualTestsMenu.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null
    }
    $lastGroup = $entry.Group

    $testMenuItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $testMenuItem.Text        = $entry.Name
    $testMenuItem.ToolTipText = $entry.Description
    $testMenuItem.Tag         = $entry
    $testMenuItem.Add_Click({
        param($sender, $e)
        Start-SingleTestRun -TestEntry $sender.Tag
    })
    $individualTestsMenu.DropDownItems.Add($testMenuItem) | Out-Null
    [void]$script:RunControls.Add($testMenuItem)
}

# 1c. Network Tools submenu (Issues #5, #7)
$networkToolsMenu = New-Object System.Windows.Forms.ToolStripMenuItem
$networkToolsMenu.Text = "Network Tools"

$customPingItem = New-Object System.Windows.Forms.ToolStripMenuItem
$customPingItem.Text        = "Ping / Connection Test Form..."
$customPingItem.ToolTipText = "Open a form to ping, port-test, or traceroute any custom host or IP."
$customPingItem.Add_Click({ Show-CustomPingForm })
[void]$script:RunControls.Add($customPingItem)

$portScanItem = New-Object System.Windows.Forms.ToolStripMenuItem
$portScanItem.Text        = "External Port Scanner..."
$portScanItem.ToolTipText = "Scan common or custom external TCP ports on your WAN IP or any target host."
$portScanItem.Add_Click({ Show-ExternalPortScanForm })
[void]$script:RunControls.Add($portScanItem)

$networkToolsMenu.DropDownItems.Add($customPingItem) | Out-Null
$networkToolsMenu.DropDownItems.Add($portScanItem)   | Out-Null

# 1d. DHCP & IP Utilities submenu (Issues #1, #6)
$dhcpUtilsMenu = New-Object System.Windows.Forms.ToolStripMenuItem
$dhcpUtilsMenu.Text = "DHCP && IP Utilities"

$switchDhcpItem = New-Object System.Windows.Forms.ToolStripMenuItem
$switchDhcpItem.Text        = "Switch Static IP to DHCP..."
$switchDhcpItem.ToolTipText = "Backs up ipconfig /all and switches static adapter(s) to DHCP (requires Admin)."
$switchDhcpItem.Add_Click({
    $staticAdapters = @(Get-StaticNetworkAdapters)
    $targetAdapters = @()
    $warningMsg     = ""

    if ($staticAdapters.Count -gt 0) {
        $targetAdapters = @($staticAdapters | ForEach-Object { $_.Name })
        $detailLines    = ($staticAdapters | ForEach-Object { " - $($_.Name) [$($_.Status)]: $($_.IPAddresses -join ', ')" }) -join "`n"
        $warningMsg     = "WARNING: The following adapter(s) currently have Static IP / DHCP disabled:`n`n$detailLines`n`nSwitching to DHCP will clear these static settings after backing up 'ipconfig /all' to C:\NetDiag-Backups\."
    } else {
        $upNames = @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq "Up" } | ForEach-Object { $_.Name })
        $targetAdapters = $upNames
        $warningMsg = "No static IPv4 adapters were detected.`n`nDo you still want to reset active adapter(s) ($($upNames -join ', ')) IP & DNS settings to DHCP after backing up 'ipconfig /all'?"
    }

    $confirm = [System.Windows.Forms.MessageBox]::Show(
        $warningMsg,
        "Switch Static IP to DHCP",
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Warning
    )
    if ($confirm -ne [System.Windows.Forms.DialogResult]::Yes) { return }

    Write-OutputBox "Switching adapter(s) to DHCP (backing up ipconfig /all first)..." "Blue"
    $res = Invoke-SwitchStaticToDHCP -AdapterNames $targetAdapters
    if ($res.Success) {
        Write-OutputBox $res.Message "Green"
        [System.Windows.Forms.MessageBox]::Show($res.Message, "Switched to DHCP", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information)
    } else {
        Write-OutputBox "Switch to DHCP failed: $($res.Message)" "Red"
        [System.Windows.Forms.MessageBox]::Show($res.Message, "Switch Static IP to DHCP", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning)
    }
})
[void]$script:RunControls.Add($switchDhcpItem)

$dhcpRenewItem = New-Object System.Windows.Forms.ToolStripMenuItem
$dhcpRenewItem.Text        = "DHCP Release/Renew Stability Check..."
$dhcpRenewItem.ToolTipText = "Releases and renews DHCP leases (1 to 10 cycles) to verify consistent DHCP server, subnet mask, and gateway (skips static NICs)."
$dhcpRenewItem.Add_Click({ Show-DHCPRenewStabilityDialog })
[void]$script:RunControls.Add($dhcpRenewItem)

$dhcpUtilsMenu.DropDownItems.Add($switchDhcpItem) | Out-Null
$dhcpUtilsMenu.DropDownItems.Add($dhcpRenewItem)  | Out-Null

# 1e. Optional Site Devices CSV submenu (Issue #8 - moved under Beta Tests for field testing)
$siteConfigMenu = New-Object System.Windows.Forms.ToolStripMenuItem
$siteConfigMenu.Text = "Site Devices (CSV)"

$configSiteItem = New-Object System.Windows.Forms.ToolStripMenuItem
$configSiteItem.Text        = "Configure && Run Site Devices (CSV)..."
$configSiteItem.ToolTipText = "Opens the Site Devices CSV dialog pre-populated only with verified working local services (run portably, load any CSV, or save to netdiag-site.csv)."
$configSiteItem.Add_Click({ Show-SiteConfigForm })
[void]$script:RunControls.Add($configSiteItem)

$runSiteTestsItem = New-Object System.Windows.Forms.ToolStripMenuItem
$runSiteTestsItem.Text        = "Run Site Devices Test"
$runSiteTestsItem.ToolTipText = "Tests saved netdiag-site.csv targets (or opens the Site Devices CSV dialog if none are saved yet)."
$runSiteTestsItem.Add_Click({
    $sc = Get-NetDiagSiteConfig
    if (-not $sc.Exists -or $sc.CustomTargets.Count -eq 0) {
        Show-SiteConfigForm
        return
    }
    $task = @{ Name = "Site Devices"; Group = "Beta"; Command = "Invoke-SiteTargetsTest" }
    Start-DiagnosticRun `
        -RunTitle "Site Devices" `
        -Phases @(,@($task)) `
        -QueuedCommands @("Invoke-SiteTargetsTest") `
        -TotalTaskCount 1 `
        -UseSharedContext $false
})
[void]$script:RunControls.Add($runSiteTestsItem)

$openSiteCsvItem = New-Object System.Windows.Forms.ToolStripMenuItem
$openSiteCsvItem.Text        = "Edit netdiag-site.csv in Notepad"
$openSiteCsvItem.ToolTipText = "Optional: creates/opens netdiag-site.csv (with only verified working local services, or headers only) in Notepad."
$openSiteCsvItem.Add_Click({
    try {
        $cfgPath = Initialize-NetDiagSiteConfigFile
        Write-OutputBox "Site CSV file: $cfgPath" "Blue"
        Start-Process -FilePath "notepad.exe" -ArgumentList "`"$cfgPath`""
    } catch {
        [System.Windows.Forms.MessageBox]::Show("Could not open site CSV: $($_.Exception.Message)", "Site Config")
    }
})

$siteConfigMenu.DropDownItems.Add($configSiteItem)   | Out-Null
$siteConfigMenu.DropDownItems.Add($runSiteTestsItem) | Out-Null
$siteConfigMenu.DropDownItems.Add($openSiteCsvItem)  | Out-Null

# 1f. Flush DNS Cache
$flushDnsItem = New-Object System.Windows.Forms.ToolStripMenuItem
$flushDnsItem.Text = "Flush DNS Cache"
$flushDnsItem.Add_Click({
    ipconfig /flushdns | Out-Null
    Write-OutputBox "DNS Cache Flushed successfully." "Blue"
})

# 1g. IP Configuration
$ipConfigItem = New-Object System.Windows.Forms.ToolStripMenuItem
$ipConfigItem.Text = "IP Configuration"
$ipConfigItem.Add_Click({
    $task = @{ Name = "IP Configuration"; Group = "Utility"; Command = "Invoke-IPConfigTask" }
    Start-DiagnosticRun `
        -RunTitle "IP Configuration" `
        -Phases @(,@($task)) `
        -QueuedCommands @() `
        -TotalTaskCount 1 `
        -UseSharedContext $false
})
[void]$script:RunControls.Add($ipConfigItem)

# 1h. Max Threads submenu
$threadsMenu = New-Object System.Windows.Forms.ToolStripMenuItem
$threadsMenu.Text = "Max Threads"
$threadChoices = @((@(4, 8, 12, 16) + @($script:DefaultMaxThreads)) | Select-Object -Unique | Sort-Object)
$script:ThreadMenuItems = @()
foreach ($tc in $threadChoices) {
    $item = New-Object System.Windows.Forms.ToolStripMenuItem
    $item.Text    = if ($tc -eq $script:DefaultMaxThreads) { "$tc Threads (Default)" } else { "$tc Threads" }
    $item.Tag     = $tc
    $item.Checked = ($tc -eq $script:MaxThreads)
    $item.Add_Click({
        param($sender, $e)
        if ($script:RunState.IsRunning) {
            [System.Windows.Forms.MessageBox]::Show("Wait for active tests to finish before changing thread count.", "Max Threads")
            return
        }
        $newCount = [int]$sender.Tag
        Initialize-RunspacePool -MaxThreads $newCount
        foreach ($mi in $script:ThreadMenuItems) {
            $mi.Checked = ([int]$mi.Tag -eq $newCount)
        }
        Update-Progress -Value 0 -StatusText "Idle (Threads: $newCount)"
        Write-OutputBox "Thread pool resized to $newCount concurrent worker threads." "Blue"
    })
    $threadsMenu.DropDownItems.Add($item) | Out-Null
    $script:ThreadMenuItems += $item
}

# 1i. Optional Outage Alert Monitor toggle (Issue #14 - moved under Beta Tests for field testing)
$outageMonitorItem = New-Object System.Windows.Forms.ToolStripMenuItem
$outageMonitorItem.Text        = "Outage Alert Monitor (Notify on Disconnect)"
$outageMonitorItem.ToolTipText = "Monitors physical/Wi-Fi connectivity every 3s (ignoring Hyper-V/virtual switches) and displays a clickable alert popup + tray notification on disconnect."
$outageMonitorItem.Checked     = $false
$outageMonitorItem.Add_Click({
    param($sender, $e)
    $nextState = (-not $script:OutageMonitorEnabled)
    $sender.Checked = $nextState
    Set-OutageMonitorEnabled -Enabled $nextState
})

# 1j. Admin-Only Beta Tests submenu (LLDP/LLDP-MED/CDP, LAN Switch Discovery, Network Tools, Outage Alert Monitor)
$betaTestsMenu = New-Object System.Windows.Forms.ToolStripMenuItem
$betaTestsMenu.Text        = "Beta Tests (Admin)"
$betaTestsMenu.ToolTipText = "Field-testing features visible only when NetDiag is run as Administrator."

$betaLldpItem = New-Object System.Windows.Forms.ToolStripMenuItem
$betaLldpItem.Text        = "Discover Connected Switch (LLDP / LLDP-MED / CDP)"
$betaLldpItem.ToolTipText = "Captures L2 LLDP, LLDP-MED (Voice VLAN & PoE), and Cisco CDP advertisements on wired Ethernet (~33-64s; cancelable)."
$betaLldpItem.Add_Click({
    $task = @{ Name = "Switch Discovery (LLDP/CDP)"; Group = "Beta"; Command = "Invoke-SwitchLLDPTest" }
    Start-DiagnosticRun `
        -RunTitle "Switch Discovery (LLDP/CDP)" `
        -HeaderText "=== [BETA] Listening for LLDP / LLDP-MED / CDP Switch Advertisements (~33-64s; click Cancel to stop early) ===" `
        -Phases @(,@($task)) `
        -QueuedCommands @("Invoke-SwitchLLDPTest") `
        -TotalTaskCount 1 `
        -UseSharedContext $true
})
[void]$script:RunControls.Add($betaLldpItem)

$betaLanSwitchItem = New-Object System.Windows.Forms.ToolStripMenuItem
$betaLanSwitchItem.Text        = "Discover LAN Switches && Network Gear"
$betaLanSwitchItem.ToolTipText = "Fast parallel LAN scan combining Ubiquiti UDP 10001, SSDP, /24 ARP OUI vendor fingerprinting, and TLS/SSH banners."
$betaLanSwitchItem.Add_Click({
    $task = @{ Name = "LAN Switch Discovery"; Group = "Beta"; Command = "Invoke-LANSwitchDiscoveryTest" }
    Start-DiagnosticRun `
        -RunTitle "LAN Switch Discovery" `
        -HeaderText "=== [BETA] Scanning Local Network for Switches & Network Gear ===" `
        -Phases @(,@($task)) `
        -QueuedCommands @("Invoke-LANSwitchDiscoveryTest") `
        -TotalTaskCount 1 `
        -UseSharedContext $false
})
[void]$script:RunControls.Add($betaLanSwitchItem)

$betaTestsMenu.DropDownItems.Add($betaLldpItem)      | Out-Null
$betaTestsMenu.DropDownItems.Add($betaLanSwitchItem) | Out-Null
$betaTestsMenu.DropDownItems.Add($siteConfigMenu)    | Out-Null
$betaTestsMenu.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null
$betaTestsMenu.DropDownItems.Add($networkToolsMenu)  | Out-Null
$betaTestsMenu.DropDownItems.Add($outageMonitorItem) | Out-Null

$advancedMenu.DropDownItems.Add($runAllAdvItem)       | Out-Null
$advancedMenu.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null
$advancedMenu.DropDownItems.Add($individualTestsMenu) | Out-Null
$advancedMenu.DropDownItems.Add($dhcpUtilsMenu)       | Out-Null
if ($script:IsRunningAsAdmin) {
    $advancedMenu.DropDownItems.Add($betaTestsMenu)   | Out-Null
}
$advancedMenu.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null
$advancedMenu.DropDownItems.Add($flushDnsItem)        | Out-Null
$advancedMenu.DropDownItems.Add($ipConfigItem)        | Out-Null
$advancedMenu.DropDownItems.Add($threadsMenu)         | Out-Null

# 1j. Conditional Install NetDiag menu item (ONLY displayed if NetDiag is NOT installed)
$script:InstallSeparator = New-Object System.Windows.Forms.ToolStripSeparator
$script:InstallMenuItem  = New-Object System.Windows.Forms.ToolStripMenuItem
$script:InstallMenuItem.Text        = "Install NetDiag..."
$script:InstallMenuItem.ToolTipText = "Install NetDiag v$($script:NetDiagVersion) to Program Files with a Start Menu shortcut (requires Administrator)."

function Update-InstallMenuVisibility {
    $status = Test-NetDiagInstalled -Version $script:NetDiagVersion
    $showInstall = (-not $status.IsInstalled)
    $script:InstallSeparator.Visible = $showInstall
    $script:InstallMenuItem.Visible  = $showInstall
}

$script:InstallMenuItem.Add_Click({
    $cfg       = Get-NetDiagInstallConfig -Version $script:NetDiagVersion
    $sourceExe = Resolve-NetDiagSourceExe -Version $script:NetDiagVersion -ScriptRoot $script:SourceRoot
    $sourceMsg = if ($sourceExe) {
        "Install source: $sourceExe"
    } else {
        "Install source: $($cfg.DownloadUrl)"
    }

    $confirm = [System.Windows.Forms.MessageBox]::Show(
        "Install NetDiag v$($script:NetDiagVersion) to:`n$($cfg.InstallDir)`n`n$sourceMsg`n`nThis will add a Start Menu shortcut and an Add/Remove Programs entry (Administrator approval required).",
        "Install NetDiag",
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Question
    )
    if ($confirm -ne [System.Windows.Forms.DialogResult]::Yes) { return }

    Write-OutputBox "Starting NetDiag v$($script:NetDiagVersion) installation..." "Blue"
    Update-Progress -Value 50 -StatusText "Installing NetDiag v$($script:NetDiagVersion)..."

    $installResult = Invoke-NetDiagInstall -Version $script:NetDiagVersion -SourceExePath $sourceExe
    Update-InstallMenuVisibility

    if ($installResult.Success) {
        Write-OutputBox $installResult.Message "Green"
        Update-Progress -Value 100 -StatusText "Installation Complete (Threads: $($script:MaxThreads))"
        [System.Windows.Forms.MessageBox]::Show($installResult.Message, "NetDiag Installed", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information)
    } else {
        Write-OutputBox "Installation failed: $($installResult.Message)" "Red"
        Update-Progress -Value 0 -StatusText "Idle (Threads: $($script:MaxThreads))"
        [System.Windows.Forms.MessageBox]::Show("Installation did not complete:`n$($installResult.Message)", "Install NetDiag", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning)
    }
})

$advancedMenu.DropDownItems.Add($script:InstallSeparator) | Out-Null
$advancedMenu.DropDownItems.Add($script:InstallMenuItem)  | Out-Null
Update-InstallMenuVisibility

# 2. View Menu (Unified Live Status Sidebar + Pop-Out Window)
$viewMenu = New-Object System.Windows.Forms.ToolStripMenuItem
$viewMenu.Text = "&View"

$script:ViewStatusMenuItem = New-Object System.Windows.Forms.ToolStripMenuItem
$script:ViewStatusMenuItem.Text    = "Live Status Sidebar"
$script:ViewStatusMenuItem.Checked = $false
$script:ViewStatusMenuItem.Add_Click({
    Set-StatusDrawerVisible -Show (-not $script:DrawerOpen) -FromUser $true
})

$viewPopOutItem = New-Object System.Windows.Forms.ToolStripMenuItem
$viewPopOutItem.Text        = "Pop Out Live Status && Tests Window"
$viewPopOutItem.ToolTipText = "Opens Live Status & clickable test buttons in a separate floating window beside NetDiag."
$viewPopOutItem.Add_Click({ Show-IndividualTestsWindow })

$viewMenu.DropDownItems.Add($script:ViewStatusMenuItem) | Out-Null
$viewMenu.DropDownItems.Add($viewPopOutItem)            | Out-Null

# 3. Credits Menu (clickable website links)
$creditsMenu = New-Object System.Windows.Forms.ToolStripMenuItem
$creditsMenu.Text = "&Credits"
$creditsMenu.Add_Click({ Show-CreditsDialog })

# 4. Donations Menu (clickable website link)
$donationsMenu = New-Object System.Windows.Forms.ToolStripMenuItem
$donationsMenu.Text = "&Donations"
$donationsMenu.Add_Click({ Show-DonationsDialog })

# 5. Help Menu (opens GitHub Issues page)
$helpMenu = New-Object System.Windows.Forms.ToolStripMenuItem
$helpMenu.Text        = "&Help"
$helpMenu.ToolTipText = "Report an issue, request a feature, or get help on GitHub Issues (https://github.com/Jonathan-Bullock/Net-Diag/issues)."
$helpMenu.Add_Click({ Open-NetDiagUrl -Url "https://github.com/Jonathan-Bullock/Net-Diag/issues" })

$menuStrip.Items.Add($advancedMenu)  | Out-Null
$menuStrip.Items.Add($viewMenu)      | Out-Null
$menuStrip.Items.Add($creditsMenu)   | Out-Null
$menuStrip.Items.Add($donationsMenu) | Out-Null
$menuStrip.Items.Add($helpMenu)      | Out-Null
$form.MainMenuStrip = $menuStrip

# Dock order matters in WinForms: Fill first, then Right drawer, then Top menu strip
$form.Controls.Add($mainPanel)
$form.Controls.Add($statusDrawerPanel)
$form.Controls.Add($menuStrip)

<#-----------------------------------------Main Buttons----------------------------------------#>
$tests = @(
    @{ Name = "Data Link"; Func = { Start-PhysicalLinkRun }; Description = "Checks adapter link/Wi-Fi signal, DHCP health, public IP on local NIC, and static overrides." },
    @{ Name = "DNS";           Func = { Start-DNSRun };          Description = "Runs interface DNS, local/AD DNS (with loopback & hosts checks), and fast public DNS resolution." },
    @{ Name = "GateWay";       Func = { Start-GateWayRun };      Description = "Checks data link, then runs local/ISP gateway ping, LAN vs WAN jitter burst, and 3-pass parallel PathPing." },
    @{ Name = "External";      Func = { Start-ExternalRun };     Description = "Tests external ping, ports (80/443/53/M365), HTTP/captive portal/proxy/VPN, and 15 cloud services." }
)

foreach ($test in $tests) {
    $button = New-Object System.Windows.Forms.Button
    $button.Size = New-Object System.Drawing.Size(130, 35)
    $button.Text = $test.Name
    $button.TextAlign = "MiddleCenter"
    $button.Add_Click($test.Func)
    $buttonPanel.Controls.Add($button)
    $toolTip.SetToolTip($button, $test.Description)
    [void]$script:RunControls.Add($button)
}

# Run All Tests button (Standard tier - fast & zero disk footprint)
$runAllButton = New-Object System.Windows.Forms.Button
$runAllButton.Size = New-Object System.Drawing.Size(130, 35)
$runAllButton.Text = "Run All Tests"
$runAllButton.TextAlign = "MiddleCenter"
$runAllButton.Add_Click({ Start-SuiteRun })
$buttonPanel.Controls.Add($runAllButton)
$toolTip.SetToolTip($runAllButton, "Runs all standard diagnostic tests using phased shared-context multi-threading. (See Advanced -> Run All + Advanced Tests for VoIP/CGNAT/DNS Hijacking.)")
[void]$script:RunControls.Add($runAllButton)

# Cancel Tests button
$script:CancelButton = New-Object System.Windows.Forms.Button
$script:CancelButton.Size = New-Object System.Drawing.Size(130, 35)
$script:CancelButton.Text = "Cancel Tests"
$script:CancelButton.TextAlign = "MiddleCenter"
$script:CancelButton.Enabled = $false
$script:CancelButton.Add_Click({ Stop-DiagnosticRun })
$buttonPanel.Controls.Add($script:CancelButton)
$toolTip.SetToolTip($script:CancelButton, "Cancels currently running background diagnostic tests.")

# Clear Output button
$clearButton = New-Object System.Windows.Forms.Button
$clearButton.Size = New-Object System.Drawing.Size(130, 35)
$clearButton.Text = "Clear Output"
$clearButton.TextAlign = "MiddleCenter"
$clearButton.Add_Click({
    $outputBox.Clear()
    if (-not $script:RunState.IsRunning) {
        foreach ($cmdKey in $script:StatusRowByKey.Keys) {
            Set-TestRowState -Command $cmdKey -StateText "Idle" -TimeText "-" -Color ([System.Drawing.Color]::DimGray)
        }
        Reset-DiagramState
        Update-Progress -Value 0 -StatusText "Idle (Threads: $($script:MaxThreads))"
    }
})
$buttonPanel.Controls.Add($clearButton)
$toolTip.SetToolTip($clearButton, "Clears the diagnostic output window and resets live status indicators & network diagram.")

# Unified Live Status & Quick-Run drawer toggle button
$script:ToggleDrawerButton = New-Object System.Windows.Forms.Button
$script:ToggleDrawerButton.Size = New-Object System.Drawing.Size(130, 35)
$script:ToggleDrawerButton.Text = "Live Status >>"
$script:ToggleDrawerButton.TextAlign = "MiddleCenter"
$script:ToggleDrawerButton.Add_Click({
    Set-StatusDrawerVisible -Show (-not $script:DrawerOpen) -FromUser $true
})
$buttonPanel.Controls.Add($script:ToggleDrawerButton)
$toolTip.SetToolTip($script:ToggleDrawerButton, "Opens or collapses the right-side Live Status sidebar with clickable individual test buttons, Re-Run, and Pop Out.")

<#-----------------------------------------Lifecycle & Startup----------------------------------------#>
# Pre-warm the RunspacePool on startup so the first button click executes immediately
Initialize-RunspacePool -MaxThreads $script:MaxThreads

# Cleanly stop background jobs, timers, tray icon, pop-out window, cached fonts, and RunspacePool on window close
$form.Add_FormClosed({
    $wasRunning = $script:RunState.IsRunning
    try { Stop-DiagnosticRun } catch { }
    try { [void](Invoke-OrphanedTaskCleanup -WasCancelled:$wasRunning -OnExit) } catch { }
    try { $script:UiTimer.Stop(); $script:UiTimer.Dispose() } catch { }
    try { $script:OutageTimer.Stop(); $script:OutageTimer.Dispose() } catch { }
    try { if ($script:TrayIcon) { $script:TrayIcon.Visible = $false; $script:TrayIcon.Dispose() } } catch { }
    try { if ($script:PopOutForm -and -not $script:PopOutForm.IsDisposed) { $script:PopOutForm.Close() } } catch { }
    try { if ($script:OutagePopupForm -and -not $script:OutagePopupForm.IsDisposed) { $script:OutagePopupForm.Close() } } catch { }
    foreach ($fnt in @($script:FontRegular, $script:FontBold, $script:FontUnderline, $script:FontBoldUnderline, $script:DiagramTitleFont, $script:DiagramSubFont)) {
        try { if ($fnt) { $fnt.Dispose() } } catch { }
    }
    try { if ($script:AppIcon) { $script:AppIcon.Dispose() } } catch { }
    Close-RunspacePool -Async:$wasRunning
})

# Show the form
[void]$form.ShowDialog()
