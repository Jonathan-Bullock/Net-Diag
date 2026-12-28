# NetDiag v17.1 - Multi-Threaded Modular Network Diagnostics Tool
# Compatible with Windows PowerShell 5.1, PowerShell 7+, and PS2EXE
# 100% portable as a single file (no external .json files required).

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
    "Get-NetDiagSiteConfig",
    "Get-DiscoveredSiteTargets",
    "Save-NetDiagSiteConfig",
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

$form = New-Object System.Windows.Forms.Form
$form.Text = "Network Diagnostics Tool v$($script:NetDiagVersion) (Multi-Threaded)"
$form.Size = New-Object System.Drawing.Size($script:BaseFormWidth, $script:BaseFormHeight)
$form.MinimumSize = New-Object System.Drawing.Size($script:BaseFormWidth, $script:BaseFormHeight)
$form.StartPosition = "CenterScreen"

# Main left panel (fills available space left of the collapsible drawer)
$mainPanel = New-Object System.Windows.Forms.Panel
$mainPanel.Dock = "Fill"
$mainPanel.Size = New-Object System.Drawing.Size(604, 672)

# Output RichTextBox (color-coded with Bold & Underline support)
$outputBox = New-Object System.Windows.Forms.RichTextBox
$outputBox.Location = New-Object System.Drawing.Point(10, 10)
$outputBox.Size = New-Object System.Drawing.Size(584, 342)
$outputBox.Multiline = $true
$outputBox.ScrollBars = "Vertical"
$outputBox.ReadOnly = $true
$outputBox.Anchor = "Top,Left,Right,Bottom"
$outputBox.Font = $script:FontRegular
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
    "Invoke-DHCPServerTrackerTest"     = "PC"
    "Invoke-DHCPRenewConsistencyTest"  = "PC"
    "Invoke-LocalGatewayPingTest"      = "Gateway"
    "Invoke-LatencyJitterTest"         = "Gateway"
    "Invoke-SiteTargetsTest"           = "Gateway"
    "Invoke-DNSServersPerInterfaceTest" = "DNS"
    "Invoke-LocalDNSTest"              = "DNS"
    "Invoke-PublicDNSTest"             = "DNS"
    "Invoke-DNSHijackingTest"          = "DNS"
    "Invoke-ISPGatewayPingTest"        = "ISP"
    "Invoke-TraceRouteTest"            = "ISP"
    "Invoke-CGNATTest"                 = "ISP"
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
        $key   = $script:DiagramNodeOrder[$i]
        $state = $nodeStates[$i]
        $col   = Get-DiagramStateColor -State $state
        $cx    = [int]$nodeCenters[$i]
        $cy    = $centerY

        $bgColor = switch ($state) {
            "Running" { [System.Drawing.Color]::FromArgb(232, 240, 254) }
            "Passed"  { [System.Drawing.Color]::FromArgb(232, 248, 236) }
            "Warn"    { [System.Drawing.Color]::FromArgb(255, 244, 229) }
            "Failed"  { [System.Drawing.Color]::FromArgb(253, 234, 234) }
            default   { [System.Drawing.Color]::White }
        }

        $circleBrush = New-Object System.Drawing.SolidBrush($bgColor)
        $circlePen   = New-Object System.Drawing.Pen($col, 2)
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
$creditLink.Text = "jo-labs.tech"
$creditLink.AutoSize = $true
$creditLink.Location = New-Object System.Drawing.Point(515, 651)
$creditLink.Anchor = "Bottom,Right"
$creditLink.Add_LinkClicked({ Open-NetDiagUrl -Url "https://jo-labs.tech" })
$mainPanel.Controls.Add($creditLink)

