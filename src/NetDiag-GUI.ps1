# NetDiag v17.0 - Multi-Threaded Modular Network Diagnostics Tool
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
$script:DrawerWidth      = 330
$script:DrawerOpen       = $false
$script:UserClosedDrawer = $false
$script:PopOutForm       = $null
$script:PopOutControls   = New-Object System.Collections.ArrayList

$form = New-Object System.Windows.Forms.Form
$form.Text = "Network Diagnostics Tool v$($script:NetDiagVersion) (Multi-Threaded)"
$form.Size = New-Object System.Drawing.Size($script:BaseFormWidth, 660)
$form.MinimumSize = New-Object System.Drawing.Size($script:BaseFormWidth, 660)
$form.StartPosition = "CenterScreen"

# Main left panel (fills available space left of the collapsible drawer)
$mainPanel = New-Object System.Windows.Forms.Panel
$mainPanel.Dock = "Fill"
$mainPanel.Size = New-Object System.Drawing.Size(604, 600)

# Output RichTextBox (color-coded)
$outputBox = New-Object System.Windows.Forms.RichTextBox
$outputBox.Location = New-Object System.Drawing.Point(10, 10)
$outputBox.Size = New-Object System.Drawing.Size(584, 315)
$outputBox.Multiline = $true
$outputBox.ScrollBars = "Vertical"
$outputBox.ReadOnly = $true
$outputBox.Anchor = "Top,Left,Right,Bottom"
$outputBox.Font = New-Object System.Drawing.Font("Consolas", 10)
$mainPanel.Controls.Add($outputBox)

# Progress bar
$progressBar = New-Object System.Windows.Forms.ProgressBar
$progressBar.Location = New-Object System.Drawing.Point(10, 335)
$progressBar.Size = New-Object System.Drawing.Size(584, 20)
$progressBar.Minimum = 0
$progressBar.Maximum = 100
$progressBar.Value = 0
$progressBar.Anchor = "Bottom, Left, Right"
$mainPanel.Controls.Add($progressBar)

# Status label
$statusLabel = New-Object System.Windows.Forms.Label
$statusLabel.Location = New-Object System.Drawing.Point(10, 362)
$statusLabel.Size = New-Object System.Drawing.Size(584, 20)
$statusLabel.Text = "Status: Idle (Threads: $($script:MaxThreads))"
$statusLabel.Anchor = "Bottom, Left, Right"
$mainPanel.Controls.Add($statusLabel)

# Dynamic button layout panel
$buttonPanel = New-Object System.Windows.Forms.FlowLayoutPanel
$buttonPanel.Location = New-Object System.Drawing.Point(10, 388)
$buttonPanel.Size = New-Object System.Drawing.Size(584, 185)
$buttonPanel.FlowDirection = "LeftToRight"
$buttonPanel.WrapContents = $true
$buttonPanel.Anchor = "Bottom, Left, Right"
$buttonPanel.Padding = New-Object System.Windows.Forms.Padding(5)
$buttonPanel.AutoScroll = $true
$mainPanel.Controls.Add($buttonPanel)

# Credit label in the lower right corner of the main panel
$creditLabel = New-Object System.Windows.Forms.Label
$creditLabel.Text = "jo-labs.tech"
$creditLabel.AutoSize = $true
$creditLabel.Location = New-Object System.Drawing.Point(515, 578)
$creditLabel.Anchor = "Bottom,Right"
$mainPanel.Controls.Add($creditLabel)

# ToolTip configuration
$toolTip = New-Object System.Windows.Forms.ToolTip
$toolTip.AutoPopDelay = 5000
$toolTip.InitialDelay = 500
$toolTip.ReshowDelay  = 500
$toolTip.ShowAlways   = $true

<#-----------------------------------------Right-Side Pop-Out Drawer (Live Status + Individual Tests)----------------------------------------#>
$statusDrawerPanel = New-Object System.Windows.Forms.Panel
$statusDrawerPanel.Dock        = "Right"
$statusDrawerPanel.Width       = $script:DrawerWidth
$statusDrawerPanel.Visible     = $false
$statusDrawerPanel.BorderStyle = "FixedSingle"
$statusDrawerPanel.Padding     = New-Object System.Windows.Forms.Padding(4)

$drawerTabs = New-Object System.Windows.Forms.TabControl
$drawerTabs.Dock = "Fill"

