# Please change these variables to match your files.
[string]$drivers = "$ENV:TEMP\Slipstream\VirtIO"      # Used to place extracted VirtIO Drivers.
[string]$VirtIO_ISO      = "C:\ISOs\virtio-win.iso"
[string]$Windows_ISO_1     = "C:\ISOReady\winserver2025amd64_4_20260911_035303.iso"
[string]$Windows_ISO_2 = "C:\ISOReady\win11arm64_20260910_190748.iso" 
[string]$Windows_ISO_3 = "C:\ISOReady\win11amd64_20260910_173655.iso"
[array]$winarry = @($Windows_ISO_1, $Windows_ISO_2, $Windows_ISO_3)
[string]$DriveLetter     = "Y:"         # Temporary drive letter to mount ISOs, please make sure this is an unused driveletter. 
[array]$driverList = @("viostor", "vioscsi", "NetKVM", "balloon", "vioserial", "viogpu", "viorng", "pvpanic")
[string]$drivers = "$ENV:TEMP\Slipstream\VirtIO"      # Used to place extracted VirtIO Drivers.

# Stop script if PowerShell 7 isn't used.
If ($PSVersionTable.PSVersion.Major -lt 7) {
    Write-Host "PowerShell version 7 or higher is required."
    Exit
}
 
# Checking is this script is running with admin privileges.
If ([bool](([System.Security.Principal.WindowsIdentity]::GetCurrent()).groups -match "S-1-5-32-544")) {
    Write-Host "Running with admin privileges, will continue" -ForegroundColor Green
} else {
    Write-Host "Running without admin privileges, please restart script as admin." -ForegroundColor Red
    Exit
}
 
