# NetDiag v16.2 - Multi-Threaded Modular Network Diagnostics Tool
# Compatible with Windows PowerShell 5.1, PowerShell 7+, and PS2EXE
# Run directly from src/ during development, or build a single-file release with Build-NetDiag.ps1.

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
foreach ($coreFile in @("ParallelHelpers.ps1", "TestRegistry.ps1", "Installer.ps1")) {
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
    "Invoke-ParallelTcpConnect"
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
$script:DrawerWidth      = 320
$script:DrawerOpen       = $false
$script:UserClosedDrawer = $false

$form = New-Object System.Windows.Forms.Form
$form.Text = "Network Diagnostics Tool v$($script:NetDiagVersion) (Multi-Threaded)"
$form.Size = New-Object System.Drawing.Size($script:BaseFormWidth, 660)
$form.MinimumSize = New-Object System.Drawing.Size($script:BaseFormWidth, 660)
$form.StartPosition = "CenterScreen"

# Main left panel (fills available space left of the collapsible status drawer)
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

<#-----------------------------------------Right-Side Pop-Out Live Status Drawer----------------------------------------#>
$statusDrawerPanel = New-Object System.Windows.Forms.Panel
$statusDrawerPanel.Dock        = "Right"
$statusDrawerPanel.Width       = $script:DrawerWidth
$statusDrawerPanel.Visible     = $false
$statusDrawerPanel.BorderStyle = "FixedSingle"
$statusDrawerPanel.Padding     = New-Object System.Windows.Forms.Padding(6)

$drawerHeaderLabel = New-Object System.Windows.Forms.Label
$drawerHeaderLabel.Text      = "Live Test Status (double-click to run)"
$drawerHeaderLabel.Dock      = "Top"
$drawerHeaderLabel.Height    = 24
$drawerHeaderLabel.Font      = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)
$drawerHeaderLabel.TextAlign = "MiddleLeft"

$statusListView = New-Object System.Windows.Forms.ListView
$statusListView.Dock          = "Fill"
$statusListView.View          = [System.Windows.Forms.View]::Details
$statusListView.FullRowSelect = $true
$statusListView.GridLines     = $true
$statusListView.ShowGroups    = $true
$statusListView.MultiSelect   = $false
$statusListView.HideSelection = $false

[void]$statusListView.Columns.Add("Test", 150)
[void]$statusListView.Columns.Add("Status", 82)
[void]$statusListView.Columns.Add("Time", 60)

$script:StatusGroups   = @{}
$script:StatusRowByKey = @{}
foreach ($grpName in @("Physical Link", "GateWay", "DNS", "External")) {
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

$statusDrawerPanel.Controls.Add($statusListView)
$statusDrawerPanel.Controls.Add($drawerHeaderLabel)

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
        $form.MinimumSize = New-Object System.Drawing.Size(($script:BaseFormWidth + $script:DrawerWidth), 660)
        $form.Width       = $form.Width + $script:DrawerWidth
        $statusDrawerPanel.Visible = $true
    } else {
        $statusDrawerPanel.Visible = $false
        $form.MinimumSize = New-Object System.Drawing.Size($script:BaseFormWidth, 660)
        $form.Width       = [Math]::Max($script:BaseFormWidth, ($form.Width - $script:DrawerWidth))
    }

    if ($script:ToggleDrawerButton) {
        $script:ToggleDrawerButton.Text = if ($Show) { "<< Status Panel" } else { "Status Panel >>" }
    }
    if ($script:ViewStatusMenuItem) {
        $script:ViewStatusMenuItem.Checked = $Show
    }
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

# ToolTip configuration
$toolTip = New-Object System.Windows.Forms.ToolTip
$toolTip.AutoPopDelay = 5000
$toolTip.InitialDelay = 500
$toolTip.ReshowDelay  = 500
$toolTip.ShowAlways   = $true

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

