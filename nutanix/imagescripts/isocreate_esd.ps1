# Powershell 7 required
[CmdletBinding()]
param (
    [string]$VirtIO_ISO       = "C:\ISOs\virtio-win.iso",
    [string]$VirtIO_Extracted = "C:\ISOs\virtio-win",
    [string]$Windows_ISO_Dir  = "C:\ISOs\win",
    [string]$OutputIsoDir     = "C:\ISOfinal",
    [string]$UnattendTemplate = "C:\vscode\nutanix\autoattend\autoattend.xml",
    [string]$AdminPassword    = \"CHANGE_ME_BEFORE_BUILD\",
    [string]$OscdimgPath      = "C:\Program Files (x86)\Windows Kits\Assessment and Deployment Kit\Deployment Tools\amd64\Oscdimg\oscdimg.exe"
)

$ErrorActionPreference = "Stop"

$bootDriverList = @("viostor", "vioscsi")
$fullDriverList = @("viostor", "vioscsi", "NetKVM", "balloon", "vioserial", "viogpu", "viorng", "pvpanic")

if (-not (Test-Path $OutputIsoDir)) { New-Item -ItemType Directory -Path $OutputIsoDir -Force | Out-Null }

Write-Host "Cleaning up stale mounts..." -ForegroundColor Cyan
Get-WindowsImage -Mounted | ForEach-Object { Dismount-WindowsImage -Path $_.Path -Discard -ErrorAction SilentlyContinue | Out-Null }
dism.exe /Cleanup-Wim | Out-Null

# =====================================================================
# 1. Prepare VirtIO Drivers
# =====================================================================
if (-not (Test-Path $VirtIO_Extracted)) {
    Write-Host "Extracting VirtIO ISO..." -ForegroundColor Cyan
    New-Item -ItemType Directory -Path $VirtIO_Extracted -Force | Out-Null
    $virtioMount = Mount-DiskImage -ImagePath $VirtIO_ISO -PassThru
    Start-Sleep 2
    $virtioDrive = ($virtioMount | Get-Volume).DriveLetter
    robocopy "${virtioDrive}:\" $VirtIO_Extracted /E /R:3 /W:5 /A-:R | Out-Null
    Dismount-DiskImage -ImagePath $VirtIO_ISO | Out-Null
}

# =====================================================================
# 2. Process Base Windows ISO
# =====================================================================
$windowsISOs = Get-ChildItem -Path $Windows_ISO_Dir -Filter *.iso
if ($windowsISOs.Count -eq 0) { throw "No ISOs found in $Windows_ISO_Dir." }

