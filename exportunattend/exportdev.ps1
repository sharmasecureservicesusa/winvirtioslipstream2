#Requires -RunAsAdministrator

# --- CONFIGURATION PATHS ---
$SourceDrive       = "D:\"                         # Root of mounted source ISO / USB
$WorkBaseDir       = "C:\ISO_Builds"              # Base working directory
$MountDir          = "C:\ISO_Builds\Mount"        # Temporary mount directory for DISM
$UnattendFolder    = "C:\AutounattendFiles"        # Directory holding XML files
$VirtIODriverPath  = "C:\ISOs\virtio-win"                   # Path to extracted VirtIO drivers
$OutputDir         = "C:\ISOfinal"              # Directory for output ISOs

# 1. Helper Function: Map Edition Name to KMS GVLK Key
function Get-GvlkKey ([string]$ImageName) {
    switch -Wildcard ($ImageName) {
        "*Server*2025*Datacenter*" { "D764K-2NDRG-47T6Q-P8T8W-YP6DF" }
        "*Server*2025*Standard*"   { "TVRH6-WHNXV-R9WG3-9XRFY-MY832" }
        "*Server*2022*Datacenter*" { "WX4NM-KYWYW-QJJR4-XV3QB-6VM33" }
        "*Server*2022*Standard*"   { "VDYBN-27WPP-V4HQT-9VMD4-VMK7H" }
        "*Enterprise*"             { "NPPR9-FWDCX-D2C8J-H872K-2YT43" }
        "*Pro*"                    { "W269N-WFGWX-YVC9B-4J6C9-T83GX" }
        default                    { "" }
    }
}

# 2. Helper Function: Build autounattend.xml from Metadata Template
function New-AutounattendXml {
    param (
        [string]$ImageName,
        [string]$Arch = "amd64",
        [string]$ProductKey = "",
        [securestring]$Password = (ConvertTo-SecureString "Heracles188!" -AsPlainText -Force)
    )

    $KeyXml = ""
    if ($ProductKey) {
        $KeyXml = @"
        <ProductKey>
          <Key>$ProductKey</Key>
          <WillShowUI>Never</WillShowUI>
        </ProductKey>
"@
    }

    return @"
<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend">
  <settings pass="windowsPE">
    <component name="Microsoft-Windows-International-Core-WinPE" processorArchitecture="$Arch" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <SetupUILanguage><UILanguage>en-US</UILanguage></SetupUILanguage>
      <InputLocale>en-US</InputLocale>
      <SystemLocale>en-US</SystemLocale>
      <UserLocale>en-US</UserLocale>
    </component>
    <component name="Microsoft-Windows-Setup" processorArchitecture="$Arch" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <ImageInstall>
        <OSImage>
          <InstallFrom>
            <MetaData>
              <Key>/IMAGE/NAME</Key>
              <Value>$ImageName</Value>
            </MetaData>
          </InstallFrom>
          <InstallTo>
            <DiskID>0</DiskID>
            <PartitionID>3</PartitionID>
          </InstallTo>
        </OSImage>
      </ImageInstall>
      <UserData>
        <AcceptEula>true</AcceptEula>
$KeyXml
      </UserData>
    </component>
  </settings>
  <settings pass="specialize">
    <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="$Arch" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <ComputerName>*</ComputerName>
      <TimeZone>UTC</TimeZone>
    </component>
  </settings>
  <settings pass="oobeSystem">
    <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="$Arch" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <OOBE>
        <HideEULAPage>true</HideEULAPage>
        <HideLocalAdministrationCode>true</HideLocalAdministrationCode>
        <HideOEMRegistrationScreen>true</HideOEMRegistrationScreen>
        <HideOnlineAccountScreens>true</HideOnlineAccountScreens>
        <HideWirelessSetupInOOBE>true</HideWirelessSetupInOOBE>
        <NetworkLocation>Work</NetworkLocation>
        <ProtectYourPC>3</ProtectYourPC>
      </OOBE>
      <UserAccounts>
        <AdministratorPassword>
          <Value>$Password</Value>
          <PlainText>true</PlainText>
        </AdministratorPassword>
      </UserAccounts>
    </component>
  </settings>
</unattend>
"@
}

