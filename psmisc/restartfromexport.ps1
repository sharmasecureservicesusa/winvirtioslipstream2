# =========================================================
# RECOVERY BLOCK: Run from DISM Export Step
# =========================================================
$ErrorActionPreference = "Stop"

# 1. Target existing staged paths
$tempBase        = Join-Path $ENV:TEMP "Slipstream"
$winExtractPath  = Join-Path $tempBase "Windows"
$installWimPath  = Join-Path $winExtractPath "sources\install.wim"

$VirtIO_Extracted = "C:\ISOs\virtio-win"
$OutputIsoDir     = "C:\ISOfinal"
$UnattendTemplate = "C:\vscode\nutanix\autoattend\autoattend.xml"
$AdminPassword    = \"CHANGE_ME_BEFORE_BUILD\"
$OscdimgPath      = "C:\Program Files (x86)\Windows Kits\Assessment and Deployment Kit\Deployment Tools\amd64\Oscdimg\oscdimg.exe"

# Detect architecture from existing media
$isArm = Test-Path (Join-Path $winExtractPath "efi\boot\bootaa64.efi")
$hwarch = if ($isArm) { "arm64" } else { "amd64" }

# Set product key based on media detection
$productkey = "TVRH6-WHNXV-R9WG3-9XRFY-MY832" # Server 2025 default

if (-not (Test-Path $installWimPath)) {
    throw "Slipstreamed install.wim not found at '$installWimPath'. Run the full pipeline first."
}

# 2. Read indexes from the already-slipstreamed install.wim
$installIndexes = Get-WindowsImage -ImagePath $installWimPath

$parallelParams = @{
    WinExtractPath   = $winExtractPath
    InstallWimPath   = $installWimPath
    UnattendTemplate = $UnattendTemplate
    AdminPassword    = $AdminPassword
    ProductKey       = $productkey
    VirtIOExtracted  = $VirtIO_Extracted
    HwArch           = $hwarch
    OutputIsoDir     = $OutputIsoDir
    OscdimgPath      = $OscdimgPath
    BaseTempDir      = $tempBase
}

# 3. Resume parallel single-index export and ISO build
$installIndexes | ForEach-Object -ThrottleLimit 2 -Parallel {
    $idx    = $_
    $params = $using:parallelParams

    # Replace spaces with hyphens to guarantee DISM doesn't fail with Error 87
    $cleanEditionName = $idx.ImageName -replace '\s+', '-'
    $threadId         = [System.Guid]::NewGuid().ToString('N').Substring(0, 6)
    $stagingDir       = Join-Path $params.BaseTempDir "MediaStaging_${cleanEditionName}_$threadId"
    $tempIso          = Join-Path $params.BaseTempDir "temp_${cleanEditionName}_$threadId.iso"
    $finalIso         = Join-Path $params.OutputIsoDir "${cleanEditionName}_$($params.HwArch)_virtio.iso"

    try {
        Write-Host "[$cleanEditionName] Setting up staging..." -ForegroundColor Green
        New-Item -ItemType Directory -Path $stagingDir -Force | Out-Null

        # Copy common media (excluding heavy install.wim)
        robocopy $params.WinExtractPath $stagingDir /E /XF "install.wim" /R:2 /W:2 | Out-Null

        # Ensure sources folder exists
        $exportedWim = Join-Path $stagingDir "sources\install.wim"
        $sourcesDir  = Split-Path -Parent $exportedWim
        if (-not (Test-Path $sourcesDir)) {
            New-Item -ItemType Directory -Path $sourcesDir -Force | Out-Null
        }

        # Export single index with cleaned name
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

        # Stage VirtIO Guest Tools MSI
        $msiName = if ($params.HwArch -eq "arm64") { "virtio-win-gt-arm64.msi" } else { "virtio-win-gt-x64.msi" }
        $srcMsi = Join-Path $params.VirtIOExtracted $msiName
        if (Test-Path $srcMsi) {
            $targetDir = Join-Path $stagingDir "Drivers"
            New-Item -ItemType Directory -Path $targetDir -Force | Out-Null
            Copy-Item -Path $srcMsi -Destination (Join-Path $targetDir $msiName) -Force
        }

        # Generate autounattend.xml (single-index is always index 1)
        if (Test-Path $params.UnattendTemplate) {
            $unattend = Get-Content -Path $params.UnattendTemplate -Raw
            $unattend = $unattend.Replace('YOUR_PASSWORD_HERE', $params.AdminPassword)
            $unattend = $unattend.Replace('YOUR_PRODUCT_KEY_HERE', $params.ProductKey)
            $unattend = $unattend.Replace('IMAGE_INDEX_NUM', '1')
            $unattend = $unattend.Replace('#IMAGE_INDEX_NUM#', '1')
            
            $destXml = Join-Path $stagingDir "autounattend.xml"
            [System.IO.File]::WriteAllText($destXml, $unattend, [System.Text.Encoding]::UTF8)
        }

        # Bootloader configuration
        $biosBoot = Join-Path $stagingDir "boot\etfsboot.com"
        if ($params.HwArch -eq "arm64") {
            $uefiBoot = Join-Path $stagingDir "efi\boot\bootaa64.efi"
        } else {
            $uefiBoot = Join-Path $stagingDir "efi\microsoft\boot\efisys.bin"
            if (-not (Test-Path $uefiBoot)) {
                $uefiBoot = Join-Path $stagingDir "efi\boot\bootx64.efi"
            }
        }

        # Oscdimg build
        Write-Host "[$cleanEditionName] Compiling ISO with oscdimg..." -ForegroundColor Green
        $bootData = "2#p0,e,b`"$biosBoot`"#pEF,e,b`"$uefiBoot`""
        $oscdArgs = @("-m", "-o", "-u2", "-udfver102", "-bootdata:$bootData", $stagingDir, $tempIso)

        $oscdProc = Start-Process -FilePath $params.OscdimgPath -ArgumentList $oscdArgs -Wait -NoNewWindow -PassThru
        if ($oscdProc.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $tempIso)) {
            throw "oscdimg failed for $cleanEditionName with exit code $($oscdProc.ExitCode)"
        }

        Move-Item -LiteralPath $tempIso -Destination $finalIso -Force
        Write-Host "[$cleanEditionName] Done! Created $finalIso" -ForegroundColor Cyan
    }
    finally {
        Remove-Item -Path $stagingDir -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item -Path $tempIso -Force -ErrorAction SilentlyContinue
    }
}