# Tab 1: Live Status
$tabLiveStatus = New-Object System.Windows.Forms.TabPage
$tabLiveStatus.Text = "Live Status"

$drawerHeaderLabel = New-Object System.Windows.Forms.Label
$drawerHeaderLabel.Text      = "Double-click any test to run individually"
$drawerHeaderLabel.Dock      = "Top"
$drawerHeaderLabel.Height    = 22
$drawerHeaderLabel.Font      = New-Object System.Drawing.Font("Segoe UI", 8.5, [System.Drawing.FontStyle]::Bold)
$drawerHeaderLabel.TextAlign = "MiddleLeft"

$statusListView = New-Object System.Windows.Forms.ListView
$statusListView.Dock          = "Fill"
$statusListView.View          = [System.Windows.Forms.View]::Details
$statusListView.FullRowSelect = $true
$statusListView.GridLines     = $true
$statusListView.ShowGroups    = $true
$statusListView.MultiSelect   = $false
$statusListView.HideSelection = $false

[void]$statusListView.Columns.Add("Test", 155)
[void]$statusListView.Columns.Add("Status", 78)
[void]$statusListView.Columns.Add("Time", 58)

$script:StatusGroups   = @{}
$script:StatusRowByKey = @{}
foreach ($grpName in @("Physical Link", "GateWay", "DNS", "External", "Advanced")) {
    $lvGroup = New-Object System.Windows.Forms.ListViewGroup($grpName, $grpName)
    [void]$statusListView.Groups.Add($lvGroup)
    $script:StatusGroups[$grpName] = $lvGroup
}

foreach ($entry in ($script:TestRegistry | Where-Object { $_.IncludeInIndividual })) {
    $lvi = New-Object System.Windows.Forms.ListViewItem($entry.Name)
    $lvi.UseItemStyleForSubItems = $false
    [void]$lvi.SubItems.Add("Idle")
    [void]$lvi.SubItems.Add("-")
    $lvi.SubItems[1].ForeColor = [System.Drawing.Color]::DimGray
    $lvi.SubItems[2].ForeColor = [System.Drawing.Color]::DimGray
    $lvi.Tag = $entry
    if ($script:StatusGroups.ContainsKey($entry.Group)) {
        $lvi.Group = $script:StatusGroups[$entry.Group]
    }
    [void]$statusListView.Items.Add($lvi)
    $script:StatusRowByKey[$entry.Command] = $lvi
}

$statusListView.Add_DoubleClick({
    if ($script:RunState.IsRunning) { return }
    if ($statusListView.SelectedItems.Count -gt 0) {
        $entry = $statusListView.SelectedItems[0].Tag
        if ($entry) {
            Start-SingleTestRun -TestEntry $entry
        }
    }
})

$tabLiveStatus.Controls.Add($statusListView)
$tabLiveStatus.Controls.Add($drawerHeaderLabel)

# Tab 2: Individual Tests Sidebar (one-click launchers + Pop Out Window button)
$tabIndividual = New-Object System.Windows.Forms.TabPage
$tabIndividual.Text = "Individual Tests"

$indTopBar = New-Object System.Windows.Forms.Panel
$indTopBar.Dock   = "Top"
$indTopBar.Height = 34
$indTopBar.Padding = New-Object System.Windows.Forms.Padding(2)

$popOutBtn = New-Object System.Windows.Forms.Button
$popOutBtn.Text = "Pop Out to Separate Window"
$popOutBtn.Dock = "Fill"
$popOutBtn.Add_Click({ Show-IndividualTestsWindow })
$toolTip.SetToolTip($popOutBtn, "Opens Individual Tests in a separate floating window beside NetDiag.")
$indTopBar.Controls.Add($popOutBtn)

$indScrollPanel = New-Object System.Windows.Forms.FlowLayoutPanel
$indScrollPanel.Dock          = "Fill"
$indScrollPanel.FlowDirection = "TopDown"
$indScrollPanel.WrapContents  = $false
$indScrollPanel.AutoScroll    = $true
$indScrollPanel.Padding       = New-Object System.Windows.Forms.Padding(4)

$script:RunControls = New-Object System.Collections.ArrayList