# ToolTip configuration
$toolTip = New-Object System.Windows.Forms.ToolTip
$toolTip.AutoPopDelay = 5000
$toolTip.InitialDelay = 500
$toolTip.ReshowDelay  = 500
$toolTip.ShowAlways   = $true
$toolTip.SetToolTip($creditLink, "Visit https://jo-labs.tech")
$toolTip.SetToolTip($diagramPanel, "Live network path status (updates automatically as diagnostics run)")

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
    $groups      = @("Physical Link", "GateWay", "DNS", "External", "Advanced")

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

    if (-not $script:RunspacePool) {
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

function Stop-DiagnosticRun {
    if (-not $script:RunState.IsRunning) { return }

    if ($script:RunState.CancelFlag) {
        $script:RunState.CancelFlag.Cancelled = $true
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

    if ($wasCancelled) {
        foreach ($cmdKey in $script:StatusRowByKey.Keys) {
            $curState = $script:StatusRowByKey[$cmdKey].State
            if ($curState -eq "Queued" -or $curState -eq "Cancelling" -or $curState -eq "Running...") {
                Set-TestRowState -Command $cmdKey -StateText "Cancelled" -TimeText "-" -Color ([System.Drawing.Color]::DarkOrange)
                Update-DiagramCommandState -Command $cmdKey -State "Idle"
            }
        }
        Write-OutputBox "`r`n=== $($script:RunState.RunTitle) Cancelled (${elapsedSec}s) ===`r`n" "DarkOrange"
        Update-Progress -Value 0 -StatusText "Cancelled (Threads: $($script:MaxThreads))"
        return
    }

    if ($script:RunState.ShowSummaryDialog) {
        $summary    = "`r`n=== Test Summary (Completed in ${elapsedSec}s) ===`r`n"
        $groupOrder = @("Physical Link", "GateWay", "DNS", "External", "Advanced")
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
}

$script:UiTimer.Add_Tick({
    if (-not $script:RunState.IsRunning) {
        $script:UiTimer.Stop()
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
        @{ Name = "Physical Link";    Group = "Physical Link"; Command = "Invoke-PhysicalLinkTest" },
        @{ Name = "DHCP & IP Health"; Group = "Physical Link"; Command = "Invoke-DHCPAndIPHealthTest" }
    )
    Start-DiagnosticRun `
        -RunTitle "Physical Link & DHCP Tests" `
        -HeaderText "=== Running Physical Link & DHCP Tests (Parallel) ===" `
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
    $p1 = @(@{ Name = "Physical Link"; Group = "Physical Link"; Command = "Invoke-PhysicalLinkTest" })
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

function Start-SuiteRun {
    param([switch]$IncludeAdvanced)

    $selected = if ($IncludeAdvanced) {
        $list = @($script:TestRegistry | Where-Object { $_.IncludeInAdvancedSuite })
        # Only include Site Devices if user actually placed a netdiag-site.json file
        $siteCfg = Get-NetDiagSiteConfig
        if ($siteCfg.Exists -and $siteCfg.CustomTargets.Count -gt 0) {
            $siteEntry = $script:TestRegistry | Where-Object { $_.Id -eq "SiteTargets" } | Select-Object -First 1
            if ($siteEntry) { $list += $siteEntry }
        }
        $list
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
        Group      = "Physical Link"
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
    $siteCfg   = Get-NetDiagSiteConfig
    $usingAuto = $false
    $targets   = @()
    if ($siteCfg.Exists -and $siteCfg.CustomTargets -and $siteCfg.CustomTargets.Count -gt 0) {
        $targets = @($siteCfg.CustomTargets)
    } else {
        $targets   = @(Get-DiscoveredSiteTargets)
        $usingAuto = $true
    }

    $defaultSiteName = $siteCfg.SiteName
    if ($usingAuto -and ($defaultSiteName -eq "Default Site" -or [string]::IsNullOrWhiteSpace($defaultSiteName))) {
        try {
            $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction SilentlyContinue
            if ($cs -and $cs.Domain -and $cs.Domain -ne "WORKGROUP") {
                $defaultSiteName = $cs.Domain
            } else {
                $defaultSiteName = "$env:COMPUTERNAME Local Site"
            }
        } catch {
            $defaultSiteName = "Local Site"
        }
    }

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text            = "Site Config & Device Targets"
    $dlg.Size            = New-Object System.Drawing.Size(600, 445)
    $dlg.MinimumSize     = New-Object System.Drawing.Size(560, 400)
    $dlg.FormBorderStyle = "Sizable"
    $dlg.StartPosition   = "CenterParent"

    $lblBanner = New-Object System.Windows.Forms.Label
    $lblBanner.Location  = New-Object System.Drawing.Point(14, 10)
    $lblBanner.Size      = New-Object System.Drawing.Size(556, 30)
    $lblBanner.Anchor    = "Top,Left,Right"
    $lblBanner.ForeColor = if ($usingAuto) { [System.Drawing.Color]::DarkSlateBlue } else { [System.Drawing.Color]::ForestGreen }
    $lblBanner.Text      = if ($usingAuto) {
        "Pre-populated with auto-discovered local devices in priority order (Gateway, DNS, AD DC, DHCP). Edit or reorder rows, then run portably or optionally save."
    } else {
        "Loaded saved site config: $($siteCfg.ConfigPath)"
    }
    $dlg.Controls.Add($lblBanner)

    $lblSite = New-Object System.Windows.Forms.Label
    $lblSite.Text     = "Site Name:"
    $lblSite.Location = New-Object System.Drawing.Point(14, 48)
    $lblSite.AutoSize = $true
    $dlg.Controls.Add($lblSite)

    $txtSite = New-Object System.Windows.Forms.TextBox
    $txtSite.Location = New-Object System.Drawing.Point(92, 45)
    $txtSite.Size     = New-Object System.Drawing.Size(195, 22)
    $txtSite.Text     = $defaultSiteName
    $dlg.Controls.Add($txtSite)

    $lblSip = New-Object System.Windows.Forms.Label
    $lblSip.Text     = "VoIP SIP Server (opt.):"
    $lblSip.Location = New-Object System.Drawing.Point(298, 48)
    $lblSip.AutoSize = $true
    $dlg.Controls.Add($lblSip)

    $txtSip = New-Object System.Windows.Forms.TextBox
    $txtSip.Location = New-Object System.Drawing.Point(425, 45)
    $txtSip.Size     = New-Object System.Drawing.Size(145, 22)
    $txtSip.Anchor   = "Top,Left,Right"
    $txtSip.Text     = if ($siteCfg.VoipSipServer) { $siteCfg.VoipSipServer } else { "" }
    $dlg.Controls.Add($txtSip)

    $grid = New-Object System.Windows.Forms.DataGridView
    $grid.Location                  = New-Object System.Drawing.Point(14, 78)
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

    # Side reorder & rediscover buttons
    $btnUp = New-Object System.Windows.Forms.Button
    $btnUp.Text     = "Move Up"
    $btnUp.Location = New-Object System.Drawing.Point(492, 78)
    $btnUp.Size     = New-Object System.Drawing.Size(78, 28)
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
    $btnDown.Location = New-Object System.Drawing.Point(492, 112)
    $btnDown.Size     = New-Object System.Drawing.Size(78, 28)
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
    $btnRediscover.Location = New-Object System.Drawing.Point(492, 154)
    $btnRediscover.Size     = New-Object System.Drawing.Size(78, 28)
    $btnRediscover.Anchor   = "Top,Right"
    $btnRediscover.Add_Click({
        $fresh = @(Get-DiscoveredSiteTargets)
        $grid.Rows.Clear()
        foreach ($ft in $fresh) {
            [void]$grid.Rows.Add("$($ft.Name)", "$($ft.Host)", "$([int]$ft.Port)")
        }
        $lblBanner.ForeColor = [System.Drawing.Color]::DarkSlateBlue
        $lblBanner.Text = "Rediscovered $($fresh.Count) local device(s) in priority order."
    })
    $dlg.Controls.Add($btnRediscover)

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
    $btnRunPortable.Location = New-Object System.Drawing.Point(14, 356)
    $btnRunPortable.Size     = New-Object System.Drawing.Size(185, 30)
    $btnRunPortable.Anchor   = "Bottom,Left"
    $btnRunPortable.Add_Click({
        $parsed = @(& $readGridTargets)
        if ($parsed.Count -eq 0) {
            [System.Windows.Forms.MessageBox]::Show("Add at least one target Host/IP to test.", "Site Config")
            return
        }
        $script:SiteDlgTargets = $parsed
        $script:SiteDlgName    = $txtSite.Text.Trim()
        $script:SiteDlgAction  = "Run"
        $dlg.DialogResult      = [System.Windows.Forms.DialogResult]::OK
        $dlg.Close()
    })
    $dlg.Controls.Add($btnRunPortable)

    $btnSave = New-Object System.Windows.Forms.Button
    $btnSave.Text     = "Save netdiag-site.json"
    $btnSave.Location = New-Object System.Drawing.Point(208, 356)
    $btnSave.Size     = New-Object System.Drawing.Size(155, 30)
    $btnSave.Anchor   = "Bottom,Left"
    $btnSave.Add_Click({
        $parsed = @(& $readGridTargets)
        try {
            $savedPath = Save-NetDiagSiteConfig `
                -SiteName $txtSite.Text.Trim() `
                -CustomTargets $parsed `
                -ExternalScanPorts $siteCfg.ExternalScanPorts `
                -VoipSipServer $txtSip.Text.Trim() `
                -DhcpBaselinePath $siteCfg.DhcpBaselinePath
            $lblBanner.ForeColor = [System.Drawing.Color]::ForestGreen
            $lblBanner.Text = "Saved site config to: $savedPath"
            Write-OutputBox "Saved site config to: $savedPath" "Blue"
        } catch {
            [System.Windows.Forms.MessageBox]::Show("Failed to save site config: $($_.Exception.Message)", "Site Config")
        }
    })
    $dlg.Controls.Add($btnSave)

    $btnClose = New-Object System.Windows.Forms.Button
    $btnClose.Text         = "Close"
    $btnClose.Location     = New-Object System.Drawing.Point(490, 356)
    $btnClose.Size         = New-Object System.Drawing.Size(80, 30)
    $btnClose.Anchor       = "Bottom,Right"
    $btnClose.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dlg.CancelButton      = $btnClose
    $dlg.Controls.Add($btnClose)

    [void]$dlg.ShowDialog($form)
    $dlg.Dispose()

    if ($script:SiteDlgAction -eq "Run" -and $script:SiteDlgTargets.Count -gt 0) {
        $sn   = if ($script:SiteDlgName) { $script:SiteDlgName } else { "Site Devices" }
        $task = @{
            Name       = "Site Devices"
            Group      = "Advanced"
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

function Show-CreditsDialog {
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text            = "About NetDiag"
    $dlg.Size            = New-Object System.Drawing.Size(400, 235)
    $dlg.FormBorderStyle = "FixedDialog"
    $dlg.MaximizeBox     = $false
    $dlg.MinimizeBox     = $false
    $dlg.StartPosition   = "CenterParent"

    $lblTitle = New-Object System.Windows.Forms.Label
    $lblTitle.Text     = "NetDiag v$($script:NetDiagVersion) (Multi-Threaded)"
    $lblTitle.Font     = New-Object System.Drawing.Font("Segoe UI", 11, [System.Drawing.FontStyle]::Bold)
    $lblTitle.Location = New-Object System.Drawing.Point(18, 16)
    $lblTitle.AutoSize = $true
    $dlg.Controls.Add($lblTitle)

    $lblDev = New-Object System.Windows.Forms.Label
    $lblDev.Text     = "Developed by Jo-Labs"
    $lblDev.Location = New-Object System.Drawing.Point(18, 46)
    $lblDev.AutoSize = $true
    $dlg.Controls.Add($lblDev)

    $lblWebPrefix = New-Object System.Windows.Forms.Label
    $lblWebPrefix.Text     = "Website:"
    $lblWebPrefix.Location = New-Object System.Drawing.Point(18, 72)
    $lblWebPrefix.AutoSize = $true
    $dlg.Controls.Add($lblWebPrefix)

    $lnkWeb = New-Object System.Windows.Forms.LinkLabel
    $lnkWeb.Text     = "https://jo-labs.tech"
    $lnkWeb.Location = New-Object System.Drawing.Point(78, 72)
    $lnkWeb.AutoSize = $true
    $lnkWeb.Add_LinkClicked({ Open-NetDiagUrl -Url "https://jo-labs.tech" })
    $dlg.Controls.Add($lnkWeb)

    $lblRepoPrefix = New-Object System.Windows.Forms.Label
    $lblRepoPrefix.Text     = "GitHub:"
    $lblRepoPrefix.Location = New-Object System.Drawing.Point(18, 96)
    $lblRepoPrefix.AutoSize = $true
    $dlg.Controls.Add($lblRepoPrefix)

    $lnkRepo = New-Object System.Windows.Forms.LinkLabel
    $lnkRepo.Text     = "https://github.com/Jonathan-Bullock/Net-Diag"
    $lnkRepo.Location = New-Object System.Drawing.Point(78, 96)
    $lnkRepo.AutoSize = $true
    $lnkRepo.Add_LinkClicked({ Open-NetDiagUrl -Url "https://github.com/Jonathan-Bullock/Net-Diag" })
    $dlg.Controls.Add($lnkRepo)

    $lblWanPrefix = New-Object System.Windows.Forms.Label
    $lblWanPrefix.Text     = "WAN IP Resolution:"
    $lblWanPrefix.Location = New-Object System.Drawing.Point(18, 126)
    $lblWanPrefix.AutoSize = $true
    $dlg.Controls.Add($lblWanPrefix)

    $lnkIpInfo = New-Object System.Windows.Forms.LinkLabel
    $lnkIpInfo.Text     = "https://ipinfo.io"
    $lnkIpInfo.Location = New-Object System.Drawing.Point(132, 126)
    $lnkIpInfo.AutoSize = $true
    $lnkIpInfo.Add_LinkClicked({ Open-NetDiagUrl -Url "https://ipinfo.io" })
    $dlg.Controls.Add($lnkIpInfo)

    $btnOk = New-Object System.Windows.Forms.Button
    $btnOk.Text         = "OK"
    $btnOk.Location     = New-Object System.Drawing.Point(290, 158)
    $btnOk.Size         = New-Object System.Drawing.Size(80, 28)
    $btnOk.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $dlg.AcceptButton   = $btnOk
    $dlg.Controls.Add($btnOk)

    [void]$dlg.ShowDialog($form)
    $dlg.Dispose()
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
    $lnkSite.Text     = "https://jo-labs.tech"
    $lnkSite.Location = New-Object System.Drawing.Point(18, 60)
    $lnkSite.AutoSize = $true
    $lnkSite.Font     = New-Object System.Drawing.Font("Segoe UI", 9.5, [System.Drawing.FontStyle]::Bold)
    $lnkSite.Add_LinkClicked({ Open-NetDiagUrl -Url "https://jo-labs.tech" })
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

<#-----------------------------------------Optional Outage Alert Monitor (Issue #14)----------------------------------------#>
$script:OutageMonitorEnabled = $false
$script:LastNetworkAvailable = $true
$script:TrayIcon             = $null
$script:OutageTimer          = New-Object System.Windows.Forms.Timer
$script:OutageTimer.Interval = 10000

$script:OutageTimer.Add_Tick({
    if (-not $script:OutageMonitorEnabled) { return }
    try {
        $isAvail = [System.Net.NetworkInformation.NetworkInterface]::GetIsNetworkAvailable()
        if ($script:LastNetworkAvailable -and -not $isAvail) {
            if ($script:TrayIcon) {
                $script:TrayIcon.BalloonTipTitle = "NetDiag: Network Disconnected"
                $script:TrayIcon.BalloonTipText  = "Network connectivity was lost. Click here to run NetDiag diagnostics."
                $script:TrayIcon.BalloonTipIcon  = [System.Windows.Forms.ToolTipIcon]::Warning
                $script:TrayIcon.ShowBalloonTip(8000)
            }
            Write-OutputBox "[$(Get-Date -Format 'HH:mm:ss')] Outage Monitor: Network connectivity lost." "DarkOrange"
        }
        $script:LastNetworkAvailable = $isAvail
    } catch { }
})

function Set-OutageMonitorEnabled {
    param([bool]$Enabled)
    $script:OutageMonitorEnabled = $Enabled
    if ($Enabled) {
        try {
            $script:LastNetworkAvailable = [System.Net.NetworkInformation.NetworkInterface]::GetIsNetworkAvailable()
        } catch {
            $script:LastNetworkAvailable = $true
        }
        if (-not $script:TrayIcon) {
            $script:TrayIcon         = New-Object System.Windows.Forms.NotifyIcon
            $script:TrayIcon.Icon    = [System.Drawing.SystemIcons]::Information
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
        Write-OutputBox "Outage Alert Monitor enabled (checks connectivity every 10s; notifies on disconnect)." "Blue"
    } else {
        $script:OutageTimer.Stop()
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

# 1e. Optional Site Config submenu (Issue #8 - pre-populated from local discovery, zero-footprint unless saved)
$siteConfigMenu = New-Object System.Windows.Forms.ToolStripMenuItem
$siteConfigMenu.Text = "Optional Site Config"

$configSiteItem = New-Object System.Windows.Forms.ToolStripMenuItem
$configSiteItem.Text        = "Configure && Run Site Devices..."
$configSiteItem.ToolTipText = "Opens the Site Config dialog pre-populated with discovered local devices (run portably or save to netdiag-site.json)."
$configSiteItem.Add_Click({ Show-SiteConfigForm })
[void]$script:RunControls.Add($configSiteItem)

$runSiteTestsItem = New-Object System.Windows.Forms.ToolStripMenuItem
$runSiteTestsItem.Text        = "Run Site Devices Test"
$runSiteTestsItem.ToolTipText = "Tests saved site targets (or opens the pre-populated Site Config form if none are saved yet)."
$runSiteTestsItem.Add_Click({
    $sc = Get-NetDiagSiteConfig
    if (-not $sc.Exists -or $sc.CustomTargets.Count -eq 0) {
        Show-SiteConfigForm
        return
    }
    $task = @{ Name = "Site Devices"; Group = "Advanced"; Command = "Invoke-SiteTargetsTest" }
    Start-DiagnosticRun `
        -RunTitle "Site Devices" `
        -Phases @(,@($task)) `
        -QueuedCommands @("Invoke-SiteTargetsTest") `
        -TotalTaskCount 1 `
        -UseSharedContext $false
})
[void]$script:RunControls.Add($runSiteTestsItem)

$openSiteJsonItem = New-Object System.Windows.Forms.ToolStripMenuItem
$openSiteJsonItem.Text        = "Edit netdiag-site.json in Notepad"
$openSiteJsonItem.ToolTipText = "Optional: creates/opens netdiag-site.json directly in Notepad."
$openSiteJsonItem.Add_Click({
    try {
        $cfgPath = Initialize-NetDiagSiteConfigFile
        Write-OutputBox "Site config file: $cfgPath" "Blue"
        Start-Process -FilePath "notepad.exe" -ArgumentList "`"$cfgPath`""
    } catch {
        [System.Windows.Forms.MessageBox]::Show("Could not open site config: $($_.Exception.Message)", "Site Config")
    }
})

$siteConfigMenu.DropDownItems.Add($configSiteItem)   | Out-Null
$siteConfigMenu.DropDownItems.Add($runSiteTestsItem) | Out-Null
$siteConfigMenu.DropDownItems.Add($openSiteJsonItem) | Out-Null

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

# 1i. Optional Outage Alert Monitor toggle (Issue #14)
$outageMonitorItem = New-Object System.Windows.Forms.ToolStripMenuItem
$outageMonitorItem.Text        = "Outage Alert Monitor (Notify on Disconnect)"
$outageMonitorItem.ToolTipText = "Optional background monitor: shows a clickable notification if network connectivity drops."
$outageMonitorItem.Checked     = $false
$outageMonitorItem.Add_Click({
    param($sender, $e)
    $nextState = (-not $script:OutageMonitorEnabled)
    $sender.Checked = $nextState
    Set-OutageMonitorEnabled -Enabled $nextState
})

$advancedMenu.DropDownItems.Add($runAllAdvItem)       | Out-Null
$advancedMenu.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null
$advancedMenu.DropDownItems.Add($individualTestsMenu) | Out-Null
$advancedMenu.DropDownItems.Add($networkToolsMenu)    | Out-Null
$advancedMenu.DropDownItems.Add($dhcpUtilsMenu)       | Out-Null
$advancedMenu.DropDownItems.Add($siteConfigMenu)      | Out-Null
$advancedMenu.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null
$advancedMenu.DropDownItems.Add($flushDnsItem)        | Out-Null
$advancedMenu.DropDownItems.Add($ipConfigItem)        | Out-Null
$advancedMenu.DropDownItems.Add($threadsMenu)         | Out-Null
$advancedMenu.DropDownItems.Add($outageMonitorItem)   | Out-Null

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

$menuStrip.Items.Add($advancedMenu)  | Out-Null
$menuStrip.Items.Add($viewMenu)      | Out-Null
$menuStrip.Items.Add($creditsMenu)   | Out-Null
$menuStrip.Items.Add($donationsMenu) | Out-Null
$form.MainMenuStrip = $menuStrip

# Dock order matters in WinForms: Fill first, then Right drawer, then Top menu strip
$form.Controls.Add($mainPanel)
$form.Controls.Add($statusDrawerPanel)
$form.Controls.Add($menuStrip)

<#-----------------------------------------Main Buttons----------------------------------------#>
$tests = @(
    @{ Name = "Physical Link"; Func = { Start-PhysicalLinkRun }; Description = "Checks adapter link/Wi-Fi signal, DHCP health, public IP on local NIC, and static overrides." },
    @{ Name = "DNS";           Func = { Start-DNSRun };          Description = "Runs interface DNS, local/AD DNS (with loopback & hosts checks), and fast public DNS resolution." },
    @{ Name = "GateWay";       Func = { Start-GateWayRun };      Description = "Checks physical link, then runs local/ISP gateway ping, LAN vs WAN jitter burst, and 3-pass parallel PathPing." },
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
    try { $script:UiTimer.Stop(); $script:UiTimer.Dispose() } catch { }
    try { $script:OutageTimer.Stop(); $script:OutageTimer.Dispose() } catch { }
    try { if ($script:TrayIcon) { $script:TrayIcon.Visible = $false; $script:TrayIcon.Dispose() } } catch { }
    try { if ($script:PopOutForm -and -not $script:PopOutForm.IsDisposed) { $script:PopOutForm.Close() } } catch { }
    foreach ($fnt in @($script:FontRegular, $script:FontBold, $script:FontUnderline, $script:FontBoldUnderline, $script:DiagramTitleFont, $script:DiagramSubFont)) {
        try { if ($fnt) { $fnt.Dispose() } } catch { }
    }
    Close-RunspacePool -Async:$wasRunning
})

# Show the form
[void]$form.ShowDialog()
