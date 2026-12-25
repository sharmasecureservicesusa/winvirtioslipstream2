<#
.SYNOPSIS
    Inspects and validates third-party drivers embedded inside an exported Windows ISO.
#>

[CmdletBinding()]
param (
    [string]$TestIsoPath = "C:\ISOfinal\Windows-Server-2025-Standard-(Desktop-Experience)_amd64_virtio.iso"
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path -LiteralPath $TestIsoPath)) {
    throw "ISO not found at: $TestIsoPath"
}

Write-Host "=======================================================" -ForegroundColor Cyan
Write-Host "Verifying Drivers in: $(Split-Path $TestIsoPath -Leaf)" -ForegroundColor Cyan
Write-Host "=======================================================" -ForegroundColor Cyan

# 1. Mount the target ISO
$isoMount = Mount-DiskImage -ImagePath $TestIsoPath -PassThru
Start-Sleep -Seconds 2
$isoDrive = ($isoMount | Get-Volume).DriveLetter

if (-not $isoDrive) {
    throw "Failed to mount ISO or obtain drive letter."
}

$tempMount = Join-Path $ENV:TEMP "ISO_Verify_Mount_$([guid]::NewGuid().ToString('N').Substring(0,6))"
New-Item -ItemType Directory -Path $tempMount -Force | Out-Null

try {
    # ---------------------------------------------------------
    # 2. Check boot.wim (Index 1: WinPE, Index 2: Setup)
    # ---------------------------------------------------------
    $bootWimPath = "${isoDrive}:\sources\boot.wim"
    if (Test-Path $bootWimPath) {
        $bootIndexes = Get-WindowsImage -ImagePath $bootWimPath
        foreach ($bIdx in $bootIndexes) {
            Write-Host "`n>>> Inspecting boot.wim Index $($bIdx.ImageIndex) ($($bIdx.ImageName))..." -ForegroundColor Yellow
            Mount-WindowsImage -Path $tempMount -ImagePath $bootWimPath -Index $bIdx.ImageIndex -ReadOnly | Out-Null
            
            $drivers = Get-WindowsDriver -Path $tempMount
            if ($drivers.Count -gt 0) {
                $drivers | Select-Object Driver, ProviderName, ClassName, Date, Version, OriginalFileName | Format-Table -AutoSize
            } else {
                Write-Host "No 3rd-party drivers installed." -ForegroundColor DarkGray
            }
            
            Dismount-WindowsImage -Path $tempMount -Discard | Out-Null
        }
    }

    # ---------------------------------------------------------
    # 3. Check install.wim (Index 1)
    # ---------------------------------------------------------
    $installWimPath = "${isoDrive}:\sources\install.wim"
    if (Test-Path $installWimPath) {
        $installIndexes = Get-WindowsImage -ImagePath $installWimPath
        Write-Host "`n>>> Inspecting install.wim (Total Indices: $($installIndexes.Count))..." -ForegroundColor Yellow
        
        # In single-index exported ISOs, there is only Index 1
        Mount-WindowsImage -Path $tempMount -ImagePath $installWimPath -Index 1 -ReadOnly | Out-Null
        
        $drivers = Get-WindowsDriver -Path $tempMount
        if ($drivers.Count -gt 0) {
            $drivers | Select-Object Driver, ProviderName, ClassName, Date, Version, OriginalFileName | Format-Table -AutoSize
        } else {
            Write-Host "No 3rd-party drivers installed." -ForegroundColor DarkGray
        }

        Dismount-WindowsImage -Path $tempMount -Discard | Out-Null
    }

    # ---------------------------------------------------------
    # 4. Check Staged Files (Drivers folder & autounattend.xml)
    # ---------------------------------------------------------
    Write-Host "`n>>> Checking Media Staging Files..." -ForegroundColor Yellow
    $unattendExists = Test-Path "${isoDrive}:\autounattend.xml"
    $guestToolsMsi  = Get-ChildItem -Path "${isoDrive}:\Drivers" -Filter "*.msi" -ErrorAction SilentlyContinue

    Write-Host "autounattend.xml present : $unattendExists" -ForegroundColor $(if ($unattendExists) { "Green" } else { "Red" })
    if ($guestToolsMsi) {
        Write-Host "Guest Tools MSI found   : $($guestToolsMsi.Name) ($([math]::Round($guestToolsMsi.Length / 1MB, 2)) MB)" -ForegroundColor Green
    } else {
        Write-Warning "No Guest Tools MSI found in Drivers folder."
    }
}
finally {
    # Clean up mount points and detach ISO
    if (Test-Path $tempMount) {
        $mounted = Get-WindowsImage -Mounted | Where-Object { $_.Path -eq $tempMount }
        if ($mounted) {
            Dismount-WindowsImage -Path $tempMount -Discard -ErrorAction SilentlyContinue | Out-Null
        }
        Remove-Item -Path $tempMount -Recurse -Force -ErrorAction SilentlyContinue
    }
    Dismount-DiskImage -ImagePath $TestIsoPath -ErrorAction SilentlyContinue | Out-Null
    Write-Host "`nISO unmounted and verification cleanup complete." -ForegroundColor Cyan
}
