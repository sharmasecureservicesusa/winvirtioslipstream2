# Powershell 7 Required

[CmdletBinding()]
param (
    [string]$VirtIO_ISO       = "C:\ISOs\virtio-win.iso",
    [string]$VirtIO_Extracted = "C:\ISOs\virtio-win",
    [string]$Windows_ISO_Dir  = "C:\ISOs\win",
    [string]$OutputIsoDir     = "C:\ISOfinal",
    [string]$TempIsoDir       = "C:\Output",
    [string]$UnattendTemplate = "C:\vscode\nutanix\autoattend\autoattend.xml",
    [string]$AdminPassword    = \"CHANGE_ME_BEFORE_BUILD\",
    [string]$OscdimgPath      = "C:\Program Files (x86)\Windows Kits\Assessment and Deployment Kit\Deployment Tools\amd64\Oscdimg\oscdimg.exe",
    [int]$ThrottleLimit       = 2
)

$ErrorActionPreference = "Stop"

# Define driver separation lists
$bootDriverList = @("viostor", "vioscsi")
$fullDriverList = @("viostor", "vioscsi", "NetKVM", "balloon", "vioserial", "viogpu", "viorng", "pvpanic")

# Ensure required output directories exist
@($OutputIsoDir, $TempIsoDir) | ForEach-Object {
    if (-not (Test-Path -LiteralPath $_)) {
        New-Item -ItemType Directory -Path $_ -Force | Out-Null
    }
}

# Pre-execution cleanup of any stale mounts from prior interrupted runs
Write-Host "Checking for stale WIM mounts..." -ForegroundColor Cyan
Get-WindowsImage -Mounted | ForEach-Object {
    Write-Warning "Discarding orphaned mount: $($_.Path)"
    Dismount-WindowsImage -Path $_.Path -Discard -ErrorAction SilentlyContinue | Out-Null
}
dism.exe /Cleanup-Wim | Out-Null
dism.exe /Cleanup-Mountpoints | Out-Null

# =====================================================================
# 1. Prepare / Extract VirtIO Drivers
# =====================================================================
if (-not (Test-Path -Path $VirtIO_Extracted -PathType Container)) {
    Write-Host "Extracting VirtIO Drivers from ISO..." -ForegroundColor Cyan
    New-Item -ItemType Directory -Path $VirtIO_Extracted -Force | Out-Null

    $virtioMount = Mount-DiskImage -ImagePath $VirtIO_ISO -PassThru
    Start-Sleep -Seconds 2
    $virtioDrive = ($virtioMount | Get-Volume).DriveLetter

    if (-not $virtioDrive) {
        throw "Failed to mount VirtIO ISO or retrieve drive letter."
    }

    robocopy "${virtioDrive}:\" $VirtIO_Extracted /E /R:3 /W:5 /A-:R | Out-Null
    Dismount-DiskImage -ImagePath $VirtIO_ISO | Out-Null
}
attrib.exe -r "$VirtIO_Extracted\*.*" /s /d 2>$null

# =====================================================================
# 2. Process Each Windows ISO
# =====================================================================
$windowsISOs = Get-ChildItem -Path $Windows_ISO_Dir -Filter *.iso

if ($windowsISOs.Count -eq 0) {
    Write-Warning "No Windows ISO files found in $Windows_ISO_Dir."
    return
}

