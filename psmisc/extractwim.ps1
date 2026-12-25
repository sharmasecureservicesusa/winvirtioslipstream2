$DriveLetter = "T:"
$Windows_ISO = "C:\ISOs\win\amd64_Windows_InsiderPreview_Server_vNext_en-us_29659_1000.iso"
$Mount = Mount-DiskImage -ImagePath $Windows_ISO -NoDriveLetter
$VolumeInfo = $Mount | Get-Volume
start-sleep 5
MountVol $DriveLetter $VolumeInfo.UniqueId
Remove-Item -Path "C:\WinISO\Media" -Recurse -Force
$Mount = Mount-DiskImage -ImagePath $Windows_ISO -NoDriveLetter
start-sleep 5
robocopy "$DriveLetter\" "C:\WinISO\Media" /E /R:3 /W:5 /A-:R
Start-Sleep 5
Get-ChildItem -Path "C:\WinISO\Media" -Recurse -File | ForEach-Object { $_.IsReadOnly=$False }
takeown /f "C:\WinISO\Media" /a /r /d y
icacls "C:\WinISO\Media" /grant administrators:F /t
Get-ChildItem -Path "C:\WinISO\Media" -Recurse -File | ForEach-Object { $_.IsReadOnly=$False }
Dismount-DiskImage -ImagePath $Windows_ISO