function Populate-IndividualTestButtons {
    param(
        [System.Windows.Forms.FlowLayoutPanel]$Container,
        [System.Collections.ArrayList]$TrackList,
        [int]$ButtonWidth = 280
    )

    $groups = @("Physical Link", "GateWay", "DNS", "External", "Advanced")
    foreach ($grpName in $groups) {
        $items = @($script:TestRegistry | Where-Object { $_.IncludeInIndividual -and $_.Group -eq $grpName })
        if ($items.Count -eq 0) { continue }

        $hdr = New-Object System.Windows.Forms.Label
        $hdr.Text      = if ($grpName -eq "Advanced") { "=== Advanced Tests ===" } else { "=== $grpName ===" }
        $hdr.AutoSize  = $false
        $hdr.Width     = $ButtonWidth
        $hdr.Height    = 20
        $hdr.Font      = New-Object System.Drawing.Font("Segoe UI", 8.5, [System.Drawing.FontStyle]::Bold)
        $hdr.ForeColor = if ($grpName -eq "Advanced") { [System.Drawing.Color]::DarkSlateBlue } else { [System.Drawing.Color]::DimGray }
        $hdr.Margin    = New-Object System.Windows.Forms.Padding(2, 6, 2, 2)
        $Container.Controls.Add($hdr)

        foreach ($entry in $items) {
            $btn = New-Object System.Windows.Forms.Button
            $btn.Size      = New-Object System.Drawing.Size($ButtonWidth, 28)
            $btn.Text      = $entry.Name
            $btn.TextAlign = "MiddleLeft"
            $btn.Padding   = New-Object System.Windows.Forms.Padding(6, 0, 0, 0)
            $btn.Tag       = $entry
            $btn.Enabled   = (-not $script:RunState.IsRunning)
            $btn.Add_Click({
                param($sender, $e)
                Start-SingleTestRun -TestEntry $sender.Tag
            })
            $toolTip.SetToolTip($btn, $entry.Description)
            $Container.Controls.Add($btn)
            [void]$TrackList.Add($btn)
        }
    }
}

$tabIndividual.Controls.Add($indScrollPanel)
$tabIndividual.Controls.Add($indTopBar)

[void]$drawerTabs.TabPages.Add($tabLiveStatus)
[void]$drawerTabs.TabPages.Add($tabIndividual)
$statusDrawerPanel.Controls.Add($drawerTabs)