foreach ($isoItem in $windowsISOs) {
    $Windows_ISO = $isoItem.FullName
    $isoName     = $isoItem.Name

    Write-Host "`n=======================================================" -ForegroundColor Cyan
    Write-Host "Processing Base Windows ISO: $isoName" -ForegroundColor Cyan
    Write-Host "=======================================================" -ForegroundColor Cyan

    $tempBase = Join-Path $ENV:TEMP "Slipstream"
    if (Test-Path $tempBase) {
        Remove-Item -Path $tempBase -Recurse -Force -ErrorAction SilentlyContinue
    }

    $winExtractPath = Join-Path $tempBase "Windows"
    $stageBootPath  = Join-Path $tempBase "VirtIO_BootStage"
    $stageOSPath    = Join-Path $tempBase "VirtIO_OSStage"

    New-Item -ItemType Directory -Path $winExtractPath -Force | Out-Null
    New-Item -ItemType Directory -Path $stageBootPath -Force | Out-Null
    New-Item -ItemType Directory -Path $stageOSPath -Force | Out-Null

    # Identify OS Version and Product Key
    if ($isoName.Contains("2025")) {
        $driverarch = "2k25"
        $productkey = "TVRH6-WHNXV-R9WG3-9XRFY-MY832"
    } elseif ($isoName.Contains("11")) {
        $driverarch = "w11"
        $productkey = "W269N-WFGWX-YVC9B-4J6C9-T83GX"
    } else {
        $driverarch = "2k22"
        $productkey = ""
        Write-Warning "Defaulting driver arch to $driverarch."
    }

    # Identify Hardware Architecture
    if ($isoName.Contains("arm64")) {
        $hwarch = "arm64"
    } else {
        $hwarch = "amd64"
    }

    # Helper function to stage drivers safely (case-insensitive with ARM64 fallback)
    function Stage-DriverGroup ($driverNames, $destination) {
        foreach ($driver in $driverNames) {
            $src = Join-Path $VirtIO_Extracted "$driver\$driverarch\$hwarch"
            if ((-not (Test-Path $src)) -and ($hwarch -eq "ARM64")) {
                $src = Join-Path $VirtIO_Extracted "$driver\w11\ARM64"
            }
            if (-not (Test-Path $src)) {
                $src = Join-Path $VirtIO_Extracted "$driver\$driverarch\$archDir"
            }

            if (Test-Path $src) {
                $dest = Join-Path $destination $driver
                robocopy $src $dest /E /R:2 /W:2 /A-:R | Out-Null
            } else {
                Write-Warning "Driver path not found: $src"
            }
        }
    }

    Write-Host "Staging Boot drivers (viostor, vioscsi only)..." -ForegroundColor Green
    Stage-DriverGroup -driverNames $bootDriverList -destination $stageBootPath

    Write-Host "Staging Full OS drivers..." -ForegroundColor Green
    Stage-DriverGroup -driverNames $fullDriverList -destination $stageOSPath

    # Mount base Windows ISO and extract contents
    Write-Host "Mounting Windows ISO..." -ForegroundColor Green
    $winMount = Mount-DiskImage -ImagePath $Windows_ISO -PassThru
    Start-Sleep -Seconds 2
    $winDrive = ($winMount | Get-Volume).DriveLetter

    if (-not $winDrive) {
        throw "Failed to retrieve drive letter for: $Windows_ISO"
    }

    Write-Host "Extracting Windows ISO contents..." -ForegroundColor Green
    robocopy "${winDrive}:\" $winExtractPath /E /R:3 /W:5 /A-:R | Out-Null
    Dismount-DiskImage -ImagePath $Windows_ISO | Out-Null
    attrib.exe -r "$winExtractPath\*.*" /s /d 2>$null

    # =====================================================================
    # 3. Slipstream Storage Drivers into boot.wim (Indices 1 & 2)
    # =====================================================================
    $bootWimPath = Join-Path $winExtractPath "sources\boot.wim"
    $bootIndexes = Get-WindowsImage -ImagePath $bootWimPath

    foreach ($bIndex in $bootIndexes) {
        Write-Host "`nMounting boot.wim Index $($bIndex.ImageIndex): $($bIndex.ImageName)..." -ForegroundColor Green
        $uniqueId   = [System.Guid]::NewGuid().ToString('N').Substring(0, 8)
        $mountPoint = Join-Path $tempBase "Mount_Boot_$($bIndex.ImageIndex)_$uniqueId"
        New-Item -ItemType Directory -Path $mountPoint -Force | Out-Null

        $mounted = $false
        try {
            Mount-WindowsImage -Path $mountPoint -ImagePath $bootWimPath -Index $bIndex.ImageIndex
            $mounted = $true

            Write-Host "Injecting boot storage drivers into Index $($bIndex.ImageIndex)..." -ForegroundColor Green
            Add-WindowsDriver -Path $mountPoint -Driver $stageBootPath -Recurse -ForceUnsigned | Out-Null

            # Disable auto-reboot on crash so any kernel stop code remains visible on screen
            Write-Host "Configuring WinPE crash dump behavior..." -ForegroundColor Green
            $systemHive = Join-Path $mountPoint "Windows\System32\config\SYSTEM"
            if (Test-Path $systemHive) {
                reg.exe load HKLM\OFFLINE_SYSTEM "$systemHive" | Out-Null
                Set-ItemProperty -Path "HKLM:\OFFLINE_SYSTEM\ControlSet001\Control\CrashControl" -Name "AutoReboot" -Value 0 -Type DWord -Force
                Set-ItemProperty -Path "HKLM:\OFFLINE_SYSTEM\ControlSet001\Control\CrashControl" -Name "CrashDumpEnabled" -Value 1 -Type DWord -Force
                [GC]::Collect()
                [GC]::WaitForPendingFinalizers()
                reg.exe unload HKLM\OFFLINE_SYSTEM | Out-Null
            }

            Dismount-WindowsImage -Path $mountPoint -Save -CheckIntegrity
            $mounted = $false
        }
        finally {
            if ($mounted) {
                Dismount-WindowsImage -Path $mountPoint -Discard -ErrorAction SilentlyContinue | Out-Null
            }
            Remove-Item -Path $mountPoint -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # =====================================================================
    # 4. Slipstream Full Drivers into master install.wim
    # =====================================================================
    $installWimPath = Join-Path $winExtractPath "sources\install.wim"
    $installIndexes = Get-WindowsImage -ImagePath $installWimPath

    foreach ($index in $installIndexes) {
        Write-Host "`nMounting install.wim Index $($index.ImageIndex): $($index.ImageName)..." -ForegroundColor Green
        $uniqueId   = [System.Guid]::NewGuid().ToString('N').Substring(0, 8)
        $mountPoint = Join-Path $tempBase "Mount_OS_$($index.ImageIndex)_$uniqueId"
        New-Item -ItemType Directory -Path $mountPoint -Force | Out-Null

        $mounted = $false
        try {
            Mount-WindowsImage -Path $mountPoint -ImagePath $installWimPath -Index $index.ImageIndex
            $mounted = $true

            Write-Host "Injecting full VirtIO driver stack..." -ForegroundColor Green
            Add-WindowsDriver -Path $mountPoint -Driver $stageOSPath -Recurse -ForceUnsigned | Out-Null

            Dismount-WindowsImage -Path $mountPoint -Save -CheckIntegrity
            $mounted = $false
        }
        finally {
            if ($mounted) {
                Dismount-WindowsImage -Path $mountPoint -Discard -ErrorAction SilentlyContinue | Out-Null
            }
            Remove-Item -Path $mountPoint -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # =====================================================================
    # 5. Parallel Single-Index Export & ISO Compilation
    # =====================================================================
    Write-Host "`n=======================================================" -ForegroundColor Cyan
    Write-Host "Exporting and building ISOs for $($installIndexes.Count) editions..." -ForegroundColor Cyan
    Write-Host "=======================================================" -ForegroundColor Cyan

    $parallelParams = @{
        WinExtractPath   = $winExtractPath
        InstallWimPath   = $installWimPath
        UnattendTemplate = $UnattendTemplate
        AdminPassword    = $AdminPassword
        ProductKey       = $productkey
        VirtIOExtracted  = $VirtIO_Extracted
        ArchDir          = $archDir
        OutputIsoDir     = $OutputIsoDir
        OscdimgPath      = $OscdimgPath
        BaseTempDir      = $tempBase
    }

    $installIndexes | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
        $idx    = $_
        $params = $using:parallelParams

        # Strip spaces and punctuation to avoid DISM Error 87 and path parsing issues
        $cleanEditionName = ($idx.ImageName -replace '[^\w\s-]', '') -replace '\s+', '-'
        $threadId         = [System.Guid]::NewGuid().ToString('N').Substring(0, 6)
        $stagingDir       = Join-Path $params.BaseTempDir "MediaStaging_${cleanEditionName}_$threadId"
        $tempIso          = Join-Path $params.BaseTempDir "temp_${cleanEditionName}_$threadId.iso"
        $finalIso         = Join-Path $params.OutputIsoDir "${cleanEditionName}_$($params.ArchDir)_virtio.iso"

        try {
            Write-Host "[$cleanEditionName] Setting up staging directory..." -ForegroundColor Green
            New-Item -ItemType Directory -Path $stagingDir -Force | Out-Null

            # 1. Copy common media files excluding the heavy master install.wim
            robocopy $params.WinExtractPath $stagingDir /E /XF "install.wim" /R:2 /W:2 | Out-Null

            # 2. Ensure sources directory exists
            $exportedWim = Join-Path $stagingDir "sources\install.wim"
            $sourcesDir  = Split-Path -Parent $exportedWim
            if (-not (Test-Path $sourcesDir)) {
                New-Item -ItemType Directory -Path $sourcesDir -Force | Out-Null
            }

            # 3. Export single-index WIM with max compression (clean space-free name)
            Write-Host "[$cleanEditionName] Exporting Index $($idx.ImageIndex) with DISM..." -ForegroundColor Green
            $exportArgs = @(
                "/Export-Image",
                "/SourceImageFile:$($params.InstallWimPath)",
                "/SourceIndex:$($idx.ImageIndex)",
                "/DestinationImageFile:$exportedWim",
                "/DestinationName:$cleanEditionName",
                "/Compress:Max",
                "/CheckIntegrity"
            )
            $proc = Start-Process -FilePath "dism.exe" -ArgumentList $exportArgs -Wait -NoNewWindow -PassThru
            if ($proc.ExitCode -ne 0) {
                throw "DISM export failed for $cleanEditionName with exit code $($proc.ExitCode)"
            }

            # 4. Stage VirtIO Guest Tools / QEMU-GA MSI
            $msiName = if ($params.ArchDir -eq "arm64") { "virtio-win-gt-arm64.msi" } else { "virtio-win-gt-x64.msi" }
            $srcMsi  = Join-Path $params.VirtIOExtracted $msiName
            if (Test-Path $srcMsi) {
                $targetDir = Join-Path $stagingDir "Drivers"
                New-Item -ItemType Directory -Path $targetDir -Force | Out-Null
                Copy-Item -Path $srcMsi -Destination (Join-Path $targetDir $msiName) -Force
            }

            # 5. Inject autounattend.xml directly at root of media
            if (Test-Path $params.UnattendTemplate) {
                Write-Host "[$cleanEditionName] Injecting autounattend.xml..." -ForegroundColor Green
                $unattend = Get-Content -Path $params.UnattendTemplate -Raw
                $unattend = $unattend.Replace('YOUR_PASSWORD_HERE', $params.AdminPassword)
                $unattend = $unattend.Replace('YOUR_PRODUCT_KEY_HERE', $params.ProductKey)
                
                # In single-index exported WIMs, target edition is always Index 1
                $unattend = $unattend.Replace('#IMAGE_INDEX_NUM#', '1')
                $unattend = $unattend.Replace('IMAGE_INDEX_NUM', '1')

                $destXml = Join-Path $stagingDir "autounattend.xml"
                [System.IO.File]::WriteAllText($destXml, $unattend, [System.Text.Encoding]::UTF8)
            } else {
                Write-Warning "Unattend template not found at '$($params.UnattendTemplate)'. Skipping autounattend.xml injection."
            }

            # 6. Configure zero-prompt bootloaders for Netcup KVM
            # Remove bootfix.bin to eliminate BIOS prompt
            $bootfixFile = Join-Path $stagingDir "boot\bootfix.bin"
            if (Test-Path $bootfixFile) {
                Remove-Item -Path $bootfixFile -Force -ErrorAction SilentlyContinue
            }

            $biosBoot = Join-Path $stagingDir "boot\etfsboot.com"

            # Prefer efisys_noprompt.bin to eliminate UEFI prompt
            if ($params.ArchDir -eq "arm64") {
                $uefiBoot = Join-Path $stagingDir "efi\microsoft\boot\efisys_noprompt.bin"
                if (-not (Test-Path $uefiBoot)) {
                    $uefiBoot = Join-Path $stagingDir "efi\microsoft\boot\efisys.bin"
                }
                if (-not (Test-Path $uefiBoot)) {
                    $uefiBoot = Join-Path $stagingDir "efi\boot\bootaa64.efi"
                }
            } else {
                $uefiBoot = Join-Path $stagingDir "efi\microsoft\boot\efisys_noprompt.bin"
                if (-not (Test-Path $uefiBoot)) {
                    $uefiBoot = Join-Path $stagingDir "efi\microsoft\boot\efisys.bin"
                }
            }

            if (-not (Test-Path $biosBoot) -or -not (Test-Path $uefiBoot)) {
                throw "Missing boot sector binaries! BIOS: $biosBoot, UEFI: $uefiBoot"
            }

            # 7. Compile bootable hybrid ISO with oscdimg
            Write-Host "[$cleanEditionName] Compiling zero-prompt ISO via oscdimg..." -ForegroundColor Green
            $bootData = "2#p0,e,b$biosBoot#pEF,e,b$uefiBoot"
            $oscdArgs = @(
                "-m",
                "-o",
                "-u2",
                "-udfver102",
                "-bootdata:$bootData",
                $stagingDir,
                $tempIso
            )

            $oscdProc = Start-Process -FilePath $params.OscdimgPath -ArgumentList $oscdArgs -Wait -NoNewWindow -PassThru
            if ($oscdProc.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $tempIso)) {
                throw "oscdimg failed for $cleanEditionName with exit code $($oscdProc.ExitCode)"
            }

            # Move to destination and clear sparse flag
            Move-Item -LiteralPath $tempIso -Destination $finalIso -Force
            fsutil sparse setflag $finalIso 0 2>$null | Out-Null
            Write-Host "[$cleanEditionName] Created: $finalIso" -ForegroundColor Cyan
        }
        finally {
            Remove-Item -Path $stagingDir -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item -Path $tempIso -Force -ErrorAction SilentlyContinue
        }
    }

    # Final sweep
    dism.exe /Cleanup-Wim | Out-Null
}

Write-Host "`nPipeline completed successfully! All ISOs saved to $OutputIsoDir." -ForegroundColor Green