# 3. Locate oscdimg.exe
$Oscdimg = "C:\Program Files (x86)\Windows Kits\10\Assessment and Deployment Kit\Deployment Tools\amd64\Oscdimg\oscdimg.exe"
if (-not (Test-Path $Oscdimg)) {
    Write-Error "oscdimg.exe not found. Install Windows ADK Deployment Tools."
    exit
}

# 4. Process Source Images
$SourceWim = Join-Path $SourceDrive "sources\install.wim"
if (-not (Test-Path $SourceWim)) { $SourceWim = Join-Path $SourceDrive "sources\install.esd" }

$Images = Get-WindowsImage -ImagePath $SourceWim
if (-not (Test-Path $OutputDir)) { New-Item -ItemType Directory -Path $OutputDir | Out-Null }

foreach ($Img in $Images) {
    $Index     = $Img.ImageIndex
    $RawName   = $Img.ImageName
    $Arch      = if ($Img.Architecture -eq 9) { "amd64" } else { "x86" }
    $CleanName = $RawName -replace '[^a-zA-Z0-9_\-]','_'
    $BuildDir  = Join-Path $WorkBaseDir "Build_Index_$Index"
    $TargetIso = Join-Path $OutputDir "$CleanName.iso"

    Write-Host "==================================================" -ForegroundColor Yellow
    Write-Host "Processing Index ${Index}: $RawName ($Arch)" -ForegroundColor Yellow
    Write-Host "==================================================" -ForegroundColor Yellow

    if (Test-Path $BuildDir) { Remove-Item $BuildDir -Recurse -Force }
    New-Item -ItemType Directory -Path $BuildDir | Out-Null

    # Copy base setup files
    robocopy $SourceDrive $BuildDir /E /XF "install.wim" "install.esd" /MT:16 /R:1 /W:1 /NDL /NFL /NJH /NJS
    if (-not (Test-Path "$BuildDir\sources")) { New-Item -ItemType Directory -Path "$BuildDir\sources" | Out-Null }

    # Export WIM
    $DestWim = "$BuildDir\sources\install.wim"
    Export-WindowsImage -SourceImagePath $SourceWim -SourceIndex $Index -DestinationImagePath $DestWim -CompressionType Max

    # Generate and write autounattend.xml from Metadata
    $ProductKey = Get-GvlkKey -ImageName $RawName
    $XmlContent = New-AutounattendXml -ImageName $RawName -Arch $Arch -ProductKey $ProductKey -Password $AdminPassword
    $XmlContent | Out-File -FilePath "$BuildDir\autounattend.xml" -Encoding utf8

    # Optional VirtIO Injection
    if (Test-Path $VirtIODriverPath) {
        if (-not (Test-Path $MountDir)) { New-Item -ItemType Directory -Path $MountDir | Out-Null }
        Mount-WindowsImage -ImagePath $DestWim -Index 1 -Path $MountDir
        Add-WindowsDriver -Path $MountDir -Driver $VirtIODriverPath -Recurse
        Dismount-WindowsImage -Path $MountDir -Save
    }

    # Build ISO
    $EtfsBoot = "$BuildDir\boot\etfsboot.com"
    $EfiSys   = "$BuildDir\efi\microsoft\boot\efisys.bin"
    $BootData = "2#p0,e,b`"$EtfsBoot`"#pEF,e,b`"$EfiSys`""

    Start-Process -FilePath $Oscdimg -ArgumentList "-m -o -u2 -udfver102 -bootdata:$BootData `"$BuildDir`" `"$TargetIso`"" -Wait -NoNewWindow
    Remove-Item -Path $BuildDir -Recurse -Force
}