function Set-StatusDrawerVisible {
    param(
        [bool]$Show,
        [bool]$FromUser = $false,
        [int]$TabIndex = -1
    )
    if ($FromUser) {
        $script:UserClosedDrawer = (-not $Show)
    }
    if ($TabIndex -ge 0 -and $TabIndex -lt $drawerTabs.TabPages.Count) {
        $drawerTabs.SelectedIndex = $TabIndex
    }
    if ($script:DrawerOpen -eq $Show) { return }

    $script:DrawerOpen = $Show
    if ($Show) {
        $form.MinimumSize = New-Object System.Drawing.Size(($script:BaseFormWidth + $script:DrawerWidth), 660)
        $form.Width       = $form.Width + $script:DrawerWidth
        $statusDrawerPanel.Visible = $true
    } else {
        $statusDrawerPanel.Visible = $false
        $form.MinimumSize = New-Object System.Drawing.Size($script:BaseFormWidth, 660)
        $form.Width       = [Math]::Max($script:BaseFormWidth, ($form.Width - $script:DrawerWidth))
    }

    if ($script:ToggleDrawerButton) {
        $script:ToggleDrawerButton.Text = if ($Show) { "<< Status & Tests" } else { "Status & Tests >>" }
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
    $pop.Text            = "NetDiag v$($script:NetDiagVersion) - Individual Tests"
    $pop.Size            = New-Object System.Drawing.Size(320, 620)
    $pop.MinimumSize     = New-Object System.Drawing.Size(280, 420)
    $pop.StartPosition   = "Manual"
    $pop.Location        = New-Object System.Drawing.Point(($form.Location.X + $form.Width + 8), $form.Location.Y)
    $pop.FormBorderStyle = "SizableToolWindow"

    $popHeader = New-Object System.Windows.Forms.Label
    $popHeader.Text      = "Click any test to run independently:"
    $popHeader.Dock      = "Top"
    $popHeader.Height    = 26
    $popHeader.Padding   = New-Object System.Windows.Forms.Padding(8, 5, 4, 2)
    $popHeader.Font      = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)

    $popFlow = New-Object System.Windows.Forms.FlowLayoutPanel
    $popFlow.Dock          = "Fill"
    $popFlow.FlowDirection = "TopDown"
    $popFlow.WrapContents  = $false
    $popFlow.AutoScroll    = $true
    $popFlow.Padding       = New-Object System.Windows.Forms.Padding(8, 2, 8, 8)

    $script:PopOutControls.Clear()
    Populate-IndividualTestButtons -Container $popFlow -TrackList $script:PopOutControls -ButtonWidth 265

    $pop.Controls.Add($popFlow)
    $pop.Controls.Add($popHeader)

    $pop.Add_FormClosed({
        $script:PopOutControls.Clear()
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
    if (-not $script:StatusRowByKey.ContainsKey($Command)) { return }
    $lvi = $script:StatusRowByKey[$Command]
    $lvi.SubItems[1].Text      = $StateText
    $lvi.SubItems[1].ForeColor = $Color
    $lvi.SubItems[2].Text      = $TimeText
    $lvi.SubItems[2].ForeColor = $Color
}

function Reset-StatusPanelRows {
    param([string[]]$QueuedCommands = @())
    foreach ($cmdKey in $script:StatusRowByKey.Keys) {
        if ($QueuedCommands -contains $cmdKey) {
            Set-TestRowState -Command $cmdKey -StateText "Queued" -TimeText "-" -Color ([System.Drawing.Color]::SlateGray)
        }
    }
}

# Append colored text to output box (UI thread only)
function Write-OutputBox {
    param($Text, $Color = "Black")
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
    $outputBox.AppendText("$Text`r`n")
    $outputBox.SelectionColor = [System.Drawing.Color]::Black
    $outputBox.ScrollToCaret()
}

# Update progress bar and status (UI thread only)
function Update-Progress {
    param([int]$Value, [string]$StatusText)
    $clamped = [Math]::Max($progressBar.Minimum, [Math]::Min($progressBar.Maximum, $Value))
    $progressBar.Value = $clamped
    $statusLabel.Text  = "Status: $StatusText"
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

# Populate drawer's Individual Tests tab now that $script:RunState is initialized
Populate-IndividualTestButtons -Container $indScrollPanel -TrackList $script:RunControls -ButtonWidth 280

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

    $effectiveTotal = if ($TotalTaskCount -gt 0) { $TotalTaskCount } else { $QueuedCommands.Count }
    if ($effectiveTotal -le 0) { $effectiveTotal = 1 }

    # Auto-pop out the Live Status drawer for multi-test runs unless user explicitly closed it
    if ($effectiveTotal -gt 1 -and -not $script:DrawerOpen -and -not $script:UserClosedDrawer) {
        Set-StatusDrawerVisible -Show $true -FromUser $false -TabIndex 0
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
            $curState = $script:StatusRowByKey[$cmdKey].SubItems[1].Text
            if ($curState -eq "Queued" -or $curState -eq "Cancelling" -or $curState -eq "Running...") {
                Set-TestRowState -Command $cmdKey -StateText "Cancelled" -TimeText "-" -Color ([System.Drawing.Color]::DarkOrange)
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
                    Write-OutputBox $line.Text $line.Color
                }
                Write-OutputBox "" "Black"
                [void]$script:RunState.Results.Add($taskResult)

                $hasWarn  = ($taskResult.PSObject.Properties["HasWarning"] -and [bool]$taskResult.HasWarning)
                $durLabel = ("{0:0.00}s" -f ($taskResult.DurationMs / 1000.0))
                if ($taskResult.Skipped) {
                    Set-TestRowState -Command $job.Command -StateText "SKIPPED" -TimeText $durLabel -Color ([System.Drawing.Color]::DimGray)
                } elseif (-not $taskResult.Passed) {
                    Set-TestRowState -Command $job.Command -StateText "FAILED" -TimeText $durLabel -Color ([System.Drawing.Color]::Firebrick)
                } elseif ($hasWarn) {
                    Set-TestRowState -Command $job.Command -StateText "WARN" -TimeText $durLabel -Color ([System.Drawing.Color]::DarkOrange)
                } else {
                    Set-TestRowState -Command $job.Command -StateText "PASSED" -TimeText $durLabel -Color ([System.Drawing.Color]::ForestGreen)
                }
            } elseif ($script:RunState.CancelFlag -and $script:RunState.CancelFlag.Cancelled) {
                Set-TestRowState -Command $job.Command -StateText "Cancelled" -TimeText ("{0:0.0}s" -f $job.Stopwatch.Elapsed.TotalSeconds) -Color ([System.Drawing.Color]::DarkOrange)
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
$dhcpRenewItem.Text        = "DHCP Release/Renew Stability Check"
$dhcpRenewItem.ToolTipText = "Releases and renews DHCP leases twice to verify consistent DHCP server, subnet mask, and gateway (skips static NICs)."
$dhcpRenewItem.Add_Click({
    $staticAdapters = @(Get-StaticNetworkAdapters)
    $staticNote = if ($staticAdapters.Count -gt 0) {
        "`n`nStatic IP adapter(s) detected and will NOT be cleared: $(($staticAdapters | ForEach-Object { $_.Name }) -join ', ')"
    } else { "" }

    $confirm = [System.Windows.Forms.MessageBox]::Show(
        "This test will briefly release and renew DHCP leases twice on active DHCP adapters to detect rogue/inconsistent DHCP servers. Network connections will briefly interrupt.$staticNote`n`nContinue?",
        "DHCP Release/Renew Stability Check",
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Question
    )
    if ($confirm -ne [System.Windows.Forms.DialogResult]::Yes) { return }

    $task = @{ Name = "DHCP Renew Consistency"; Group = "Physical Link"; Command = "Invoke-DHCPRenewConsistencyTest" }
    Start-DiagnosticRun `
        -RunTitle "DHCP Renew Consistency" `
        -Phases @(,@($task)) `
        -QueuedCommands @("Invoke-DHCPRenewConsistencyTest") `
        -TotalTaskCount 1 `
        -UseSharedContext $false
})
[void]$script:RunControls.Add($dhcpRenewItem)

$dhcpUtilsMenu.DropDownItems.Add($switchDhcpItem) | Out-Null
$dhcpUtilsMenu.DropDownItems.Add($dhcpRenewItem)  | Out-Null

# 1e. Optional Site Config submenu (Issue #8 - zero-footprint unless user opts in)
$siteConfigMenu = New-Object System.Windows.Forms.ToolStripMenuItem
$siteConfigMenu.Text = "Optional Site Config"

$openSiteCfgItem = New-Object System.Windows.Forms.ToolStripMenuItem
$openSiteCfgItem.Text        = "Create / Edit Site Config (netdiag-site.json)"
$openSiteCfgItem.ToolTipText = "Optional: creates a local netdiag-site.json to define site-specific devices or a custom SIP server."
$openSiteCfgItem.Add_Click({
    try {
        $cfgPath = Initialize-NetDiagSiteConfigFile
        Write-OutputBox "Site config file: $cfgPath" "Blue"
        Start-Process -FilePath "notepad.exe" -ArgumentList "`"$cfgPath`""
    } catch {
        [System.Windows.Forms.MessageBox]::Show("Could not open site config: $($_.Exception.Message)", "Site Config")
    }
})

$runSiteTestsItem = New-Object System.Windows.Forms.ToolStripMenuItem
$runSiteTestsItem.Text        = "Run Site Devices Test"
$runSiteTestsItem.ToolTipText = "Tests custom devices/ports defined in netdiag-site.json."
$runSiteTestsItem.Add_Click({
    $task = @{ Name = "Site Devices"; Group = "Advanced"; Command = "Invoke-SiteTargetsTest" }
    Start-DiagnosticRun `
        -RunTitle "Site Devices" `
        -Phases @(,@($task)) `
        -QueuedCommands @("Invoke-SiteTargetsTest") `
        -TotalTaskCount 1 `
        -UseSharedContext $false
})
[void]$script:RunControls.Add($runSiteTestsItem)

$siteConfigMenu.DropDownItems.Add($openSiteCfgItem)  | Out-Null
$siteConfigMenu.DropDownItems.Add($runSiteTestsItem) | Out-Null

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

# 2. View Menu (Side Drawer + Pop-Out Individual Tests Window)
$viewMenu = New-Object System.Windows.Forms.ToolStripMenuItem
$viewMenu.Text = "&View"

$script:ViewStatusMenuItem = New-Object System.Windows.Forms.ToolStripMenuItem
$script:ViewStatusMenuItem.Text    = "Status && Individual Tests Sidebar"
$script:ViewStatusMenuItem.Checked = $false
$script:ViewStatusMenuItem.Add_Click({
    Set-StatusDrawerVisible -Show (-not $script:DrawerOpen) -FromUser $true
})

$viewIndSidebarItem = New-Object System.Windows.Forms.ToolStripMenuItem
$viewIndSidebarItem.Text = "Open Individual Tests Tab"
$viewIndSidebarItem.Add_Click({
    Set-StatusDrawerVisible -Show $true -FromUser $true -TabIndex 1
})

$viewPopOutItem = New-Object System.Windows.Forms.ToolStripMenuItem
$viewPopOutItem.Text        = "Pop Out Individual Tests Window"
$viewPopOutItem.ToolTipText = "Opens all individual tests in a separate floating window beside NetDiag."
$viewPopOutItem.Add_Click({ Show-IndividualTestsWindow })

$viewMenu.DropDownItems.Add($script:ViewStatusMenuItem) | Out-Null
$viewMenu.DropDownItems.Add($viewIndSidebarItem)        | Out-Null
$viewMenu.DropDownItems.Add($viewPopOutItem)            | Out-Null

# 3. Credits Menu
$creditsMenu = New-Object System.Windows.Forms.ToolStripMenuItem
$creditsMenu.Text = "&Credits"
$creditsMenu.Add_Click({
    [System.Windows.Forms.MessageBox]::Show("NetDiag v$($script:NetDiagVersion) (Multi-Threaded)`nDeveloped by Jo-Labs`nWeb: jo-labs.tech`n`nWAN IP Resolution by ipinfo.io", "About NetDiag")
})

# 4. Donations Menu
$donationsMenu = New-Object System.Windows.Forms.ToolStripMenuItem
$donationsMenu.Text = "&Donations"
$donationsMenu.Add_Click({
    [System.Windows.Forms.MessageBox]::Show("Support for Jo-Labs is appreciated! Link coming soon.", "Donations")
})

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
        Update-Progress -Value 0 -StatusText "Idle (Threads: $($script:MaxThreads))"
    }
})
$buttonPanel.Controls.Add($clearButton)
$toolTip.SetToolTip($clearButton, "Clears the diagnostic output window and resets status indicators.")

# Pop-Out Status & Individual Tests drawer toggle button
$script:ToggleDrawerButton = New-Object System.Windows.Forms.Button
$script:ToggleDrawerButton.Size = New-Object System.Drawing.Size(130, 35)
$script:ToggleDrawerButton.Text = "Status & Tests >>"
$script:ToggleDrawerButton.TextAlign = "MiddleCenter"
$script:ToggleDrawerButton.Add_Click({
    Set-StatusDrawerVisible -Show (-not $script:DrawerOpen) -FromUser $true
})
$buttonPanel.Controls.Add($script:ToggleDrawerButton)
$toolTip.SetToolTip($script:ToggleDrawerButton, "Opens or collapses the right-side Live Status & Individual Tests sidebar.")

# Pop Out Individual Tests floating window button
$popOutMainButton = New-Object System.Windows.Forms.Button
$popOutMainButton.Size = New-Object System.Drawing.Size(130, 35)
$popOutMainButton.Text = "Individual Tests"
$popOutMainButton.TextAlign = "MiddleCenter"
$popOutMainButton.Add_Click({ Show-IndividualTestsWindow })
$buttonPanel.Controls.Add($popOutMainButton)
$toolTip.SetToolTip($popOutMainButton, "Pops out all Standard and Advanced tests into a floating window to run individually.")

<#-----------------------------------------Lifecycle & Startup----------------------------------------#>
# Pre-warm the RunspacePool on startup so the first button click executes immediately
Initialize-RunspacePool -MaxThreads $script:MaxThreads

# Cleanly stop background jobs, timers, tray icon, pop-out window, and RunspacePool on window close
$form.Add_FormClosed({
    $wasRunning = $script:RunState.IsRunning
    try { Stop-DiagnosticRun } catch { }
    try { $script:UiTimer.Stop(); $script:UiTimer.Dispose() } catch { }
    try { $script:OutageTimer.Stop(); $script:OutageTimer.Dispose() } catch { }
    try { if ($script:TrayIcon) { $script:TrayIcon.Visible = $false; $script:TrayIcon.Dispose() } } catch { }
    try { if ($script:PopOutForm -and -not $script:PopOutForm.IsDisposed) { $script:PopOutForm.Close() } } catch { }
    Close-RunspacePool -Async:$wasRunning
})

# Show the form
[void]$form.ShowDialog()
