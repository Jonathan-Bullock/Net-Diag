#Requires -RunAsAdministrator

# --- Configuration ---
$AppName     = "NetDiag"
$AppVersion  = "15.3"
$Publisher   = "Jo-Labs"
$DownloadUrl = "https://jo-labs.net/NetDiag-V15.3.exe"
$ExeName     = "netdiag-v15.3.exe"

$InstallDir  = "C:\Program Files\$AppName"
$ExePath     = Join-Path $InstallDir $ExeName
$UninstPath  = Join-Path $InstallDir "uninstall.ps1"
$RegPath     = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$AppName"
$StartMenu   = "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\$AppName.lnk"

# 1. Create the directory under C:\Program Files
if (-not (Test-Path $InstallDir)) {
    New-Item -Path $InstallDir -ItemType Directory -Force | Out-Null
}

# 2. Download the executable into the folder
Invoke-WebRequest -Uri $DownloadUrl -OutFile $ExePath

# 3. Create an uninstall script so the Add/Remove Programs "Uninstall" button works
$UninstScript = @"
Remove-Item -Path '$StartMenu' -Force -ErrorAction SilentlyContinue
Remove-Item -Path '$RegPath' -Recurse -Force -ErrorAction SilentlyContinue
Start-Process powershell -ArgumentList "-NoProfile -Command `"Start-Sleep -Seconds 2; Remove-Item -Path '$InstallDir' -Recurse -Force`"" -WindowStyle Hidden
"@
Set-Content -Path $UninstPath -Value $UninstScript -Encoding UTF8

# 4. Add registry keys so it appears in Add/Remove Programs (Apps & Features)
New-Item -Path $RegPath -Force | Out-Null
New-ItemProperty -Path $RegPath -Name "DisplayName"     -Value $AppName -PropertyType String -Force | Out-Null
New-ItemProperty -Path $RegPath -Name "DisplayVersion"  -Value $AppVersion -PropertyType String -Force | Out-Null
New-ItemProperty -Path $RegPath -Name "Publisher"       -Value $Publisher -PropertyType String -Force | Out-Null
New-ItemProperty -Path $RegPath -Name "InstallLocation" -Value $InstallDir -PropertyType String -Force | Out-Null
New-ItemProperty -Path $RegPath -Name "DisplayIcon"     -Value $ExePath -PropertyType String -Force | Out-Null
New-ItemProperty -Path $RegPath -Name "UninstallString" -Value "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$UninstPath`"" -PropertyType String -Force | Out-Null
New-ItemProperty -Path $RegPath -Name "NoModify"        -Value 1 -PropertyType DWord -Force | Out-Null
New-ItemProperty -Path $RegPath -Name "NoRepair"        -Value 1 -PropertyType DWord -Force | Out-Null

# 5. Create the Start Menu shortcut
$WshShell = New-Object -ComObject WScript.Shell
$Shortcut = $WshShell.CreateShortcut($StartMenu)
$Shortcut.TargetPath = $ExePath
$Shortcut.WorkingDirectory = $InstallDir
$Shortcut.IconLocation = "$ExePath,0"
$Shortcut.Save()

Write-Host "$AppName has been installed to $InstallDir." -ForegroundColor Green
