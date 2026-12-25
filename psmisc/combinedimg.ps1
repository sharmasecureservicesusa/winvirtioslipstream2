<#
.SYNOPSIS
    Automated VirtIO driver slipstreaming pipeline for Windows ISOs (Windows 11 / Server 2025).
.DESCRIPTION
    Separates boot-critical drivers (boot.wim) from full OS drivers (install.wim),
    disables automatic crash reboot in WinPE, and compiles dual UEFI/BIOS ISOs.
#>

[CmdletBinding()]
param (
    [string]$VirtIO_ISO       = "C:\ISOs\virtio-win.iso",
    [string]$VirtIO_Extracted = "C:\ISOs\virtio-win",
    [string]$Windows_ISO_Dir  = "C:\ISOs\win",
    [string]$MediaStagingDir  = "C:\WinISO\Media",
    [string]$OutputIsoDir     = "C:\ISOfinal",
    [string]$TempIsoDir       = "C:\Output",
    [string]$UnattendTemplate = "C:\vscode\nutanix\autoattend\autoattend.xml",
    [string]$AdminPassword    = \"CHANGE_ME_BEFORE_BUILD\",
    [string]$OscdimgPath      = "C:\Program Files (x86)\Windows Kits\Assessment and Deployment Kit\Deployment Tools\amd64\Oscdimg\oscdimg.exe"
)

function Stage-WhqlDriversOnly ($driverNames, $destination) {
    foreach ($driver in $driverNames) {
        # Check w11 first (which has the WHQL signature according to your output)
        $candidates = @(
            (Join-Path $VirtIO_Extracted "$driver\w11\$hwarch"),
            (Join-Path $VirtIO_Extracted "$driver\$driverarch\$hwarch")
        )

        $selectedPath = $null
        foreach ($cand in $candidates) {
            $cat = Join-Path $cand "$driver.cat"
            if (Test-Path $cat) {
                $sig = Get-AuthenticodeSignature $cat
                if ($sig.SignerCertificate.Subject -match "Microsoft Windows Hardware Compatibility") {
                    $selectedPath = $cand
                    break
                }
            }
        }

        if ($selectedPath) {
            Write-Host "Staging WHQL driver for $driver from $selectedPath" -ForegroundColor Green
            robocopy $selectedPath (Join-Path $destination $driver) /E /R:1 /W:1 | Out-Null
        } else {
            Write-Warning "No WHQL-signed package found for $driver ($hwarch)! Skipping from boot.wim."
        }
    }
}

function Copy-WhqlDriver {
    param (
        [string]$DriverName,
        [string]$OsArch,      # e.g. "2k25", "w11"
        [string]$TargetArch,  # e.g. "amd64", "arm64"
        [string]$Destination
    )

    # Search case-insensitively for the matching directory
    $driverBase = Join-Path $VirtIO_Extracted $DriverName
    $candidates = Get-ChildItem -Path $driverBase -Directory -Recurse | Where-Object {
        $_.FullName -match "\\$OsArch\\$TargetArch$" -or 
        $_.FullName -match "\\w11\\$TargetArch$"
    }

    $whqlFound = $false
    foreach ($dir in $candidates) {
        $catFile = Join-Path $dir.FullName "$DriverName.cat"
        if (Test-Path $catFile) {
            $sig = Get-AuthenticodeSignature $catFile
            if ($sig.Status -eq "Valid" -and $sig.SignerCertificate.Subject -match "Microsoft Windows Hardware Compatibility") {
                Write-Host "Found WHQL driver for $DriverName at: $($dir.FullName)" -ForegroundColor Green
                $destFolder = Join-Path $Destination $DriverName
                New-Item -ItemType Directory -Path $destFolder -Force | Out-Null
                robocopy $dir.FullName $destFolder /E /R:1 /W:1 /A-:R | Out-Null
                $whqlFound = $true
                break
            }
        }
    }

    if (-not $whqlFound) {
        Write-Warning "No verified WHQL signature found for $DriverName ($OsArch / $TargetArch)!"
    }
}

$ErrorActionPreference = "Stop"
# Pre-execution hygiene
Get-WindowsImage -Mounted | ForEach-Object {
    Write-Warning "Discarding orphaned mount: $($_.Path)"
    Dismount-WindowsImage -Path $_.Path -Discard -ErrorAction SilentlyContinue
}
dism.exe /Cleanup-Wim | Out-Null
# Define driver separation
$bootDriverList = @("viostor", "vioscsi")
$fullDriverList = @("viostor", "vioscsi", "NetKVM", "balloon", "vioserial", "viogpudo", "viorng", "pvpanic")

# Ensure base directories exist
@($OutputIsoDir, $TempIsoDir, $MediaStagingDir) | ForEach-Object {
    if (-not (Test-Path -LiteralPath $_)) {
        New-Item -ItemType Directory -Path $_ -Force | Out-Null
    }
}

