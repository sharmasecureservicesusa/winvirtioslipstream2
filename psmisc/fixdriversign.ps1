$stagingDir  = "C:\WinISO\Media"
$outputIso   = "C:\ISOfinal\Windows-Server-2025-Netcup-Fixed.iso"
$oscdimgPath = "C:\Program Files (x86)\Windows Kits\Assessment and Deployment Kit\Deployment Tools\amd64\Oscdimg\oscdimg.exe"

# BIOS & UEFI boot files
$biosBoot = Join-Path $stagingDir "boot\etfsboot.com"
$uefiBoot = Join-Path $stagingDir "efi\microsoft\boot\efisys_noprompt.bin"

if (-not (Test-Path $uefiBoot)) {
    $uefiBoot = Join-Path $stagingDir "efi\microsoft\boot\efisys.bin"
}

# Remove bootfix.bin to prevent BIOS prompt timeout
$bootfix = Join-Path $stagingDir "boot\bootfix.bin"
if (Test-Path $bootfix) { Remove-Item $bootfix -Force }

# Format exact El Torito record
$bootData = "2#p0,e,b`"$biosBoot`"#pEF,e,b`"$uefiBoot`""

$oscdArgs = @(
    "-m",
    "-o",
    "-u2",
    "-udfver102",
    "-bootdata:$bootData",
    $stagingDir,
    $outputIso
)

Write-Host "Building Netcup-ready ISO..." -ForegroundColor Green
$proc = Start-Process -FilePath $oscdimgPath -ArgumentList $oscdArgs -Wait -NoNewWindow -PassThru

if ($proc.ExitCode -eq 0) {
    # Strip sparse attribute so virtual disk handles mount without corruption
    fsutil sparse setflag $outputIso 0 2>$null | Out-Null
    Write-Host "Success: $outputIso" -ForegroundColor Cyan
} else {
    throw "oscdimg failed with exit code $($proc.ExitCode)"
}
