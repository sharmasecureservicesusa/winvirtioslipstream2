<#
.SYNOPSIS
    Robust ISO Patcher:
    - Waits reliably for drive letter assignment (avoids null drive letter race conditions)
    - Strips ReadOnly filesystem attributes on copied ISO files (fixes WriteAllText Access Denied)
    - Adds clean UTF-8 Autounattend.xml at ISO root (Index 1 for Win11, Index 4 for Server)
    - Eliminates "Press any key" prompts on both BIOS & UEFI
    - Works cleanly in pipeline loops: Get-ChildItem *.iso | ForEach { & .\xmlpatchiso.ps1 -IsoPath $_.FullName }
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory=$true, ValueFromPipeline=$true)]
    [string]$IsoPath,
    [string]$CdimageDir = "C:\uupbuilds",
    [string]$AdminPass  = "P@ssw0rd1234!"
)

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Error "This script must be executed in an Administrator PowerShell window."
    exit 1
}

$ErrorActionPreference = "Stop"

if (-not (Test-Path $IsoPath)) {
    Write-Warning "Target ISO not found: $IsoPath"
    return
}

# Locate cdimage.exe from UUP builds
$cdimageExe = Get-ChildItem -Path $CdimageDir -Filter "cdimage.exe" -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName
if (-not $cdimageExe) {
    Write-Error "Could not find cdimage.exe under $CdimageDir."
    exit 1
}

$isoFileName = Split-Path $IsoPath -Leaf
Write-Host "`n========================================================" -ForegroundColor Cyan
Write-Host " PROCESSING ISO: $isoFileName" -ForegroundColor Cyan
Write-Host "========================================================" -ForegroundColor Cyan

# Use unique staging folder per ISO to avoid file-lock conflicts in loops
$uniqueId = [System.IO.Path]::GetFileNameWithoutExtension($IsoPath) -replace '[^\w\-]', ''
$stagingDir = "C:\iso_patch_$uniqueId"
if (Test-Path $stagingDir) { 
    # Clear read-only flags on previous temp directory before removing
    & attrib.exe -r "$stagingDir\*.*" /s /d 2>$null
    Remove-Item $stagingDir -Recurse -Force -ErrorAction SilentlyContinue 
}
New-Item -ItemType Directory -Path $stagingDir -Force | Out-Null

# -----------------------------------------------------------------------------
# 1. Mount ISO with Polling to Prevent Null Drive Letter
# -----------------------------------------------------------------------------
Write-Host "[*] Mounting ISO..." -ForegroundColor Cyan
$mount = Mount-DiskImage -ImagePath $IsoPath -StorageType ISO -PassThru

$driveLetter = $null
for ($i = 0; $i -lt 10; $i++) {
    Start-Sleep -Milliseconds 1000
    $vol = $mount | Get-Volume -ErrorAction SilentlyContinue
    if ($vol -and $vol.DriveLetter) {
        $driveLetter = $vol.DriveLetter + ":"
        break
    }
    $fallbackVol = Get-DiskImage -ImagePath $IsoPath -ErrorAction SilentlyContinue | Get-Volume -ErrorAction SilentlyContinue
    if ($fallbackVol -and $fallbackVol.DriveLetter) {
        $driveLetter = $fallbackVol.DriveLetter + ":"
        break
    }
}

if (-not $driveLetter) {
    Write-Error "Failed to obtain drive letter for mounted ISO: $IsoPath"
    Dismount-DiskImage -ImagePath $IsoPath -ErrorAction SilentlyContinue | Out-Null
    return
}

Write-Host "[+] ISO successfully mounted at: $driveLetter" -ForegroundColor Green