# ---------------------------------------------------------
# 1. Prepare / Extract VirtIO Drivers
# ---------------------------------------------------------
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
    Dismount-DiskImage -ImagePath $VirtIO_ISO
}

attrib.exe -r "$VirtIO_Extracted\*.*" /s /d 2>$null

# ---------------------------------------------------------
# 2. Process Each Windows ISO
# ---------------------------------------------------------
$windowsISOs = Get-ChildItem -Path $Windows_ISO_Dir -Filter *.iso

if ($windowsISOs.Count -eq 0) {
    Write-Warning "No Windows ISO files found in $Windows_ISO_Dir."
    return
}

foreach ($isoItem in $windowsISOs) {
    $Windows_ISO = $isoItem.FullName
    $isoName = $isoItem.Name
    Write-Host "`n=======================================================" -ForegroundColor Cyan
    Write-Host "Processing ISO: $isoName" -ForegroundColor Cyan
    Write-Host "=======================================================" -ForegroundColor Cyan

    dism.exe /Cleanup-Mountpoints
    dism.exe /Cleanup-Wim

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
    if ($isoName.Contains("arm64") {
        $hwarch = "arm64"
    } else {
        $hwarch = "amd64"
    }


    # 1. Stage ONLY viostor and vioscsi for boot.wim
	Write-Host "Staging WHQL boot drivers..." -ForegroundColor Cyan
	Copy-WhqlDriver -DriverName "viostor" -OsArch $driverarch -TargetArch $hwarch -Destination $stageBootPath
	Copy-WhqlDriver -DriverName "vioscsi" -OsArch $driverarch -TargetArch $hwarch -Destination $stageBootPath

	# 2. Stage full suite for install.wim ONLY
	Write-Host "Staging full OS drivers..." -ForegroundColor Cyan
	foreach ($d in $fullDriverList) {
		Copy-WhqlDriver -DriverName $d -OsArch $driverarch -TargetArch $hwarch -Destination $stageOSPath
	}

    # Mount Source Windows ISO
    Write-Host "Mounting Windows ISO..." -ForegroundColor Green
    $winMount = Mount-DiskImage -ImagePath $Windows_ISO -PassThru
    Start-Sleep -Seconds 2
    $winDrive = ($winMount | Get-Volume).DriveLetter

    if (-not $winDrive) {
        throw "Failed to retrieve drive letter for mounted Windows ISO: $Windows_ISO"
    }

    Write-Host "Extracting Windows ISO contents..." -ForegroundColor Green
    robocopy "${winDrive}:\" $winExtractPath /E /R:3 /W:5 /A-:R | Out-Null
    Dismount-DiskImage -ImagePath $Windows_ISO
    attrib.exe -r "$winExtractPath\*.*" /s /d 2>$null

# ---------------------------------------------------------
    # 3. Slipstream Boot Drivers (Fail-Safe Mount Logic)
    # ---------------------------------------------------------
    $bootWimPath = Join-Path $winExtractPath "sources\boot.wim"
    $bootIndexes = Get-WindowsImage -ImagePath $bootWimPath

    foreach ($bIndex in $bootIndexes) {
        Write-Host "Mounting boot.wim Index $($bIndex.ImageIndex): $($bIndex.ImageName)..." -ForegroundColor Green
        
        # 1. Use a fresh, unique GUID path every time to guarantee zero leftover files
        $uniqueId = [System.Guid]::NewGuid().ToString('N').Substring(0, 8)
        $mountPoint = Join-Path $tempBase "Mount_Boot_$($bIndex.ImageIndex)_$uniqueId"
        
        # 2. Check if DISM already thinks this image or directory is mounted
        $existingMount = Get-WindowsImage -Mounted | Where-Object { $_.ImagePath -eq $bootWimPath -or $_.Path -eq $mountPoint }
        if ($existingMount) {
            Write-Warning "Found stale mount for $bootWimPath. Dismounting..."
            Dismount-WindowsImage -Path $existingMount.Path -Discard
        }

        # 3. Create fresh empty directory
        New-Item -ItemType Directory -Path $mountPoint -Force | Out-Null

        $mounted = $false
        try {
            Mount-WindowsImage -Path $mountPoint -ImagePath $bootWimPath -Index $bIndex.ImageIndex
            $mounted = $true

            Write-Host "Injecting boot drivers (viostor, vioscsi)..." -ForegroundColor Green
            Add-WindowsDriver -Path $mountPoint -Driver $stageBootPath -Recurse -ForceUnsigned | Out-Null

            # Disable auto-reboot on crash so BSOD error codes stay visible
            Write-Host "Configuring WinPE crash behavior (halt on BSOD)..." -ForegroundColor Green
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
            # If script was interrupted (Ctrl+C) or threw an error, clean up the mount
            if ($mounted) {
                Write-Warning "Cleaning up locked mount at $mountPoint..."
                Dismount-WindowsImage -Path $mountPoint -Discard -ErrorAction SilentlyContinue
            }
            Remove-Item -Path $mountPoint -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # ---------------------------------------------------------
    # 4. Slipstream Full Drivers into install.wim
    # ---------------------------------------------------------
    $installWimPath = Join-Path $winExtractPath "sources\install.wim"
    $installIndexes = Get-WindowsImage -ImagePath $installWimPath

    foreach ($index in $installIndexes) {
        Write-Host "Mounting install.wim Index $($index.ImageIndex): $($index.ImageName)..." -ForegroundColor Green
        $mountPoint = Join-Path $tempBase "Mount_OS_$($index.ImageIndex)"
        New-Item -ItemType Directory -Path $mountPoint -Force | Out-Null

        $mounted = $false
        try {
            Mount-WindowsImage -Path $mountPoint -ImagePath $installWimPath -Index $index.ImageIndex
            $mounted = $true

            Write-Host "Injecting full VirtIO drivers..." -ForegroundColor Green
            Add-WindowsDriver -Path $mountPoint -Driver $stageOSPath -Recurse -ForceUnsigned | Out-Null

            Dismount-WindowsImage -Path $mountPoint -Save -CheckIntegrity
            $mounted = $false
        }
        finally {
            if ($mounted) {
                Dismount-WindowsImage -Path $mountPoint -Discard -ErrorAction SilentlyContinue
            }
            Remove-Item -Path $mountPoint -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

        # ---------------------------------------------------------
        # 5. Configure Zero-Prompt Bootloaders (Netcup / KVM)
        # ---------------------------------------------------------
        Write-Host "[$editionName] Configuring Netcup zero-prompt bootloaders..." -ForegroundColor Green

        # A. Disable prompt for Legacy BIOS by removing bootfix.bin
        $bootfixFile = Join-Path $stagingDir "boot\bootfix.bin"
        if (Test-Path $bootfixFile) {
            Remove-Item -Path $bootfixFile -Force -ErrorAction SilentlyContinue
        }

        # B. Resolve BIOS boot sector
        $biosBoot = Join-Path $stagingDir "boot\etfsboot.com"

        # C. Resolve UEFI boot sector (prefer efisys_noprompt.bin)
        if ($params.HwArch -eq "arm64") {
            # On ARM64 Windows media, check for noprompt first
            $uefiBoot = Join-Path $stagingDir "efi\microsoft\boot\efisys_noprompt.bin"
            if (-not (Test-Path $uefiBoot)) {
                $uefiBoot = Join-Path $stagingDir "efi\microsoft\boot\efisys.bin"
            }
            if (-not (Test-Path $uefiBoot)) {
                $uefiBoot = Join-Path $stagingDir "efi\boot\bootaa64.efi"
            }
        } else {
            # On x64 Windows media
            $uefiBoot = Join-Path $stagingDir "efi\microsoft\boot\efisys_noprompt.bin"
            if (-not (Test-Path $uefiBoot)) {
                Write-Warning "efisys_noprompt.bin not found, falling back to efisys.bin"
                $uefiBoot = Join-Path $stagingDir "efi\microsoft\boot\efisys.bin"
            }
        }

        if (-not (Test-Path $biosBoot)) { throw "Missing BIOS bootloader: $biosBoot" }
        if (-not (Test-Path $uefiBoot)) { throw "Missing UEFI bootloader: $uefiBoot" }

        # ---------------------------------------------------------
        # 6. Build ISO with oscdimg (Clean formatting, no embedded quotes)
        # ---------------------------------------------------------
        Write-Host "[$editionName] Compiling zero-prompt ISO via oscdimg..." -ForegroundColor Green

        # Do NOT wrap individual boot file paths in quotes here - oscdimg expects raw paths after 'b'
        $bootData = "2#p0,e,b$biosBoot#pEF,e,b$uefiBoot"

        # -u1 creates a hybrid ISO9660/UDF image (fixes "corrupted disc image" mount errors)
        $oscdArgs = @(
            "-m",
            "-o",
            "-u1",
            "-udfver102",
            "-bootdata:$bootData",
            $stagingDir,
            $tempIso
        )

        $oscdProc = Start-Process -FilePath $params.OscdimgPath -ArgumentList $oscdArgs -Wait -NoNewWindow -PassThru

        if ($oscdProc.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $tempIso)) {
            throw "oscdimg failed for $editionName with exit code $($oscdProc.ExitCode)"
        }

        # Move to final location and clear NTFS sparse flag
        Move-Item -LiteralPath $tempIso -Destination $finalIso -Force
        fsutil sparse setflag $finalIso 0 2>$null | Out-Null

        Write-Host "[$editionName] Successfully generated zero-prompt ISO: $finalIso" -ForegroundColor Cyan

    }
    finally {
        # Clean up isolated per-thread staging directories
        Remove-Item -Path $stagingDir -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item -Path $tempIso -Force -ErrorAction SilentlyContinue
    }
}


    dism.exe /Cleanup-Wim
}

Write-Host "`nAll ISO builds finished successfully." -ForegroundColor Green