foreach ($isoItem in $windowsISOs) {
    $Windows_ISO = $isoItem.FullName
    $isoName     = $isoItem.Name

    Write-Host "`n=======================================================" -ForegroundColor Cyan
    Write-Host "Processing Base Windows ISO: $isoName" -ForegroundColor Cyan
    Write-Host "=======================================================" -ForegroundColor Cyan

    $tempBase = Join-Path $ENV:TEMP "Slipstream"
    if (Test-Path $tempBase) { Remove-Item -Path $tempBase -Recurse -Force -ErrorAction SilentlyContinue }

    $winExtractPath = Join-Path $tempBase "Windows"
    $stageBootPath  = Join-Path $tempBase "VirtIO_BootStage"
    $stageOSPath    = Join-Path $tempBase "VirtIO_OSStage"

    New-Item -ItemType Directory -Path $winExtractPath -Force | Out-Null
    New-Item -ItemType Directory -Path $stageBootPath -Force | Out-Null
    New-Item -ItemType Directory -Path $stageOSPath -Force | Out-Null

    if ($isoName.contains("2025")) {
        $driverarch = "2k25"; $productkey = "TVRH6-WHNXV-R9WG3-9XRFY-MY832"
    } elseif ($isoName.contains("11")) {
        $driverarch = "w11"; $productkey = "W269N-WFGWX-YVC9B-4J6C9-T83GX"
    } else {
        $driverarch = "2k22"; $productkey = ""
    }

    $hwarch  = if ($isoName -match "arm64") { "ARM64" } else { "amd64" }
    $archDir = if ($isoName -match "arm64") { "arm64" } else { "amd64" }

    function Stage-DriverGroup ($driverNames, $destination) {
        foreach ($driver in $driverNames) {
            $src = Join-Path $VirtIO_Extracted "$driver\$driverarch\$hwarch"
            if ((-not (Test-Path $src)) -and ($hwarch -eq "ARM64")) { $src = Join-Path $VirtIO_Extracted "$driver\w11\ARM64" }
            if (-not (Test-Path $src)) { $src = Join-Path $VirtIO_Extracted "$driver\$driverarch\$archDir" }
            if (Test-Path $src) { robocopy $src (Join-Path $destination $driver) /E /R:2 /W:2 /A-:R | Out-Null }
        }
    }

    Stage-DriverGroup $bootDriverList $stageBootPath
    Stage-DriverGroup $fullDriverList $stageOSPath

    Write-Host "Mounting and extracting Windows ISO..." -ForegroundColor Green
    $winMount = Mount-DiskImage -ImagePath $Windows_ISO -PassThru
    Start-Sleep 2
    $winDrive = ($winMount | Get-Volume).DriveLetter
    robocopy "${winDrive}:\" $winExtractPath /E /R:3 /W:5 /A-:R | Out-Null
    Dismount-DiskImage -ImagePath $Windows_ISO | Out-Null

    # =====================================================================
    # 3. Slipstream Storage Drivers into boot.wim
    # =====================================================================
    $bootWimPath = Join-Path $winExtractPath "sources\boot.wim"
    foreach ($bIndex in (Get-WindowsImage -ImagePath $bootWimPath)) {
        Write-Host "Injecting boot drivers into boot.wim Index $($bIndex.ImageIndex)..." -ForegroundColor Green
        $mountPoint = Join-Path $tempBase "Mount_Boot_$($bIndex.ImageIndex)_$([guid]::NewGuid().ToString('N').Substring(0,6))"
        New-Item -ItemType Directory -Path $mountPoint -Force | Out-Null
        
        $isMounted = $false
        try {
            Mount-WindowsImage -Path $mountPoint -ImagePath $bootWimPath -Index $bIndex.ImageIndex | Out-Null
            $isMounted = $true

            Add-WindowsDriver -Path $mountPoint -Driver $stageBootPath -Recurse -ForceUnsigned | Out-Null
            
            # Disable WinPE crash reboot
            $systemHive = Join-Path $mountPoint "Windows\System32\config\SYSTEM"
            if (Test-Path $systemHive) {
                reg.exe load HKLM\OFFLINE_SYSTEM "$systemHive" | Out-Null
                Set-ItemProperty -Path "HKLM:\OFFLINE_SYSTEM\ControlSet001\Control\CrashControl" -Name "AutoReboot" -Value 0 -Type DWord -Force
                Set-ItemProperty -Path "HKLM:\OFFLINE_SYSTEM\ControlSet001\Control\CrashControl" -Name "CrashDumpEnabled" -Value 1 -Type DWord -Force
                [GC]::Collect()
                [GC]::WaitForPendingFinalizers()
                reg.exe unload HKLM\OFFLINE_SYSTEM | Out-Null
            }

            # Save and clean up
            Dismount-WindowsImage -Path $mountPoint -Save -CheckIntegrity | Out-Null
            $isMounted = $false
        }
        finally {
            # Only discard if an error occurred before -Save completed
            if ($isMounted) {
                try {
                    Dismount-WindowsImage -Path $mountPoint -Discard | Out-Null
                } catch {
                    & dism.exe /Unmount-Image /MountDir:"$mountPoint" /Discard 2>$null | Out-Null
                }
            }
            Remove-Item -Path $mountPoint -Recurse -Force -ErrorAction SilentlyContinue
        }
    }


    # =====================================================================
    # 4. Slipstream Full Drivers into install.wim
    # =====================================================================
    $installWimPath = Join-Path $winExtractPath "sources\install.wim"
    $installIndexes = Get-WindowsImage -ImagePath $installWimPath

    foreach ($index in $installIndexes) {
        Write-Host "Injecting full OS drivers into install.wim Index $($index.ImageIndex)..." -ForegroundColor Green
        $mountPoint = Join-Path $tempBase "Mount_OS_$($index.ImageIndex)_$([guid]::NewGuid().ToString('N').Substring(0,6))"
        New-Item -ItemType Directory -Path $mountPoint -Force | Out-Null
        
        $isMounted = $false
        try {
            Mount-WindowsImage -Path $mountPoint -ImagePath $installWimPath -Index $index.ImageIndex | Out-Null
            $isMounted = $true

            Add-WindowsDriver -Path $mountPoint -Driver $stageOSPath -Recurse -ForceUnsigned | Out-Null

            Dismount-WindowsImage -Path $mountPoint -Save -CheckIntegrity | Out-Null
            $isMounted = $false
        }
        finally {
            if ($isMounted) {
                try {
                    Dismount-WindowsImage -Path $mountPoint -Discard | Out-Null
                } catch {
                    & dism.exe /Unmount-Image /MountDir:"$mountPoint" /Discard 2>$null | Out-Null
                }
            }
            Remove-Item -Path $mountPoint -Recurse -Force -ErrorAction SilentlyContinue
        }
    }


    # =====================================================================
    # 5. Export ALL Indices to a Combined install.esd
    # =====================================================================
    $stagingDir = Join-Path $tempBase "MediaStaging"
    New-Item -ItemType Directory -Path $stagingDir -Force | Out-Null
    
    Write-Host "`nStaging media & Exporting to ESD (This will take a while due to max compression)..." -ForegroundColor Cyan
    robocopy $winExtractPath $stagingDir /E /XF "install.wim" /R:2 /W:2 | Out-Null
    
    $exportedEsd = Join-Path $stagingDir "sources\install.esd"
    
    foreach ($index in $installIndexes) {
        Write-Host "-> Exporting Index $($index.ImageIndex) ($($index.ImageName)) to install.esd" -ForegroundColor Green
        $exportArgs = @(
            "/Export-Image",
            "/SourceImageFile:`"$installWimPath`"",
            "/SourceIndex:$($index.ImageIndex)",
            "/DestinationImageFile:`"$exportedEsd`"",
            "/Compress:Recovery",
            "/CheckIntegrity"
        )
        $proc = Start-Process -FilePath "dism.exe" -ArgumentList $exportArgs -Wait -NoNewWindow -PassThru
        if ($proc.ExitCode -ne 0) { throw "DISM ESD export failed on Index $($index.ImageIndex)" }
    }

    # =====================================================================
    # 6. Stage Tools & Autounattend (Dynamic Index Targeting)
    # =====================================================================
    # Stage VirtIO MSI
    $msiName = if ($archDir -eq "arm64") { "virtio-win-gt-arm64.msi" } else { "virtio-win-gt-x64.msi" }
    $srcMsi  = Join-Path $VirtIO_Extracted $msiName
    if (Test-Path $srcMsi) {
        $targetDir = Join-Path $stagingDir "Drivers"
        New-Item -ItemType Directory -Path $targetDir -Force | Out-Null
        Copy-Item -Path $srcMsi -Destination (Join-Path $targetDir $msiName) -Force
    }

    # Determine Target Unattend Index
    $targetIndex = 1
    if ($driverarch.contains("2k25")) {
        # Server OS logic
        $targetIndex = 2
        Write-Host "`nServer OS detected. Setting default Unattend install index to $targetIndex." -ForegroundColor Magenta
    } elseif ($driverarch.contains("w11")) {
        # Windows 11 logic - Find "Professional"
        $profEdition = $installIndexes | Where-Object { $_.ImageName -match "Professional" } | Select-Object -First 1
        if ($profEdition) {
            $targetIndex = $profEdition.ImageIndex
            Write-Host "`nWindows 11 detected. Setting Unattend install index to $($targetIndex) ($($profEdition.ImageName))." -ForegroundColor Magenta
        } else {
            Write-Warning "Windows 11 'Professional' not found. Defaulting to Index 1."
        }
    }
	
	$localScriptDir = Join-Path $stagingDir "sources\`$OEM$\`$\`$\Setup\Scripts"
	New-Item -ItemType Directory -Path $localScriptDir -Force | Out-Null
	Copy-Item -Path "C:\vscode\nutanix\scripts\postinstall.ps1" -Destination "$localScriptDir\postinstall.ps1" -Force

    # Inject Autounattend.xml
    if (Test-Path $UnattendTemplate) {
        $unattend = Get-Content -Path $UnattendTemplate -Raw
        $unattend = $unattend.Replace('YOUR_PASSWORD_HERE', $AdminPassword)
        $unattend = $unattend.Replace('YOUR_PRODUCT_KEY_HERE', $productkey)
        $unattend = $unattend.Replace('#IMAGE_INDEX_NUM#', [string]$targetIndex)
        $unattend = $unattend.Replace('IMAGE_INDEX_NUM', [string]$targetIndex)
        
        $destXml = Join-Path $stagingDir "autounattend.xml"
        [System.IO.File]::WriteAllText($destXml, $unattend, [System.Text.Encoding]::UTF8)
    }

    # =====================================================================
    # 7. Configure Zero-Prompt Bootloaders & Compile ISO
    # =====================================================================
    $bootfixFile = Join-Path $stagingDir "boot\bootfix.bin"
    if (Test-Path $bootfixFile) { Remove-Item -Path $bootfixFile -Force }

    $biosBoot = Join-Path $stagingDir "boot\etfsboot.com"
    $uefiBoot = Join-Path $stagingDir "efi\microsoft\boot\efisys_noprompt.bin"
    if (-not (Test-Path $uefiBoot)) { $uefiBoot = Join-Path $stagingDir "efi\microsoft\boot\efisys.bin" }

    $isoCleanName = ($isoName -replace '\.iso$', '') -replace '[^\w\s-]', '' -replace '\s+', '-'
    $finalIso     = Join-Path $OutputIsoDir "${isoCleanName}_Combined_virtio.iso"

    Write-Host "`nCompiling final Combined ISO via oscdimg..." -ForegroundColor Green
    $bootData = "2#p0,e,b$biosBoot#pEF,e,b$uefiBoot"
    $oscdArgs = @("-m", "-o", "-u1", "-udfver102", "-bootdata:$bootData", $stagingDir, $finalIso)

    $oscdProc = Start-Process -FilePath $OscdimgPath -ArgumentList $oscdArgs -Wait -NoNewWindow -PassThru
    if ($oscdProc.ExitCode -ne 0) { throw "oscdimg failed with exit code $($oscdProc.ExitCode)" }

    fsutil sparse setflag $finalIso 0 2>$null | Out-Null
    Write-Host "Successfully Created Combined ISO: $finalIso" -ForegroundColor Cyan
}

Write-Host "`nAll ISO builds finished successfully." -ForegroundColor Green
