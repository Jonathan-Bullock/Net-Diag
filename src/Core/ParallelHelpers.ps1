# NetDiag v16.1 - Core Parallel Execution Helpers
# Pure .NET / RunspacePool helpers compatible with Windows PowerShell 5.1, PowerShell 7+, and PS2EXE.

function Invoke-ParallelPing {
    param(
        [string[]]$Targets,
        [int]$Count = 2,
        [int]$TimeoutMs = 1000,
        [hashtable]$CancelFlag = $null
    )

    if (-not $Targets -or $Targets.Count -eq 0) {
        return @()
    }

    $resultsMap = @{}
    foreach ($t in $Targets) {
        if (-not $resultsMap.ContainsKey($t)) {
            $resultsMap[$t] = [PSCustomObject]@{
                Target        = $t
                Success       = $false
                Status        = "TimedOut"
                Address       = $null
                RoundtripTime = $null
                Error         = $null
            }
        }
    }

    $pendingTargets = @($Targets | Select-Object -Unique)

    for ($attempt = 1; $attempt -le $Count; $attempt++) {
        if ($pendingTargets.Count -eq 0) { break }
        if ($CancelFlag -and $CancelFlag.Cancelled) { break }

        $roundJobs = New-Object System.Collections.ArrayList
        # Clear SynchronizationContext while starting SendPingAsync: on .NET Framework 4.8 WinForms STA threads,
        # Ping.SendPingAsync captures WindowsFormsSynchronizationContext and deadlocks if waited synchronously.
        $prevSyncCtx = [System.Threading.SynchronizationContext]::Current
        if ($null -ne $prevSyncCtx) {
            [System.Threading.SynchronizationContext]::SetSynchronizationContext($null)
        }
        try {
            foreach ($target in $pendingTargets) {
                $ping = New-Object System.Net.NetworkInformation.Ping
                try {
                    $task = $ping.SendPingAsync($target, $TimeoutMs)
                    [void]$roundJobs.Add([PSCustomObject]@{
                        Target     = $target
                        Ping       = $ping
                        Task       = $task
                        StartError = $null
                    })
                } catch {
                    $ping.Dispose()
                    [void]$roundJobs.Add([PSCustomObject]@{
                        Target     = $target
                        Ping       = $null
                        Task       = $null
                        StartError = $_.Exception.Message
                    })
                }
            }
        } finally {
            if ($null -ne $prevSyncCtx) {
                [System.Threading.SynchronizationContext]::SetSynchronizationContext($prevSyncCtx)
            }
        }

        $roundSw     = [System.Diagnostics.Stopwatch]::StartNew()
        $roundBudget = [Math]::Max(1500, $TimeoutMs + 1500)
        $nextPending = New-Object System.Collections.ArrayList
        foreach ($job in $roundJobs) {
            try {
                if ($job.Task) {
                    $completed = $job.Task.IsCompleted
                    if (-not $completed) {
                        $remMs = [Math]::Max(0, $roundBudget - [int]$roundSw.ElapsedMilliseconds)
                        if ($remMs -gt 0 -and -not ($CancelFlag -and $CancelFlag.Cancelled)) {
                            $completed = $job.Task.Wait($remMs)
                        }
                    }

                    if ($completed -and -not $job.Task.IsFaulted -and -not $job.Task.IsCanceled) {
                        $reply = $job.Task.Result
                        if ($reply -and $reply.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) {
                            $resultsMap[$job.Target].Success       = $true
                            $resultsMap[$job.Target].Status        = $reply.Status.ToString()
                            $resultsMap[$job.Target].Address       = if ($reply.Address) { $reply.Address.ToString() } else { $null }
                            $resultsMap[$job.Target].RoundtripTime = $reply.RoundtripTime
                            $resultsMap[$job.Target].Error         = $null
                        } else {
                            $resultsMap[$job.Target].Status = if ($reply) { $reply.Status.ToString() } else { "Failed" }
                            [void]$nextPending.Add($job.Target)
                        }
                    } elseif ($completed -and $job.Task.IsFaulted) {
                        $ex = $job.Task.Exception
                        $errMsg = if ($ex -and $ex.InnerException) { $ex.InnerException.Message } elseif ($ex) { $ex.Message } else { "Ping failed" }
                        $resultsMap[$job.Target].Status = "Error"
                        $resultsMap[$job.Target].Error  = $errMsg
                        [void]$nextPending.Add($job.Target)
                    } else {
                        $resultsMap[$job.Target].Status = "TimedOut"
                        [void]$nextPending.Add($job.Target)
                    }
                } else {
                    $resultsMap[$job.Target].Status = "Error"
                    $resultsMap[$job.Target].Error  = $job.StartError
                    [void]$nextPending.Add($job.Target)
                }
            } catch {
                $errMsg = $_.Exception.Message
                if ($_.Exception.InnerException) {
                    $errMsg = $_.Exception.InnerException.Message
                }
                $resultsMap[$job.Target].Status = "Error"
                $resultsMap[$job.Target].Error  = $errMsg
                [void]$nextPending.Add($job.Target)
            } finally {
                if ($job.Ping) {
                    try { $job.Ping.Dispose() } catch { }
                }
            }
        }
        $roundSw.Stop()

        $pendingTargets = @($nextPending)
    }

    $ordered = New-Object System.Collections.ArrayList
    foreach ($t in $Targets) {
        [void]$ordered.Add($resultsMap[$t])
    }
    return $ordered.ToArray()
}

