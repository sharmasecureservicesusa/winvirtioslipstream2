# Sample C:\Windows\Setup\Scripts\postinstall.ps1
Start-Transcript -Path "C:\Windows\Temp\postinstall.log" -Append

Write-Host "Configuring remote management..."
# Enable WinRM for remote automation (Ansible / Packer)
Enable-PSRemoting -Force -SkipNetworkProfileCheck
Set-NetFirewallRule -Name "WINRM-HTTP-In-TCP" -RemoteAddress Any -Enabled True

# Enable Remote Desktop
Set-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Control\Terminal Server' -Name "fDenyTSConnections" -Value 0
Enable-NetFirewallRule -DisplayGroup "Remote Desktop"

# Ensure NTP time sync operates correctly inside VM
w32tm /config /manualpeerlist:"pool.ntp.org" /syncfromflags:manual /reliable:yes /update
Restart-Service w32time

Stop-Transcript
