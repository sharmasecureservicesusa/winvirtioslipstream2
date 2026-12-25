$stagingDir  = "C:\WinISO\Media"
$outputIso   = "C:\ISOfinal\Netcup-Server2025-NoPrompt.iso"
$oscdimgPath = "C:\Program Files (x86)\Windows Kits\Assessment and Deployment Kit\Deployment Tools\amd64\Oscdimg\oscdimg.exe"

# 1. Remove bootfix.bin so Legacy BIOS boots without "Press any key..."
$bootfixPath = Join-Path $stagingDir "boot\bootfix.bin"
if (Test-Path $bootfixPath) {
    Remove-Item -Path $bootfixPath -Force
    Write-Host "Removed bootfix.bin (disabled BIOS keypress prompt)." -ForegroundColor Green
}

# 2. Select efisys_noprompt.bin so UEFI boots without "Press any key..."
$biosBoot = Join-Path $stagingDir "boot\etfsboot.com"
$uefiBoot = Join-Path $stagingDir "efi\microsoft\boot\efisys_noprompt.bin"

if (-not (Test-Path $uefiBoot)) {
    # If efisys_noprompt.bin is missing, copy efisys.bin as fallback
    $uefiBoot = Join-Path $stagingDir "efi\microsoft\boot\efisys.bin"
}

# 3. Format boot data (clean paths without internal quotes or parentheses)
$bootData = "2#p0,e,b$biosBoot#pEF,e,b$uefiBoot"

$arguments = @(
    "-m",
    "-o",
    "-u2",
    "-udfver102",
    "-bootdata:$bootData",
    $stagingDir,
    $outputIso
)

Write-Host "Compiling Netcup-compatible zero-prompt ISO..." -ForegroundColor Green
$proc = Start-Process -FilePath $oscdimgPath -ArgumentList $arguments -Wait -NoNewWindow -PassThru

if ($proc.ExitCode -ne 0) {
    throw "oscdimg failed with exit code $($proc.ExitCode)"
}

Write-Host "Successfully generated: $outputIso" -ForegroundColor Cyan