function Invoke-ParallelDnsResolve {
    param(
        [object[]]$Queries,
        [int]$MaxThreads = 6,
        [hashtable]$CancelFlag = $null
    )

    if (-not $Queries -or $Queries.Count -eq 0) {
        return @()
    }

    $workerScript = {
        param($Query)
        $res = [PSCustomObject]@{
            Label        = $Query.Label
            Name         = $Query.Name
            Server       = $Query.Server
            Success      = $false
            Records      = $null
            ErrorId      = $null
            ErrorType    = $null
            ErrorMessage = $null
            IsTimeout    = $false
        }
        try {
            $params = @{
                Name        = $Query.Name
                ErrorAction = "Stop"
            }
            if ($Query.Server)       { $params["Server"]       = $Query.Server }
            if ($Query.Type)         { $params["Type"]         = $Query.Type }
            if ($Query.QuickTimeout) { $params["QuickTimeout"] = $true }
            if ($Query.DnsOnly)      { $params["DnsOnly"]      = $true }

            $dnsResult = Resolve-DnsName @params
            if ($dnsResult) {
                $res.Success = $true
                $res.Records = $dnsResult
            }
        } catch [System.ComponentModel.Win32Exception] {
            $res.ErrorId      = $_.FullyQualifiedErrorId
            $res.ErrorType    = $_.Exception.GetType().FullName
            $res.ErrorMessage = $_.Exception.Message
            if ($_.FullyQualifiedErrorId -and $_.FullyQualifiedErrorId.StartsWith("ERROR_TIMEOUT")) {
                $res.IsTimeout = $true
            }
        } catch {
            $res.ErrorId      = $_.FullyQualifiedErrorId
            $res.ErrorType    = $_.Exception.GetType().FullName
            $res.ErrorMessage = $_.Exception.Message
            if ($_.FullyQualifiedErrorId -and $_.FullyQualifiedErrorId.StartsWith("ERROR_TIMEOUT")) {
                $res.IsTimeout = $true
            }
        }
        return $res
    }

    # Single query fast-path: avoid creating a sub-pool
    if ($Queries.Count -eq 1) {
        return @(& $workerScript $Queries[0])
    }

    $poolSize = [Math]::Min($MaxThreads, $Queries.Count)
    $localPool = [runspacefactory]::CreateRunspacePool(1, $poolSize)
    try { $localPool.ApartmentState = "MTA" } catch { }
    try { $localPool.ThreadOptions  = "ReuseThread" } catch { }
    $localPool.Open()

    $workerScriptText = $workerScript.ToString()
    $jobs = New-Object System.Collections.ArrayList
    try {
        foreach ($q in $Queries) {
            if ($CancelFlag -and $CancelFlag.Cancelled) { break }
            $ps = [powershell]::Create()
            $ps.RunspacePool = $localPool
            [void]$ps.AddScript($workerScriptText).AddParameter("Query", $q)
            $handle = $ps.BeginInvoke()
            [void]$jobs.Add([PSCustomObject]@{
                Query      = $q
                PowerShell = $ps
                Handle     = $handle
            })
        }

        $results = New-Object System.Collections.ArrayList
        foreach ($job in $jobs) {
            try {
                while (-not $job.Handle.IsCompleted) {
                    if ($CancelFlag -and $CancelFlag.Cancelled) {
                        $job.PowerShell.BeginStop($null, $null) | Out-Null
                        break
                    }
                    Start-Sleep -Milliseconds 25
                }

                if ($CancelFlag -and $CancelFlag.Cancelled -and -not $job.Handle.IsCompleted) {
                    [void]$results.Add([PSCustomObject]@{
                        Label        = $job.Query.Label
                        Name         = $job.Query.Name
                        Server       = $job.Query.Server
                        Success      = $false
                        Records      = $null
                        ErrorId      = "CANCELLED"
                        ErrorType    = "Cancelled"
                        ErrorMessage = "Cancelled by user"
                        IsTimeout    = $false
                    })
                } else {
                    $output = $job.PowerShell.EndInvoke($job.Handle)
                    if ($output -and $output.Count -gt 0) {
                        [void]$results.Add($output[0])
                    } else {
                        [void]$results.Add([PSCustomObject]@{
                            Label        = $job.Query.Label
                            Name         = $job.Query.Name
                            Server       = $job.Query.Server
                            Success      = $false
                            Records      = $null
                            ErrorId      = "NO_OUTPUT"
                            ErrorType    = "Empty"
                            ErrorMessage = "No result returned"
                            IsTimeout    = $false
                        })
                    }
                }
            } catch {
                [void]$results.Add([PSCustomObject]@{
                    Label        = $job.Query.Label
                    Name         = $job.Query.Name
                    Server       = $job.Query.Server
                    Success      = $false
                    Records      = $null
                    ErrorId      = $_.FullyQualifiedErrorId
                    ErrorType    = $_.Exception.GetType().FullName
                    ErrorMessage = $_.Exception.Message
                    IsTimeout    = $false
                })
            } finally {
                try { $job.PowerShell.Dispose() } catch { }
            }
        }
        return $results.ToArray()
    } finally {
        try { $localPool.Close() } catch { }
        try { $localPool.Dispose() } catch { }
    }
}