try {
    # -------------------------------------------------------------------------
    # 2. Extract Files to Staging (Strip Read-Only Flag with /A-:R)
    # -------------------------------------------------------------------------
    Write-Host "[*] Copying files to temporary staging area ($stagingDir)..." -ForegroundColor Cyan
    # /A-:R ensures copied files are NOT marked ReadOnly on your disk!
    robocopy "$driveLetter\" "$stagingDir\" /E /A-:R /R:1 /W:1 /NFL /NDL /NP /NJH /NJS | Out-Null

    # Immediately dismount source ISO to free the drive letter
    Dismount-DiskImage -ImagePath $IsoPath -ErrorAction SilentlyContinue | Out-Null

    # -------------------------------------------------------------------------
    # 3. Detect Architecture & Image Index Safely
    # -------------------------------------------------------------------------
    $imageFile = Join-Path $stagingDir "sources\install.wim"
    if (-not (Test-Path $imageFile)) {
        $imageFile = Join-Path $stagingDir "sources\install.esd"
    }

    $arch = "amd64"
    if (Test-Path $imageFile) {
        try {
            $dismOut = & dism.exe /Get-WimInfo "/WimFile:$imageFile" /Index:1
            if ($dismOut -match "Architecture\s*:\s*(\S+)") {
                $raw = $Matches.Trim().ToLower()
                if ($raw -match "arm64|aarch64") { $arch = "arm64" } else { $arch = "amd64" }
            }
        } catch {
            $arch = "amd64"
        }
    }

    # Detect Server vs Client
    $isServer = $isoFileName.ToLower() -match "server|2025|2k25"
    $targetIndex = if ($isServer) { 4 } else { 1 }

    Write-Host "[+] Target Architecture: $arch" -ForegroundColor Green
    Write-Host "[+] Auto-Install Target Index: $targetIndex ($([string]$(if ($isServer) { 'Server Datacenter Desktop Experience' } else { 'Client Edition 1' })))" -ForegroundColor Green

    # -------------------------------------------------------------------------
    # 4. Generate & Stage Autounattend.xml
    # -------------------------------------------------------------------------
    $featureList = "MultiPoint-Tools,Printing-PrintToPDFServices-Features,Printing-XPSServices-Features,SearchEngine-Client-Package,HypervisorPlatform,VirtualMachinePlatform,Windows-Identity-Foundation,Microsoft-Windows-Subsystem-Linux,Client-ProjFS,SimpleTCP,TelnetClient,TFTP,TIFFIFilter,WorkFolders-Client,LegacyComponents,DirectPlay,Printing-Foundation-Features,Printing-Foundation-InternetPrinting-Client,Printing-Foundation-LPRPortMonitor,MSRDC-Infrastructure,NetFx4-AdvSrvs,NetFx4Extended-ASPNET45,IIS-WebServerRole,IIS-WebServer,IIS-CommonHttpFeatures,IIS-HttpErrors,IIS-HttpRedirect,IIS-ApplicationDevelopment,IIS-Security,IIS-RequestFiltering,IIS-NetFxExtensibility45,IIS-HealthAndDiagnostics,IIS-HttpLogging,IIS-LoggingLibraries,IIS-RequestMonitor,IIS-HttpTracing,IIS-URLAuthorization,IIS-IPSecurity,IIS-Performance,IIS-HttpCompressionDynamic,IIS-WebServerManagementTools,IIS-ManagementScriptingTools,IIS-IIS6ManagementCompatibility,IIS-Metabase,WAS-WindowsActivationService,WAS-ProcessModel,WAS-ConfigurationAPI,IIS-HostableWebCore,IIS-StaticContent,IIS-DefaultDocument,IIS-DirectoryBrowsing,IIS-WebDAV,IIS-WebSockets,IIS-ApplicationInit,IIS-ISAPIFilter,IIS-ISAPIExtensions,IIS-ASPNET45,IIS-ASP,IIS-CGI,IIS-ServerSideIncludes,IIS-CustomLogging,IIS-BasicAuthentication,IIS-HttpCompressionStatic,IIS-ManagementConsole,IIS-ManagementService,IIS-FTPServer,IIS-FTPSvc,IIS-FTPExtensibility,WCF-Services45,WCF-HTTP-Activation45,WCF-Pipe-Activation45,WCF-MSMQ-Activation45,MSMQ-Container,MSMQ-DCOMProxy,MSMQ-Server,MSMQ-ADIntegration,MSMQ-HTTP,MSMQ-Multicast,MSMQ-Triggers,IIS-CertProvider,IIS-WindowsAuthentication,IIS-DigestAuthentication,IIS-ClientCertificateMappingAuthentication,IIS-IISCertificateMappingAuthentication,IIS-ODBCLogging,MediaPlayback,WindowsMediaPlayer,Microsoft-Hyper-V-All,Microsoft-Hyper-V,Microsoft-Hyper-V-Tools-All,Microsoft-Hyper-V-Management-PowerShell,Microsoft-Hyper-V-Hypervisor,Microsoft-Hyper-V-Services,Microsoft-Hyper-V-Management-Clients,HostGuardian,Client-DeviceLockdown,Client-EmbeddedShellLauncher,Client-EmbeddedBootExp,Client-EmbeddedLogon,Client-KeyboardFilter,Client-UnifiedWriteFilter,Containers-DisposableClientVM,DataCenterBridging,ServicesForNFS-ClientOnly,ClientForNFS-Infrastructure,NFS-Administration,Containers,Containers-HNS,Containers-SDN,SmbDirect,MultiPoint-Connector,MultiPoint-Connector-Services"

    return @"
<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend">
  <settings pass="windowsPE">
    <component name="Microsoft-Windows-International-Core-WinPE" processorArchitecture="$Arch" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
      <SetupUILanguage>
        <UILanguage>en-US</UILanguage>
      </SetupUILanguage>
      <InputLocale>en-US</InputLocale>
      <SystemLocale>en-US</SystemLocale>
      <UILanguage>en-US</UILanguage>
      <UserLocale>en-US</UserLocale>
    </component>
    <component name="Microsoft-Windows-Setup" processorArchitecture="$Arch" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
      <RunSynchronous>
        <!-- Bypass Hardware & Account Requirements -->
        <RunSynchronousCommand wcm:action="add">
          <Order>1</Order>
          <Path>reg.exe add "HKLM\SYSTEM\Setup\LabConfig" /v BypassTPMCheck /t REG_DWORD /d 1 /f</Path>
          <Description>Bypass TPM</Description>
        </RunSynchronousCommand>
        <RunSynchronousCommand wcm:action="add">
          <Order>2</Order>
          <Path>reg.exe add "HKLM\SYSTEM\Setup\LabConfig" /v BypassSecureBootCheck /t REG_DWORD /d 1 /f</Path>
          <Description>Bypass SecureBoot</Description>
        </RunSynchronousCommand>
        <RunSynchronousCommand wcm:action="add">
          <Order>3</Order>
          <Path>reg.exe add "HKLM\SYSTEM\Setup\LabConfig" /v BypassRAMCheck /t REG_DWORD /d 1 /f</Path>
          <Description>Bypass RAM</Description>
        </RunSynchronousCommand>
        <RunSynchronousCommand wcm:action="add">
          <Order>4</Order>
          <Path>reg.exe add "HKLM\SYSTEM\Setup\LabConfig" /v BypassCPUCheck /t REG_DWORD /d 1 /f</Path>
          <Description>Bypass CPU</Description>
        </RunSynchronousCommand>
        <RunSynchronousCommand wcm:action="add">
          <Order>5</Order>
          <Path>reg.exe add "HKLM\SYSTEM\Setup\LabConfig" /v BypassStorageCheck /t REG_DWORD /d 1 /f</Path>
          <Description>Bypass Storage</Description>
        </RunSynchronousCommand>
        <RunSynchronousCommand wcm:action="add">
          <Order>6</Order>
          <Path>reg.exe add "HKLM\SYSTEM\Setup\LabConfig" /v BypassDiskCheck /t REG_DWORD /d 1 /f</Path>
          <Description>Bypass Disk</Description>
        </RunSynchronousCommand>
        <RunSynchronousCommand wcm:action="add">
          <Order>7</Order>
          <Path>reg.exe add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\OOBE" /v BypassNRO /t REG_DWORD /d 1 /f</Path>
          <Description>Bypass MSA</Description>
        </RunSynchronousCommand>
      </RunSynchronous>
      <DiskConfiguration>
        <Disk wcm:action="add">
          <DiskID>0</DiskID>
          <WillWipeDisk>true</WillWipeDisk>
          <CreatePartitions>
            <CreatePartition wcm:action="add">
              <Order>1</Order>
              <Type>EFI</Type>
              <Size>100</Size>
            </CreatePartition>
            <CreatePartition wcm:action="add">
              <Order>2</Order>
              <Type>MSR</Type>
              <Size>16</Size>
            </CreatePartition>
            <CreatePartition wcm:action="add">
              <Order>3</Order>
              <Type>Primary</Type>
              <Extend>true</Extend>
            </CreatePartition>
          </CreatePartitions>
          <ModifyPartitions>
            <ModifyPartition wcm:action="add">
              <Order>1</Order>
              <PartitionID>1</PartitionID>
              <Format>FAT32</Format>
              <Label>System</Label>
            </ModifyPartition>
            <ModifyPartition wcm:action="add">
              <Order>2</Order>
              <PartitionID>2</PartitionID>
            </ModifyPartition>
            <ModifyPartition wcm:action="add">
              <Order>3</Order>
              <PartitionID>3</PartitionID>
              <Format>NTFS</Format>
              <Label>Windows</Label>
              <Letter>C</Letter>
            </ModifyPartition>
          </ModifyPartitions>
        </Disk>
      </DiskConfiguration>
      <ImageInstall>
        <OSImage>
          <InstallFrom>
            <MetaData wcm:action="add">
              <Key>/IMAGE/INDEX</Key>
              <Value>$ImageIndex</Value>
            </MetaData>
          </InstallFrom>
          <InstallTo>
            <DiskID>0</DiskID>
            <PartitionID>3</PartitionID>
          </InstallTo>
          <WillShowUI>Never</WillShowUI>
        </OSImage>
      </ImageInstall>
      <UserData>
        <AcceptEula>true</AcceptEula>
        <ProductKey>
          <Key>$productKey</Key>
          <WillShowUI>Never</WillShowUI>
        </ProductKey>
      </UserData>
    </component>
  </settings>
  <settings pass="specialize">
    <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="$Arch" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
      <ComputerName>*</ComputerName>
      <TimeZone>Pacific Standard Time</TimeZone>
    </component>
  </settings>
  <settings pass="oobeSystem">
    <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="$Arch" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
      <OOBE>
        <HideEULAPage>true</HideEULAPage>
        <HideLocalAccountScreen>true</HideLocalAccountScreen>
        <HideOEMRegistrationScreens>true</HideOEMRegistrationScreens>
        <HideOnlineAccountScreens>true</HideOnlineAccountScreens>
        <HideWirelessSetupInOOBE>true</HideWirelessSetupInOOBE>
        <ProtectYourPC>3</ProtectYourPC>
      </OOBE>
      <UserAccounts>
        <AdministratorPassword>
          <Value>$Password</Value>
          <PlainText>true</PlainText>
        </AdministratorPassword>
        <LocalAccounts>
          <LocalAccount wcm:action="add">
            <Name>Administrator</Name>
            <Group>Administrators</Group>
            <Password>
              <Value>$Password</Value>
              <PlainText>true</PlainText>
            </Password>
          </LocalAccount>
        </LocalAccounts>
      </UserAccounts>
      <AutoLogon>
        <Enabled>true</Enabled>
        <Username>Administrator</Username>
        <Password>
          <Value>$Password</Value>
          <PlainText>true</PlainText>
        </Password>
      </AutoLogon>
      <FirstLogonCommands>
        <SynchronousCommand wcm:action="add">
          <Order>1</Order>
          <CommandLine>powershell.exe -ExecutionPolicy Bypass -Command "winrm quickconfig -quiet; winrm set winrm/config/service '@{AllowUnencrypted=\"true\"}'; winrm set winrm/config/service/auth '@{Basic=\"true\"}'; Set-Service WinRM -StartupType Automatic; Start-Service WinRM; netsh advfirewall firewall set rule group=\"Windows Remote Management\" new enable=yes"</CommandLine>
          <Description>Configure WinRM</Description>
        </SynchronousCommand>
        <SynchronousCommand wcm:action="add">
          <Order>2</Order>
          <CommandLine>powershell.exe -ExecutionPolicy Bypass -Command "$raw='$featureList'; `$list=`$raw.Split(','); Get-WindowsOptionalFeature -Online | Where-Object { `$_.FeatureName -in `$list -and `$_.State -ne 'Enabled' } | ForEach-Object { Enable-WindowsOptionalFeature -Online -FeatureName `$_.FeatureName -All -NoRestart -WarningAction SilentlyContinue }"</CommandLine>
          <Description>Enable Optional Features</Description>
        </SynchronousCommand>
      </FirstLogonCommands>
    </component>
  </settings>
</unattend>
"@


    # Explicitly clear read-only flag on existing destination Autounattend.xml if present
    $destXml = Join-Path $stagingDir "Autounattend.xml"
    if (Test-Path $destXml) {
        & attrib.exe -r "$destXml" 2>$null
        Remove-Item -Path $destXml -Force -ErrorAction SilentlyContinue
    }

    # Write new XML without BOM
    [System.IO.File]::WriteAllText($destXml, $xmlContent, (New-Object System.Text.UTF8Encoding($false)))
    Write-Host "[+] Staged clean Autounattend.xml (Arch: $arch, Index: $targetIndex)" -ForegroundColor Green

    # -------------------------------------------------------------------------
    # 5. Remove Boot Prompts (BIOS & UEFI)
    # -------------------------------------------------------------------------
    # A. BIOS prompt
    $bootfix = Join-Path $stagingDir "boot\bootfix.bin"
    if (Test-Path $bootfix) {
        & attrib.exe -r "$bootfix" 2>$null
        Remove-Item $bootfix -Force -ErrorAction SilentlyContinue
        Write-Host "[+] Removed boot\bootfix.bin (BIOS prompt removed)" -ForegroundColor Green
    }

    # B. UEFI boot sector prompt
    $efiSys = Join-Path $stagingDir "efi\microsoft\boot\efisys.bin"
    $efiSysNoPrompt = Join-Path $stagingDir "efi\microsoft\boot\efisys_noprompt.bin"
    if (Test-Path $efiSysNoPrompt) {
        & attrib.exe -r "$efiSys" 2>$null
        Copy-Item $efiSysNoPrompt -Destination $efiSys -Force
        Write-Host "[+] Overwrote efisys.bin with efisys_noprompt.bin" -ForegroundColor Green
    }

    # C. UEFI loader application prompt
    $cdboot = Join-Path $stagingDir "efi\microsoft\boot\cdboot.efi"
    $cdbootNoPrompt = Join-Path $stagingDir "efi\microsoft\boot\cdboot_noprompt.efi"
    if (Test-Path $cdbootNoPrompt) {
        & attrib.exe -r "$cdboot" 2>$null
        Copy-Item $cdbootNoPrompt -Destination $cdboot -Force
        Write-Host "[+] Overwrote cdboot.efi with cdboot_noprompt.efi (UEFI loader prompt removed)" -ForegroundColor Green
    }

    # -------------------------------------------------------------------------
    # 6. Repack Bootable ISO
    # -------------------------------------------------------------------------
    $parentDir = Split-Path $IsoPath -Parent
    $cleanName = [System.IO.Path]::GetFileNameWithoutExtension($IsoPath) -replace '_(unattended|noprompt|patched|final).*$', ''
    $timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
    $outputIso = Join-Path $parentDir "${cleanName}_final_${timestamp}.iso"

    Write-Host "[*] Compiling bootable ISO with cdimage.exe..." -ForegroundColor Cyan

    $etfsBoot = Join-Path $stagingDir "boot\etfsboot.com"
    $cdimageArgs = @(
        "-m", "-o", "-u2", "-udfver102",
        "-bootdata:2#p0,e,b$etfsBoot#pEF,e,b$efiSys",
        $stagingDir,
        $outputIso
    )

    & $cdimageExe $cdimageArgs | Out-Null

    Write-Host "`n[SUCCESS] Patched ISO Ready: $outputIso ($([math]::Round((Get-Item $outputIso).Length / 1GB, 2)) GB)" -ForegroundColor Green
}
finally {
    Dismount-DiskImage -ImagePath $IsoPath -ErrorAction SilentlyContinue | Out-Null
    if (Test-Path $stagingDir) {
        & attrib.exe -r "$stagingDir\*.*" /s /d 2>$null
        Remove-Item $stagingDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