foreach ($Windows_ISO in $winarry) {
    Write-Host "Cleaning-up system and leftovers (from previous runs) in the temp directory" -ForegroundColor Green
    DISM /Cleanup-WIM >> null
    DISM /Get-MountedWIMInfo >> null
    If (Test-Path "$ENV:TEMP\Slipstream") { 
        Remove-Item -Path "$ENV:TEMP\Slipstream\VirtIO" -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item -Path "$ENV:TEMP\Slipstream\Windows" -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item -Path "$ENV:TEMP\Slipstream\Mount_Point" -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item -Path "$ENV:TEMP\Slipstream\Winbak" -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item -Path "$ENV:TEMP\Slipstream\Output" -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item -Path "$ENV:TEMP\Slipstream\VirtIOStage" -Recurse -Force -ErrorAction SilentlyContinue
        Remove-item -Path "$ENV:TEMP\Slipstream" -Force -ErrorAction SilentlyContinue
    }
    Remove-Item -Path "$ENV:TEMP\Slipstream\Windows" -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -Path "$ENV:TEMP\Slipstream\Winbak" -Recurse -Force -ErrorAction SilentlyContinue
    MKDIR "$ENV:TEMP\Slipstream"   
    MKDIR "$ENV:TEMP\Slipstream\VirtIO"      # Used to place extracted VirtIO Drivers.
    MKDIR "$ENV:TEMP\Slipstream\Windows"
    MKDIR "$ENV:TEMP\Slipstream\Winbak"     # Used to place extracted Windows ISO.
    MKDIR "$ENV:TEMP\Slipstream\Mount_Point" # Used to mount install.wim and boot.wim
    MKDIR "$ENV:TEMP\Slipstream\Output"
    MKDIR "$ENV:TEMP\Slipstream\VirtIOStage" # Used to place the staged VirtIO Drivers.
    # Used to place newly created ISO file. 

    # Extracting VirtIO drivers to temporary folder.
    If (Test-Path $DriveLetter) { 
        Write-Host "An used Drive Letter is choosen, please change the variables at the top of this scripts..." -ForegroundColor Red
        Exit
    }
    
    Write-Host "Mounting the VirtIO driver ISO and copying the files to temporary location. (This can open an explorer Window, you can ingnore/close this)" -ForegroundColor Green
    $Mount = Mount-DiskImage -ImagePath $VirtIO_ISO -NoDriveLetter
    $VolumeInfo = $Mount | Get-Volume
    Start-Sleep 1
    MountVol $DriveLetter $VolumeInfo.UniqueId
    Start-Sleep 5
    robocopy "$DriveLetter\" "$ENV:TEMP\Slipstream\VirtIO" /E /R:3 /W:5 /A-:R
    Start-Sleep 5
    Dismount-DiskImage -ImagePath $VirtIO_ISO
    Write-Host "Disable Read-Only on the copied files." -ForegroundColor Green
    Get-ChildItem -Path "$ENV:TEMP\Slipstream" -Recurse -File | ForEach-Object { $_.IsReadOnly=$False }
    if ((Get-Item $Windows_ISO).Name.Contains("2025")) { $driverarch = "2k25" } elseif ((Get-Item $Windows_ISO).Name.Contains("11")) { $driverarch = "w11" }
    if ((Get-Item $Windows_ISO).Name.Contains("amd64")) { $hwarch = "amd64" } elseif ((Get-Item $Windows_ISO).Name.Contains("arm64")) { $hwarch = "arm64" }
        foreach($driver in $driverList){
            $fldpath = "$drivers" + '\' + "$driver" + '\' + "$driverarch" + '\' + "$hwarch"
            $tempdest = "$ENV:TEMP\Slipstream\VirtIOStage" + '\' + $driver
            robocopy $fldpath $tempdest /E /R:3 /W:5 /A-:R
            } 
    Write-Host "Disable Read-Only on the copied files." -ForegroundColor Green
    Get-ChildItem -Path "$ENV:TEMP\Slipstream" -Recurse -File | ForEach-Object { $_.IsReadOnly=$False }
    # Extracting Windows ISO to temporary folder.
    Write-Host "Mounting the Windows ISO and copying the files to temporary location. (This can open an explorer Window, you can ingnore/close this)" -ForegroundColor Green
    $Mount = Mount-DiskImage -ImagePath $Windows_ISO -NoDriveLetter
    $VolumeInfo = $Mount | Get-Volume
    Start-Sleep 1
    MountVol $DriveLetter $VolumeInfo.UniqueId
    Start-Sleep 5
    robocopy "$DriveLetter\" "$ENV:TEMP\Slipstream\Windows" /E /R:3 /W:5 /A-:R
    Start-Sleep 5
    Dismount-DiskImage -ImagePath $Windows_ISO
    
    Write-Host "Disable Read-Only on the copied files." -ForegroundColor Green
    Get-ChildItem -Path "$ENV:TEMP\Slipstream" -Recurse -File | ForEach-Object { $_.IsReadOnly=$False }
    Write-Host "Copying files to Winbak folder." -ForegroundColor Green
    robocopy "$ENV:TEMP\Slipstream\Windows" "$ENV:TEMP\Slipstream\Winbak" /E /R:3 /W:5 /A-:R
    $Indexes = Get-WindowsImage -ImagePath "$ENV:TEMP\Slipstream\Windows\sources\install.wim"
    Write-Host
    Write-Host "Index list of the provided Windows ISO." -ForegroundColor Yellow
    Write-Host "------------------------------------------------------------------"

    Set-Content -Path "$ENV:USERPROFILE\Desktop\ProcessLog.txt" -Value "Start of the process - Process Start Time: $(Get-Date)" -Force
    for ($i=1; $i -le $Indexes.Count; $i++) {
        if ($i -gt 1) {
            Write-Host "Index number:" $Indexes[$i].ImageIndex "-" $Indexes[$i].ImageName
            Write-Host "Rebuilding temp folder due to last index operations." -ForegroundColor Green
            MKDIR "$ENV:TEMP\Slipstream\Windows"   # Used to place extracted Windows ISO.
            MKDIR "$ENV:TEMP\Slipstream\Mount_Point" # Used to mount install.wim and boot.wim
            Write-Host "Copying files from the backup directory to the Windows directory." -ForegroundColor Green
            robocopy "$ENV:TEMP\Slipstream\Winbak" "$ENV:TEMP\Slipstream\Windows" /E /R:3 /W:5 /A-:R 
            Write-Host "Disable Read-Only on the copied files." -ForegroundColor Green
            Get-ChildItem -Path "$ENV:TEMP\Slipstream" -Recurse -File | ForEach-Object { $_.IsReadOnly=$False }

        }
        $WorkIndex = $Indexes[$i].ImageIndex
        Write-Host "Stripping all unused indexes (from high# to low#)." -ForegroundColor Green
        $Counter = $Indexes.Count
        While ($Counter -ge 1) {
            If ($Counter -ne $WorkIndex) { 
                Write-Host "Please wait removing index :" $Counter "-" $Indexes[($Counter-1)].ImageName
                Remove-WindowsImage -ImagePath "$ENV:TEMP\Slipstream\Windows\sources\install.wim" -Index $Counter -CheckIntegrity -LogLevel 1 >> null
            }
            $Counter = $Counter - 1
        }
        Write-Host "Only available index in the ISO:" -ForegroundColor Green
        $Index = Get-WindowsImage -ImagePath "$ENV:TEMP\Slipstream\Windows\sources\install.wim" -index 1
        Write-Host $Index.ImageIndex "-" $Index.ImageName
        # Mount the install.wim and install the VirtIO drivers to the given index.
        Get-ChildItem -Path "$ENV:TEMP\Slipstream" -Recurse -File | ForEach-Object { $_.IsReadOnly=$False }

        Write-Host "Mounting install.wim to temporary location." -ForegroundColor Green
        Mount-WindowsImage -Path "$ENV:TEMP\Slipstream\Mount_Point" -ImagePath "$ENV:TEMP\Slipstream\Windows\sources\install.wim" -Index 1 >> null
        Write-Host "Slipstream VirtIO drivers into the mounted install.wim" -ForegroundColor Green
        Add-WindowsDriver -Path "$ENV:TEMP\Slipstream\Mount_Point" -Driver "$ENV:TEMP\Slipstream\VirtIOStage" -Recurse -ForceUnsigned >> null
        Write-Host "Installed drivers in the install.wim" -ForegroundColor Green
        Get-WindowsDriver -Path "$ENV:TEMP\Slipstream\Mount_Point"
        Write-Host "Unmouting install.wim and save changes."-ForegroundColor Green
        Dismount-WindowsImage -Path "$ENV:TEMP\Slipstream\Mount_Point" -Save -CheckIntegrity
        Get-ChildItem -Path "$ENV:TEMP\Slipstream" -Recurse -File | ForEach-Object { $_.IsReadOnly=$False }

        # Mount boot.wim to add drivers into Windows setup index. The PE index is not needed if not using PXE boot/SCCM. If needed, change the script ;)
        Write-Host "Mount boot.wim to add the drivers into setup index." -ForegroundColor Green
        Mount-WindowsImage -Path "$ENV:TEMP\Slipstream\Mount_Point" -ImagePath "$ENV:TEMP\Slipstream\Windows\sources\boot.wim" -Index 2 >> null
        Write-Host "Slipstream VirtIO drivers into the mounted boot.wim" -ForegroundColor Green
        Add-WindowsDriver -Path "$ENV:TEMP\Slipstream\Mount_Point" -Driver  "$ENV:TEMP\Slipstream\VirtIOStage" -Recurse -ForceUnsigned >> null
        Write-Host "Installed drivers in the boot.wim" -ForegroundColor Green
        Get-WindowsDriver -Path "$ENV:TEMP\Slipstream\Mount_Point"
        Write-Host "Unmouting boot.wim and save changes."-ForegroundColor Green
        Dismount-WindowsImage -Path "$ENV:TEMP\Slipstream\Mount_Point" -Save -CheckIntegrity
        Get-ChildItem -Path "$ENV:TEMP\Slipstream" -Recurse -File | ForEach-Object { $_.IsReadOnly=$False }

        Remove-Item -Path "C:\WinISO\Media" -Force -Recurse -ErrorAction SilentlyContinue
        New-Item -ItemType Directory -Path "C:\WinISO\Media" -Force
        robocopy "$ENV:TEMP\Slipstream\Windows" "C:\WinISO\Media" /E /R:3 /W:5 /A-:R
        Set-Location "$env:systemdrive\Program Files (x86)"
        Write-Host "Create bootable Windows ISO from the temporary location." -ForegroundColor Green
        [string]$oscdimgPath = "C:\Program Files (x86)\Windows Kits\Assessment and Deployment Kit\Deployment Tools\amd64\Oscdimg\oscdimg.exe"
        [string]$sourceFolder = "$ENV:TEMP\Slipstream\Windows"
        [string]$isotmp2 = $Indexes[$i].ImageName + 'virtio.iso'
        [string]$isoPathfinal = "C:\ISOReady\$isotmp2"
        [string]$biosBoot = "C:\WinISO\Media\Boot\etfsboot.com"
        [string]$uefiBoot = "C:\WinISO\Media\EFI\boot\bootx64.efi"
        [string]$outputIso = "C:\Output\virtiocustomwindows.iso"
        [string]$bootData = '2#p0,e,b"{0}"#pEF,e,b"{1}"' -f $biosBoot, $uefiBoot;$arguments = @( "-m", "-o", "-u2", "-udfver102", "-bootdata:$bootData", "`"$sourceFolder`"", "`"$outputIso`"" )
        $process = Start-Process -FilePath $oscdimgPath -ArgumentList $arguments -Wait -NoNewWindow -PassThru
        Move-Item -Path $outputIso -Destination $isoPathfinal -Force
        Write-Host "Cleaning-up system in the temp directory" -ForegroundColor Green
        DISM /Cleanup-WIM  >> null
        DISM /Get-MountedWIMInfo >> null
        Remove-Item -Path "$ENV:TEMP\Slipstream\Windows" -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item -Path "$ENV:TEMP\Slipstream\Mount_Point" -Recurse -Force -ErrorAction SilentlyContinue
        Add-Content -Path "$ENV:USERPROFILE\\Desktop\\ProcessLog.txt" -Value "Created ISO: $isoPathfinal - Process Exit Code: $($process.ExitCode)" -Force
    }
    # Cleanup leftovers.
    Write-Host "Cleaning-up system in the temp directory" -ForegroundColor Green
    DISM /Cleanup-WIM  >> null
    DISM /Get-MountedWIMInfo >> null
}