function Invoke-ParallelTcpConnect {
    param(
        [object[]]$Targets,
        [int]$TimeoutMs = 3000,
        [hashtable]$CancelFlag = $null
    )

    if (-not $Targets -or $Targets.Count -eq 0) {
        return @()
    }

    $overallSw = [System.Diagnostics.Stopwatch]::StartNew()
    $attempts  = New-Object System.Collections.ArrayList

    foreach ($t in $Targets) {
        $tcpClient = New-Object System.Net.Sockets.TcpClient
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            $ar = $tcpClient.BeginConnect($t.Host, $t.Port, $null, $null)
            [void]$attempts.Add([PSCustomObject]@{
                Target      = $t
                Client      = $tcpClient
                AsyncResult = $ar
                Stopwatch   = $sw
                StartError  = $null
            })
        } catch {
            $sw.Stop()
            try { $tcpClient.Close() } catch { }
            [void]$attempts.Add([PSCustomObject]@{
                Target      = $t
                Client      = $null
                AsyncResult = $null
                Stopwatch   = $sw
                StartError  = $_.Exception.Message
            })
        }
    }

    $results = New-Object System.Collections.ArrayList
    foreach ($a in $attempts) {
        $connected = $false
        $errMsg    = $a.StartError
        try {
            if ($a.AsyncResult -and $a.Client) {
                $remaining = [Math]::Max(0, $TimeoutMs - [int]$overallSw.ElapsedMilliseconds)
                $signaled  = $false
                if (-not ($CancelFlag -and $CancelFlag.Cancelled)) {
                    $signaled = $a.AsyncResult.AsyncWaitHandle.WaitOne($remaining, $false)
                }
                if ($signaled) {
                    $a.Client.EndConnect($a.AsyncResult)
                    $connected = $a.Client.Connected
                } else {
                    $errMsg = "Connection timed out (${TimeoutMs}ms)"
                }
            }
        } catch {
            $errMsg = $_.Exception.Message
        } finally {
            $a.Stopwatch.Stop()
            if ($a.AsyncResult -and $a.AsyncResult.AsyncWaitHandle) {
                try { $a.AsyncResult.AsyncWaitHandle.Close() } catch { }
            }
            if ($a.Client) {
                try { $a.Client.Close() } catch { }
            }
        }

        [void]$results.Add([PSCustomObject]@{
            Name        = $a.Target.Name
            Host        = $a.Target.Host
            Port        = $a.Target.Port
            Connected   = $connected
            RoundtripMs = [int]$a.Stopwatch.ElapsedMilliseconds
            Error       = $errMsg
        })
    }

    return $results.ToArray()
}
