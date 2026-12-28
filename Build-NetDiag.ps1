<#
.SYNOPSIS
    Builds NetDiag release artifacts from the modular src/ tree.
.DESCRIPTION
    Generates:
      1. dist/NetDiag-V<Version>.ps1       - Self-contained single-file GUI script (PS2EXE-ready)
      2. dist/Standalone-Tests/<Test>.ps1  - Zero-dependency standalone test scripts for RMM / CLI / external systems
      3. dist/NetDiag-V<Version>.exe       - Optional compiled GUI executable when -CompileExe is specified (requires PS2EXE)
         Automatically embeds the Jo-Labs icon from src/Assets/jo-labs.ico (sourced from https://jo-labs.net/).
.PARAMETER Version
    Release version string (default: 17.11).
.PARAMETER CompileExe
    Compiles dist/NetDiag-V<Version>.exe via PS2EXE using the Jo-Labs icon.
.PARAMETER IconPath
    Optional custom .ico/.png/.jpg path to embed into the compiled .exe (defaults to src/Assets/jo-labs.ico).
.PARAMETER RefreshIcon
    Re-downloads the latest logo/favicon from https://jo-labs.net/ and regenerates src/Assets/jo-labs.ico.
.PARAMETER OutputDir
    Optional custom output directory (defaults to dist/).
.EXAMPLE
    .\Build-NetDiag.ps1
.EXAMPLE
    .\Build-NetDiag.ps1 -CompileExe
.EXAMPLE
    .\Build-NetDiag.ps1 -CompileExe -RefreshIcon
#>
param(
    [string]$Version = "17.11",
    [switch]$CompileExe,
    [string]$IconPath = "",
    [switch]$RefreshIcon,
    [string]$OutputDir = ""
)

$ErrorActionPreference = "Stop"

# Ensure TLS 1.2 for downloading icon updates on Windows PowerShell 5.1
try {
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
} catch { }

$repoRoot      = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$srcDir        = Join-Path $repoRoot "src"
$coreDir       = Join-Path $srcDir "Core"
$testsDir      = Join-Path $srcDir "Tests"
$assetsDir     = Join-Path $srcDir "Assets"
$defaultIco    = Join-Path $assetsDir "jo-labs.ico"
$distDir       = if ($OutputDir) { $OutputDir } else { Join-Path $repoRoot "dist" }
$standaloneDir = Join-Path $distDir "Standalone-Tests"

New-Item -Path $distDir       -ItemType Directory -Force | Out-Null
New-Item -Path $standaloneDir -ItemType Directory -Force | Out-Null

function Convert-ImageToMultiResIco {
    param(
        [string]$SourceImagePath,
        [string]$DestinationIcoPath,
        [int[]]$Sizes = @(16, 24, 32, 48, 64, 128, 256)
    )

    Add-Type -AssemblyName System.Drawing
    $destDir = Split-Path -Path $DestinationIcoPath -Parent
    if ($destDir -and -not (Test-Path -Path $destDir)) {
        New-Item -Path $destDir -ItemType Directory -Force | Out-Null
    }

    $srcImg = [System.Drawing.Image]::FromFile($SourceImagePath)
    try {
        # Center-crop to square if source image is non-square (e.g., portrait logo.jpg)
        $side = [Math]::Min($srcImg.Width, $srcImg.Height)
        $srcX = [int][Math]::Floor(($srcImg.Width  - $side) / 2)
        $srcY = [int][Math]::Floor(($srcImg.Height - $side) / 2)
        $srcRect = New-Object System.Drawing.Rectangle($srcX, $srcY, $side, $side)

        $frames = New-Object System.Collections.ArrayList
        foreach ($sz in $Sizes) {
            $bmp = New-Object System.Drawing.Bitmap($sz, $sz, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
            $g   = [System.Drawing.Graphics]::FromImage($bmp)
            try {
                $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                $g.SmoothingMode     = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
                $g.PixelOffsetMode   = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
                $dstRect = New-Object System.Drawing.Rectangle(0, 0, $sz, $sz)
                $g.DrawImage($srcImg, $dstRect, $srcRect, [System.Drawing.GraphicsUnit]::Pixel)
            } finally {
                $g.Dispose()
            }

            try {
                if ($sz -ge 256) {
                    $pngStream = New-Object System.IO.MemoryStream
                    $bmp.Save($pngStream, [System.Drawing.Imaging.ImageFormat]::Png)
                    $frameBytes = $pngStream.ToArray()
                    $pngStream.Dispose()
                } else {
                    # Classic 32-bit BGRA BMP-DIB + 1bpp AND mask for universal PS2EXE / .NET 4.8 compatibility
                    $dibStream = New-Object System.IO.MemoryStream
                    $bw = New-Object System.IO.BinaryWriter($dibStream)
                    $bw.Write([uint32]40)            # biSize
                    $bw.Write([int32]$sz)            # biWidth
                    $bw.Write([int32]($sz * 2))      # biHeight (XOR + AND)
                    $bw.Write([uint16]1)             # biPlanes
                    $bw.Write([uint16]32)            # biBitCount
                    $bw.Write([uint32]0)             # biCompression (BI_RGB)
                    $bw.Write([uint32]($sz * $sz * 4))
                    $bw.Write([int32]0); $bw.Write([int32]0); $bw.Write([uint32]0); $bw.Write([uint32]0)

                    $andStride = [int]([Math]::Floor(($sz + 31) / 32) * 4)
                    $andMask   = New-Object byte[] ($andStride * $sz)
                    for ($y = $sz - 1; $y -ge 0; $y--) {
                        $rowOff = ($sz - 1 - $y) * $andStride
                        for ($x = 0; $x -lt $sz; $x++) {
                            $px = $bmp.GetPixel($x, $y)
                            $bw.Write([byte]$px.B)
                            $bw.Write([byte]$px.G)
                            $bw.Write([byte]$px.R)
                            $bw.Write([byte]$px.A)
                            if ($px.A -lt 128) {
                                $byteIdx = $rowOff + [int][Math]::Floor($x / 8)
                                $bitMask = [byte](0x80 -shr ($x % 8))
                                $andMask[$byteIdx] = $andMask[$byteIdx] -bor $bitMask
                            }
                        }
                    }
                    $bw.Write($andMask)
                    $bw.Flush()
                    $frameBytes = $dibStream.ToArray()
                    $bw.Dispose()
                    $dibStream.Dispose()
                }
                [void]$frames.Add([PSCustomObject]@{ Size = $sz; Data = $frameBytes })
            } finally {
                $bmp.Dispose()
            }
        }

        $icoStream = New-Object System.IO.FileStream($DestinationIcoPath, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write)
        $iw = New-Object System.IO.BinaryWriter($icoStream)
        try {
            $iw.Write([uint16]0)
            $iw.Write([uint16]1)
            $iw.Write([uint16]$frames.Count)

            $offset = [uint32](6 + (16 * $frames.Count))
            foreach ($fr in $frames) {
                $dim = if ($fr.Size -ge 256) { [byte]0 } else { [byte]$fr.Size }
                $iw.Write($dim)
                $iw.Write($dim)
                $iw.Write([byte]0)
                $iw.Write([byte]0)
                $iw.Write([uint16]1)
                $iw.Write([uint16]32)
                $iw.Write([uint32]$fr.Data.Length)
                $iw.Write($offset)
                $offset += [uint32]$fr.Data.Length
            }
            foreach ($fr in $frames) {
                $iw.Write([byte[]]$fr.Data)
            }
        } finally {
            $iw.Dispose()
            $icoStream.Dispose()
        }
    } finally {
        $srcImg.Dispose()
    }
}

function Resolve-NetDiagIconFile {
    param(
        [string]$CustomIconPath,
        [string]$DefaultIcoPath,
        [switch]$ForceRefresh
    )

    if ($CustomIconPath) {
        if (-not (Test-Path -Path $CustomIconPath)) {
            throw "Specified -IconPath does not exist: $CustomIconPath"
        }
        $ext = [System.IO.Path]::GetExtension($CustomIconPath).ToLowerInvariant()
        if ($ext -eq ".ico") {
            return (Resolve-Path -Path $CustomIconPath).Path
        }
        $tmpIco = Join-Path $env:TEMP ("NetDiag-CustomIcon-" + [Guid]::NewGuid().ToString("N") + ".ico")
        Convert-ImageToMultiResIco -SourceImagePath (Resolve-Path -Path $CustomIconPath).Path -DestinationIcoPath $tmpIco
        return $tmpIco
    }

    if ($ForceRefresh -or -not (Test-Path -Path $DefaultIcoPath)) {
        Write-Host "Fetching Jo-Labs logo/icon from https://jo-labs.net/..." -ForegroundColor Cyan
        $urls   = @("https://jo-labs.net/assets/img/favicon.png", "https://jo-labs.net/logo.jpg")
        $tmpImg = Join-Path $env:TEMP ("jo-labs-logo-" + [Guid]::NewGuid().ToString("N") + ".img")
        $fetched = $false
        foreach ($u in $urls) {
            try {
                Invoke-WebRequest -Uri $u -OutFile $tmpImg -UseBasicParsing -TimeoutSec 15 -ErrorAction Stop
                if ((Test-Path -Path $tmpImg) -and (Get-Item -Path $tmpImg).Length -gt 0) {
                    Convert-ImageToMultiResIco -SourceImagePath $tmpImg -DestinationIcoPath $DefaultIcoPath
                    Write-Host "  Updated icon from $u -> $DefaultIcoPath" -ForegroundColor Green
                    $fetched = $true
                    break
                }
            } catch {
                Write-Warning "Could not fetch icon from ${u}: $($_.Exception.Message)"
            } finally {
                Remove-Item -Path $tmpImg -Force -ErrorAction SilentlyContinue
            }
        }
        if (-not $fetched -and -not (Test-Path -Path $DefaultIcoPath)) {
            Write-Warning "Could not download Jo-Labs icon; compiling without a custom icon."
            return $null
        }
    }

    if (Test-Path -Path $DefaultIcoPath) {
        return (Resolve-Path -Path $DefaultIcoPath).Path
    }
    return $null
}

# Load registry so the build is driven by the exact same single source of truth
. (Join-Path $coreDir "TestRegistry.ps1")
$registry = @(Get-NetDiagTestRegistry)

function Get-FunctionSource {
    param(
        [string]$FilePath,
        [string]$FunctionName
    )
    $tokens = $null
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($FilePath, [ref]$tokens, [ref]$errors)
    if ($errors -and $errors.Count -gt 0) {
        throw "Parse error in ${FilePath}: $($errors[0].Message)"
    }
    $fnAst = $ast.FindAll({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $FunctionName
    }, $true) | Select-Object -First 1
    if (-not $fnAst) {
        throw "Function '$FunctionName' not found in $FilePath"
    }
    return $fnAst.Extent.Text
}

# Refresh icon ahead of bundling if requested
$resolvedIcon = $null
if ($RefreshIcon -or $CompileExe -or $IconPath) {
    $resolvedIcon = Resolve-NetDiagIconFile -CustomIconPath $IconPath -DefaultIcoPath $defaultIco -ForceRefresh:$RefreshIcon
}

# 1. Build single-file bundled GUI script: dist/NetDiag-V<Version>.ps1
Write-Host "Building single-file GUI bundle for NetDiag v$Version..." -ForegroundColor Cyan

$inlinedParts = New-Object System.Collections.ArrayList
[void]$inlinedParts.Add("#region BUNDLED_MODULES (Generated by Build-NetDiag.ps1 - do not edit directly; edit files in src/)")

foreach ($coreFile in @("ParallelHelpers.ps1", "SharedContext.ps1", "TestRegistry.ps1", "Installer.ps1", "SiteConfig.ps1", "NetworkTools.ps1")) {
    $p = Join-Path $coreDir $coreFile
    $content = (Get-Content -Path $p -Raw).Trim()
    if ($coreFile -eq "TestRegistry.ps1") {
        $content = $content -replace '\$script:NetDiagVersion\s*=\s*"[^"]+"', "`$script:NetDiagVersion = `"$Version`""
    }
    [void]$inlinedParts.Add("`r`n# --- Source: src/Core/$coreFile ---`r`n$content")
}

foreach ($entry in $registry) {
    $p = Join-Path $testsDir $entry.File
    $content = (Get-Content -Path $p -Raw).Trim()
    [void]$inlinedParts.Add("`r`n# --- Source: src/Tests/$($entry.File) ---`r`n$content")
}
[void]$inlinedParts.Add("`r`n#endregion BUNDLED_MODULES")

$guiSource = Get-Content -Path (Join-Path $srcDir "NetDiag-GUI.ps1") -Raw
$pattern   = '(?s)#region MODULE_LOAD.*?#endregion MODULE_LOAD'
if ($guiSource -notmatch $pattern) {
    throw "Could not locate #region MODULE_LOAD ... #endregion MODULE_LOAD in src/NetDiag-GUI.ps1"
}

$inlinedBlock = $inlinedParts -join "`r`n"
$bundledGui   = [regex]::Replace($guiSource, $pattern, { param($m) $inlinedBlock })

$bundlePath = Join-Path $distDir "NetDiag-V$Version.ps1"
Set-Content -Path $bundlePath -Value $bundledGui -Encoding UTF8
Write-Host "  Created: $bundlePath" -ForegroundColor Green

# 2. Build zero-dependency standalone scripts for external systems (RMM / Intune / CLI)
Write-Host "Building standalone test scripts..." -ForegroundColor Cyan
$helpersPath = Join-Path $coreDir "ParallelHelpers.ps1"

foreach ($entry in $registry) {
    $testFilePath = Join-Path $testsDir $entry.File
    $testSource   = (Get-Content -Path $testFilePath -Raw).Trim()

    $parts = New-Object System.Collections.ArrayList
    [void]$parts.Add("# NetDiag v$Version - Standalone Test: $($entry.Name)")
    [void]$parts.Add("# Generated by Build-NetDiag.ps1 from src/Tests/$($entry.File)")
    [void]$parts.Add("# Self-contained (zero external file dependencies) for CLI, Datto RMM, Intune, and automation.")
    [void]$parts.Add("# Usage:")
    [void]$parts.Add("#   .\$($entry.File)              # Run and print colorized console output (exit 0=PASS, 1=FAIL)")
    [void]$parts.Add("#   .\$($entry.File) -AsJson      # Output structured JSON for RMM / monitoring ingestion")
    [void]$parts.Add("#   .\$($entry.File) -DattoRmm    # Output wrapped in <-Start Result-> / <-End Result-> markers")
    [void]$parts.Add("#   .\$($entry.File) -PassThru    # Return the raw PSCustomObject to the pipeline")
    [void]$parts.Add("#   . .\$($entry.File)            # Dot-source to load $($entry.Command) without running it")
    [void]$parts.Add("")
    [void]$parts.Add("param(")
    [void]$parts.Add("    [switch]`$AsJson,")
    [void]$parts.Add("    [switch]`$DattoRmm,")
    [void]$parts.Add("    [switch]`$PassThru,")
    [void]$parts.Add("    [switch]`$Quiet")
    [void]$parts.Add(")")
    [void]$parts.Add("")

    foreach ($helperName in $entry.Helpers) {
        $helperCode = Get-FunctionSource -FilePath $helpersPath -FunctionName $helperName
        [void]$parts.Add("# --- Inlined Helper: $helperName ---")
        [void]$parts.Add($helperCode)
        [void]$parts.Add("")
    }

    [void]$parts.Add("# --- Test Implementation ---")
    [void]$parts.Add($testSource)
    [void]$parts.Add("")
    [void]$parts.Add("# Execute when run directly (skip auto-run when dot-sourced)")
    [void]$parts.Add("if (`$MyInvocation.InvocationName -ne '.') {")
    [void]$parts.Add("    `$result = $($entry.Command)")
    [void]$parts.Add("    if (`$AsJson) {")
    [void]$parts.Add("        `$result | ConvertTo-Json -Depth 6")
    [void]$parts.Add("    } elseif (`$DattoRmm) {")
    [void]$parts.Add("        Write-Host '<-Start Result->'")
    [void]$parts.Add("        foreach (`$line in `$result.Lines) { Write-Host `$line.Text }")
    [void]$parts.Add("        Write-Host '<-End Result->'")
    [void]$parts.Add("    } elseif (`$PassThru) {")
    [void]$parts.Add("        `$result")
    [void]$parts.Add("    } elseif (-not `$Quiet) {")
    [void]$parts.Add("        foreach (`$line in `$result.Lines) {")
    [void]$parts.Add("            `$fg = switch (`$line.Color) {")
    [void]$parts.Add("                'Green'      { 'Green' }")
    [void]$parts.Add("                'Red'        { 'Red' }")
    [void]$parts.Add("                'Blue'       { 'Cyan' }")
    [void]$parts.Add("                'DarkOrange' { 'Yellow' }")
    [void]$parts.Add("                'DimGray'    { 'DarkGray' }")
    [void]$parts.Add("                default      { 'White' }")
    [void]$parts.Add("            }")
    [void]$parts.Add("            Write-Host `$line.Text -ForegroundColor `$fg")
    [void]$parts.Add("        }")
    [void]$parts.Add("    }")
    [void]$parts.Add("    if (`$result.Passed -or `$result.Skipped) { exit 0 } else { exit 1 }")
    [void]$parts.Add("}")

    $outTestPath = Join-Path $standaloneDir $entry.File
    Set-Content -Path $outTestPath -Value ($parts -join "`r`n") -Encoding UTF8
    Write-Host "  Created: $outTestPath" -ForegroundColor Green
}

# 3. Optional PS2EXE compilation (embeds Jo-Labs icon from src/Assets/jo-labs.ico)
if ($CompileExe) {
    $ps2exeCmd = Get-Command -Name "Invoke-PS2EXE" -ErrorAction SilentlyContinue
    if (-not $ps2exeCmd) {
        $ps2exeCmd = Get-Command -Name "ps2exe" -ErrorAction SilentlyContinue
    }
    if (-not $ps2exeCmd) {
        Write-Warning "PS2EXE is not installed. Install it with: Install-Module ps2exe -Scope CurrentUser"
    } else {
        $exeOut = Join-Path $distDir "NetDiag-V$Version.exe"
        Write-Host "Compiling $exeOut via PS2EXE..." -ForegroundColor Cyan
        $ps2exeParams = @{
            inputFile  = $bundlePath
            outputFile = $exeOut
            noConsole  = $true
            title      = "NetDiag v$Version"
            product    = "NetDiag"
            company    = "Jo-Labs"
            version    = "$Version.0.0"
        }
        if ($resolvedIcon -and (Test-Path -Path $resolvedIcon)) {
            $ps2exeParams["iconFile"] = $resolvedIcon
            Write-Host "  Embedding icon: $resolvedIcon" -ForegroundColor Cyan
        }
        & $ps2exeCmd @ps2exeParams
        Write-Host "  Created: $exeOut" -ForegroundColor Green
    }
}

Write-Host "`nBuild complete for NetDiag v$Version." -ForegroundColor Green