<#-----------------------------------------Async Run Orchestrator----------------------------------------#>
# Polls background RunspacePool jobs safely on the UI thread via WinForms Timer.
$script:RunControls = New-Object System.Collections.ArrayList
$script:RunState = @{
    IsRunning         = $false
    RunTitle          = ""
    Stopwatch         = $null
    ActiveJobs        = $null
    Phase2Builder     = $null
    TotalTasks        = 0
    CompletedTasks    = 0
    Results           = $null
    ShowSummaryDialog = $false
    CancelFlag        = $null
}

$script:UiTimer = New-Object System.Windows.Forms.Timer
$script:UiTimer.Interval = 75

function Set-TestButtonsEnabled {
    param([bool]$Enabled)
    foreach ($ctrl in $script:RunControls) {
        $ctrl.Enabled = $Enabled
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

function Start-DiagnosticRun {
    param(
        [string]$RunTitle,
        [object[]]$Phase1Tasks,
        [scriptblock]$Phase2Builder = $null,
        [string[]]$QueuedCommands = @(),
        [int]$TotalTaskCount = 0,
        [bool]$ShowSummaryDialog = $false,
        [string]$HeaderText = $null
    )

    if ($script:RunState.IsRunning) { return }

    if (-not $script:RunspacePool) {
        Initialize-RunspacePool -MaxThreads $script:MaxThreads
    }

    # Auto-pop out the live status panel for multi-test runs unless user explicitly closed it
    $effectiveTotal = if ($TotalTaskCount -gt 0) { $TotalTaskCount } else { $Phase1Tasks.Count }
    if ($effectiveTotal -gt 1 -and -not $script:DrawerOpen -and -not $script:UserClosedDrawer) {
        Set-StatusDrawerVisible -Show $true -FromUser $false
    }

    $allQueued = @($Phase1Tasks | ForEach-Object { $_.Command }) + @($QueuedCommands)
    Reset-StatusPanelRows -QueuedCommands $allQueued

    if ($HeaderText) {
        Write-OutputBox $HeaderText "Black"
    }

    $script:RunState.IsRunning         = $true
    $script:RunState.RunTitle          = $RunTitle
    $script:RunState.Stopwatch         = [System.Diagnostics.Stopwatch]::StartNew()
    $script:RunState.Phase2Builder     = $Phase2Builder
    $script:RunState.TotalTasks        = $effectiveTotal
    $script:RunState.CompletedTasks    = 0
    $script:RunState.Results           = New-Object System.Collections.ArrayList
    $script:RunState.ShowSummaryDialog = $ShowSummaryDialog
    $script:RunState.CancelFlag        = [hashtable]::Synchronized(@{ Cancelled = $false })

    Set-TestButtonsEnabled -Enabled $false
    Update-Progress -Value 5 -StatusText "Running $RunTitle (0 of $($script:RunState.TotalTasks) complete)..."

    Start-TaskBatch -TaskDefs $Phase1Tasks
    $script:UiTimer.Start()
}

function Stop-DiagnosticRun {
    if (-not $script:RunState.IsRunning) { return }

    if ($script:RunState.CancelFlag) {
        $script:RunState.CancelFlag.Cancelled = $true
    }
    $script:RunState.Phase2Builder = $null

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
        $groupOrder = @("Physical Link", "GateWay", "DNS", "External")
        foreach ($grp in $groupOrder) {
            $grpResults = @($script:RunState.Results | Where-Object { $_.Group -eq $grp })
            if ($grpResults.Count -gt 0) {
                $summary += "[$grp]`r`n"
                foreach ($r in $grpResults) {
                    $status = if ($r.Skipped) { "SKIPPED" } elseif ($r.Passed) { "PASSED" } else { "FAILED" }
                    $dur    = [Math]::Round($r.DurationMs / 1000.0, 2)
                    $summary += "  - $($r.Name): $status (${dur}s)`r`n"
                }
            }
        }
        Write-OutputBox $summary "Black"
        Update-Progress -Value 100 -StatusText "All Tests Complete in ${elapsedSec}s (Threads: $($script:MaxThreads))"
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

                $durLabel = ("{0:0.00}s" -f ($taskResult.DurationMs / 1000.0))
                if ($taskResult.Skipped) {
                    Set-TestRowState -Command $job.Command -StateText "SKIPPED" -TimeText $durLabel -Color ([System.Drawing.Color]::DimGray)
                } elseif ($taskResult.Passed) {
                    Set-TestRowState -Command $job.Command -StateText "PASSED" -TimeText $durLabel -Color ([System.Drawing.Color]::ForestGreen)
                } else {
                    Set-TestRowState -Command $job.Command -StateText "FAILED" -TimeText $durLabel -Color ([System.Drawing.Color]::Firebrick)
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
        if ($script:RunState.Phase2Builder -and -not ($script:RunState.CancelFlag -and $script:RunState.CancelFlag.Cancelled)) {
            $builder = $script:RunState.Phase2Builder
            $script:RunState.Phase2Builder = $null
            $phase2Tasks = @(& $builder $script:RunState.Results)
            if ($phase2Tasks.Count -gt 0) {
                Start-TaskBatch -TaskDefs $phase2Tasks
                return
            }
        }
        Complete-DiagnosticRun
    }
})

<#-----------------------------------------Test Group Launchers----------------------------------------#>
function Start-SingleTestRun {
    param([PSCustomObject]$TestEntry)
    Start-DiagnosticRun `
        -RunTitle $TestEntry.Name `
        -Phase1Tasks @(
            @{ Name = $TestEntry.Name; Group = $TestEntry.Group; Command = $TestEntry.Command }
        )
}

function Start-PhysicalLinkRun {
    Start-DiagnosticRun `
        -RunTitle "Physical Link & DHCP Tests" `
        -HeaderText "=== Running Physical Link & DHCP Tests (Parallel) ===" `
        -Phase1Tasks @(
            @{ Name = "Physical Link";    Group = "Physical Link"; Command = "Invoke-PhysicalLinkTest" },
            @{ Name = "DHCP & IP Health"; Group = "Physical Link"; Command = "Invoke-DHCPAndIPHealthTest" }
        )
}

function Start-DNSRun {
    Start-DiagnosticRun `
        -RunTitle "DNS Tests" `
        -HeaderText "=== Running DNS Tests (Parallel) ===" `
        -Phase1Tasks @(
            @{ Name = "DNS Servers per Interface"; Group = "DNS"; Command = "Invoke-DNSServersPerInterfaceTest" },
            @{ Name = "Local DNS";                 Group = "DNS"; Command = "Invoke-LocalDNSTest" },
            @{ Name = "Public DNS";                Group = "DNS"; Command = "Invoke-PublicDNSTest" }
        )
}

function Start-GateWayRun {
    Start-DiagnosticRun `
        -RunTitle "Gateway & Routing Tests" `
        -HeaderText "=== Running Gateway & Routing Tests (Parallel) ===" `
        -TotalTaskCount 5 `
        -QueuedCommands @("Invoke-LocalGatewayPingTest", "Invoke-ISPGatewayPingTest", "Invoke-LatencyJitterTest", "Invoke-TraceRouteTest") `
        -Phase1Tasks @(
            @{ Name = "Physical Link"; Group = "Physical Link"; Command = "Invoke-PhysicalLinkTest" }
        ) `
        -Phase2Builder {
            param($phase1Results)
            $first  = @($phase1Results)[0]
            $physOk = ($null -ne $first -and [bool]$first.Passed)
            return @(
                @{ Name = "Local Gateway Ping";   Group = "GateWay"; Command = "Invoke-LocalGatewayPingTest"; Parameters = @{ PhysicalConnected = $physOk } },
                @{ Name = "ISP Gateway Ping";     Group = "GateWay"; Command = "Invoke-ISPGatewayPingTest" },
                @{ Name = "Latency & Jitter";     Group = "GateWay"; Command = "Invoke-LatencyJitterTest" },
                @{ Name = "Traceroute (1.1.1.1)"; Group = "GateWay"; Command = "Invoke-TraceRouteTest" }
            )
        }
}

function Start-ExternalRun {
    Start-DiagnosticRun `
        -RunTitle "External Tests" `
        -HeaderText "=== Running External Tests (Parallel) ===" `
        -Phase1Tasks @(
            @{ Name = "External Ping";         Group = "External"; Command = "Invoke-ExternalPingTest" },
            @{ Name = "Port Connectivity";     Group = "External"; Command = "Invoke-PortConnectivityTest" },
            @{ Name = "HTTP & Captive Portal"; Group = "External"; Command = "Invoke-HTTPAndCaptivePortalTest" },
            @{ Name = "Path MTU";              Group = "External"; Command = "Invoke-PathMTUTest" },
            @{ Name = "Cloud Services";        Group = "External"; Command = "Invoke-CloudServicesTest" }
        )
}

function Start-AllTestsRun {
    $phase2Registry = @($script:TestRegistry | Where-Object { $_.IncludeInRunAll -and $_.Id -ne "PhysicalLink" })
    $queuedCmds     = @($phase2Registry | ForEach-Object { $_.Command })

    Start-DiagnosticRun `
        -RunTitle "All Tests" `
        -HeaderText "=== Running All Tests (Multi-Threaded) ===`r`n" `
        -TotalTaskCount ($phase2Registry.Count + 1) `
        -QueuedCommands $queuedCmds `
        -ShowSummaryDialog $true `
        -Phase1Tasks @(
            @{ Name = "Physical Link"; Group = "Physical Link"; Command = "Invoke-PhysicalLinkTest" }
        ) `
        -Phase2Builder {
            param($phase1Results)
            $first  = @($phase1Results)[0]
            $physOk = ($null -ne $first -and [bool]$first.Passed)
            $tasks  = New-Object System.Collections.ArrayList
            foreach ($entry in ($script:TestRegistry | Where-Object { $_.IncludeInRunAll -and $_.Id -ne "PhysicalLink" })) {
                $tDef = @{ Name = $entry.Name; Group = $entry.Group; Command = $entry.Command }
                if ($entry.Id -eq "LocalGatewayPing") {
                    $tDef["Parameters"] = @{ PhysicalConnected = $physOk }
                }
                [void]$tasks.Add($tDef)
            }
            return $tasks.ToArray()
        }
}

<#-----------------------------------------Menu Bar----------------------------------------#>
$menuStrip = New-Object System.Windows.Forms.MenuStrip
$menuStrip.Dock = "Top"
$menuStrip.ShowItemToolTips = $true

# 1. Advanced Menu
$advancedMenu = New-Object System.Windows.Forms.ToolStripMenuItem
$advancedMenu.Text = "&Advanced"

# 1a. Individual Tests submenu (auto-populated from TestRegistry)
$individualTestsMenu = New-Object System.Windows.Forms.ToolStripMenuItem
$individualTestsMenu.Text = "Individual Tests"
$individualTestsMenu.ToolTipText = "Run any single diagnostic test on its own."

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

# 1b. Flush DNS Cache
$flushDnsItem = New-Object System.Windows.Forms.ToolStripMenuItem
$flushDnsItem.Text = "Flush DNS Cache"
$flushDnsItem.Add_Click({
    ipconfig /flushdns | Out-Null
    Write-OutputBox "DNS Cache Flushed successfully." "Blue"
})

# 1c. IP Configuration
$ipConfigItem = New-Object System.Windows.Forms.ToolStripMenuItem
$ipConfigItem.Text = "IP Configuration"
$ipConfigItem.Add_Click({
    Start-DiagnosticRun `
        -RunTitle "IP Configuration" `
        -Phase1Tasks @(@{ Name = "IP Configuration"; Group = "Advanced"; Command = "Invoke-IPConfigTask" })
})
[void]$script:RunControls.Add($ipConfigItem)

# 1d. Max Threads submenu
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

$advancedMenu.DropDownItems.Add($individualTestsMenu) | Out-Null
$advancedMenu.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null
$advancedMenu.DropDownItems.Add($flushDnsItem)        | Out-Null
$advancedMenu.DropDownItems.Add($ipConfigItem)        | Out-Null
$advancedMenu.DropDownItems.Add($threadsMenu)         | Out-Null

# 1e. Conditional Install NetDiag menu item (ONLY displayed if NetDiag is NOT installed)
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

# 2. View Menu (toggle Live Status Panel)
$viewMenu = New-Object System.Windows.Forms.ToolStripMenuItem
$viewMenu.Text = "&View"

$script:ViewStatusMenuItem = New-Object System.Windows.Forms.ToolStripMenuItem
$script:ViewStatusMenuItem.Text = "Live Status Panel"
$script:ViewStatusMenuItem.Checked = $false
$script:ViewStatusMenuItem.Add_Click({
    Set-StatusDrawerVisible -Show (-not $script:DrawerOpen) -FromUser $true
})
$viewMenu.DropDownItems.Add($script:ViewStatusMenuItem) | Out-Null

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
    @{ Name = "Physical Link"; Func = { Start-PhysicalLinkRun }; Description = "Checks adapter link/Wi-Fi signal, DHCP health, public IP on local NIC, and static IP/DNS overrides." },
    @{ Name = "DNS";           Func = { Start-DNSRun };          Description = "Runs interface DNS, local/AD DNS (with loopback & hosts checks), and public DNS/hijacking tests in parallel." },
    @{ Name = "GateWay";       Func = { Start-GateWayRun };      Description = "Checks physical link, then runs local/ISP gateway ping, LAN vs WAN jitter burst, and parallel traceroute." },
    @{ Name = "External";      Func = { Start-ExternalRun };     Description = "Tests external ping, ports (80/443/53/M365), HTTP/captive portal/proxy/VPN, Path MTU, and 15 cloud services." }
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

# Run All Tests button
$runAllButton = New-Object System.Windows.Forms.Button
$runAllButton.Size = New-Object System.Drawing.Size(130, 35)
$runAllButton.Text = "Run All Tests"
$runAllButton.TextAlign = "MiddleCenter"
$runAllButton.Add_Click({ Start-AllTestsRun })
$buttonPanel.Controls.Add($runAllButton)
$toolTip.SetToolTip($runAllButton, "Runs all 14 diagnostic tests concurrently using multi-threading.")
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

# Pop-Out Status Panel toggle button
$script:ToggleDrawerButton = New-Object System.Windows.Forms.Button
$script:ToggleDrawerButton.Size = New-Object System.Drawing.Size(130, 35)
$script:ToggleDrawerButton.Text = "Status Panel >>"
$script:ToggleDrawerButton.TextAlign = "MiddleCenter"
$script:ToggleDrawerButton.Add_Click({
    Set-StatusDrawerVisible -Show (-not $script:DrawerOpen) -FromUser $true
})
$buttonPanel.Controls.Add($script:ToggleDrawerButton)
$toolTip.SetToolTip($script:ToggleDrawerButton, "Opens or collapses the right-side live test status panel.")

<#-----------------------------------------Lifecycle & Startup----------------------------------------#>
# Pre-warm the RunspacePool on startup so the first button click executes immediately
Initialize-RunspacePool -MaxThreads $script:MaxThreads

# Cleanly stop background jobs, timer, and RunspacePool on window close
$form.Add_FormClosed({
    $wasRunning = $script:RunState.IsRunning
    try { Stop-DiagnosticRun } catch { }
    try { $script:UiTimer.Stop(); $script:UiTimer.Dispose() } catch { }
    Close-RunspacePool -Async:$wasRunning
})

# Show the form
[void]$form.ShowDialog()
