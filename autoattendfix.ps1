<#
.SYNOPSIS
    Injects Autounattend.xml into an existing Windows ISO and repacks it
    as a fully bootable (UEFI + BIOS) unattended installation ISO.
#>

param(
    [string]$IsoPath    = "C:\ISOReady\win11amd64_20260910_061727.iso",
    [string]$XmlPath    = "C:\uupbuilds\win11amd64\Autounattend.xml",
    [string]$CdimageDir = "C:\uupbuilds"
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path $IsoPath)) { Write-Error "Target ISO not found: $IsoPath"; exit 1 }
if (-not (Test-Path $XmlPath)) { Write-Error "Autounattend.xml not found: $XmlPath"; exit 1 }

# Locate cdimage.exe from previous UUP dump downloads
$cdimageExe = Get-ChildItem -Path $CdimageDir -Filter "cdimage.exe" -Recurse | Select-Object -First 1 -ExpandProperty FullName
if (-not $cdimageExe) {
    Write-Error "Could not find cdimage.exe under $CdimageDir"
    exit 1
}

$stagingDir = "C:\iso_repack_staging"
if (Test-Path $stagingDir) { Remove-Item $stagingDir -Recurse -Force }
New-Item -ItemType Directory -Path $stagingDir -Force | Out-Null

Write-Host "`n[*] Mounting source ISO: $(Split-Path $IsoPath -Leaf)..." -ForegroundColor Cyan
$mount = Mount-DiskImage -ImagePath $IsoPath -StorageType ISO -PassThru
$drive = ($mount | Get-Volume).DriveLetter + ":"

try {
    Write-Host "[*] Copying ISO contents to staging folder ($stagingDir)..." -ForegroundColor Cyan
    # Fast native file copy via robocopy
    robocopy "$drive\" "$stagingDir\" /E /R:1 /W:1 /NFL /NDL /NP | Out-Null

    Write-Host "[+] Injecting Autounattend.xml into ISO root..." -ForegroundColor Green
    Copy-Item -Path $XmlPath -Destination (Join-Path $stagingDir "Autounattend.xml") -Force

    # Ensure EFI boots automatically without waiting for "Press any key"
    $efiSys = Join-Path $stagingDir "efi\microsoft\boot\efisys.bin"
    $efiNoPrompt = Join-Path $stagingDir "efi\microsoft\boot\efisys_noprompt.bin"
    if (Test-Path $efiNoPrompt) {
        Copy-Item -Path $efiNoPrompt -Destination $efiSys -Force
        Write-Host "[+] Replaced efisys.bin with efisys_noprompt.bin (Auto UEFI boot enabled)" -ForegroundColor Green
    }

    # Generate new timestamped filename
    $folder = Split-Path $IsoPath -Parent
    $baseName = [System.IO.Path]::GetFileNameWithoutExtension($IsoPath) -replace '_\d{8}_\d{6}$', ''
    $newTimestamp = Get-Date -Format "yyyyMMdd_HHmmss"
    $outputIso = Join-Path $folder "${baseName}_unattended_${newTimestamp}.iso"

    Write-Host "[*] Repacking bootable ISO using cdimage.exe..." -ForegroundColor Cyan

    $etfsBoot = Join-Path $stagingDir "boot\etfsboot.com"
    $efiBoot  = Join-Path $stagingDir "efi\microsoft\boot\efisys.bin"

    # Standard Windows dual-boot (BIOS + UEFI) cdimage command
    $cdimageArgs = @(
        "-m", "-o", "-u2", "-udfver102",
        "-bootdata:2#p0,e,b$etfsBoot#pEF,e,b$efiBoot",
        $stagingDir,
        $outputIso
    )

    & $cdimageExe $cdimageArgs | Out-Null

    Write-Host "`n========================================================" -ForegroundColor Green
    Write-Host " REPACK COMPLETE" -ForegroundColor Green
    Write-Host " Unattended ISO: $outputIso" -ForegroundColor Green
    Write-Host " Size: $([math]::Round((Get-Item $outputIso).Length / 1GB, 2)) GB" -ForegroundColor Green
    Write-Host "========================================================`n"
}
finally {
    Dismount-DiskImage -ImagePath $IsoPath | Out-Null
    Remove-Item $stagingDir -Recurse -Force -ErrorAction SilentlyContinue
}
