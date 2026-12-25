$isoPaths = Get-ChildItem -Path "C:\ISOReady" -Filter "*.iso" | Sort-Object LastWriteTime -Descending 

foreach ($isoFile in $isoPaths) {
	$isoPath = $isoFile.FullName
	Write-Host "Inspecting ISO: $isoPath" -ForegroundColor Cyan
	$mount = Mount-DiskImage -ImagePath $isoPath -StorageType ISO -PassThru
	$drive = ($mount | Get-Volume).DriveLetter + ":"

	try {
		# 1. Check Autounattend.xml at Root
		if (Test-Path "$drive\Autounattend.xml") {
			Write-Host "  [PASS] Autounattend.xml is present at root ($drive\Autounattend.xml)" -ForegroundColor Green
			
			# Test XML validity
			[xml]$xml = Get-Content "$drive\Autounattend.xml"
			$arch = $xml.unattend.settings | Where-Object { $_.pass -eq "windowsPE" } | Select-Object -ExpandProperty component | Select-Object -First 1 -ExpandProperty processorArchitecture
			Write-Host "  [INFO] Answer File Target Architecture: $arch" -ForegroundColor Cyan
		} else {
			Write-Host "  [FAIL] Autounattend.xml is MISSING from the ISO root!" -ForegroundColor Red
		}

		# 2. Check EFI Boot Structure
		$efiSys = "$drive\efi\microsoft\boot\efisys.bin"
		$efiNoPrompt = "$drive\efi\microsoft\boot\efisys_noprompt.bin"

		if (Test-Path $efiSys) {
			Write-Host "  [PASS] UEFI boot file exists: $efiSys" -ForegroundColor Green
			if (Test-Path $efiNoPrompt) {
				$bytesPrompt = (Get-Item $efiSys).Length
				$bytesNoPrompt = (Get-Item $efiNoPrompt).Length
				if ($bytesPrompt -eq $bytesNoPrompt) {
					Write-Host "  [PASS] efisys.bin is using no-prompt bootloader (Automatic UEFI boot enabled)" -ForegroundColor Green
				} else {
					Write-Host "  [WARN] efisys.bin will wait for a keystroke. Automated UEFI boot may time out." -ForegroundColor Yellow
				}
			}
		} else {
			Write-Host "  [FAIL] EFI bootloader missing from ISO!" -ForegroundColor Red
		}
	}
	finally {
		Dismount-DiskImage -ImagePath $isoPath | Out-Null
	}
}