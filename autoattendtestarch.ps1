<#
.SYNOPSIS
    Mounts a Windows ISO, inspects the internal install.wim/install.esd metadata,
    parses Autounattend.xml, and verifies that the unattended file matches the OS.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory=$false)]
    [string]$IsoPath
)

$ErrorActionPreference = "Stop"

# If no path specified, select the latest ISO in C:\ISOReady
if (-not $IsoPath) {
    $foundIso = Get-ChildItem -Path @("C:\ISOReady", "C:\uupbuilds") -Filter "*.iso" -Recurse -ErrorAction SilentlyContinue |
                Where-Object { $_.DirectoryName -notmatch "_cache" -and $_.Name -notmatch "virtio" } |
                Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($foundIso) { $IsoPath = $foundIso.FullName }
}

if (-not $IsoPath -or -not (Test-Path $IsoPath)) {
    Write-Error "Could not find a valid ISO file. Pass -IsoPath 'C:\path\to\file.iso'"
    exit 1
}

Write-Host "`n========================================================" -ForegroundColor Cyan
Write-Host " INSPECTING ISO: $(Split-Path $IsoPath -Leaf)" -ForegroundColor Cyan
Write-Host " Full Path: $IsoPath" -ForegroundColor DarkGray
Write-Host "========================================================" -ForegroundColor Cyan

# Mount ISO
$mount = Mount-DiskImage -ImagePath $IsoPath -StorageType ISO -PassThru
$drive = ($mount | Get-Volume).DriveLetter + ":"

try {
    # -------------------------------------------------------------------------
    # 1. Check for Autounattend.xml at Root
    # -------------------------------------------------------------------------
    $unattendFile = Join-Path $drive "Autounattend.xml"
    if (-not (Test-Path $unattendFile)) {
        Write-Host "[-] [FAIL] Autounattend.xml is MISSING from the ISO root!" -ForegroundColor Red
        return
    }
    Write-Host "[+] [PASS] Autounattend.xml found at ISO root." -ForegroundColor Green

    # Parse XML content
    try {
        [xml]$xml = Get-Content -Path $unattendFile -Raw -Encoding UTF8
    } catch {
        Write-Host "[-] [FAIL] Autounattend.xml is not valid XML: $($_.Exception.Message)" -ForegroundColor Red
        return
    }

    # Extract XML Architectures
    $xmlComponents = $xml.unattend.settings.component
    $xmlArchs = $xmlComponents | Select-Object -ExpandProperty processorArchitecture -Unique
    Write-Host "[*] Architecture(s) configured in Autounattend.xml: $($xmlArchs -join ', ')" -ForegroundColor Cyan

    # -------------------------------------------------------------------------
    # 2. Inspect Windows OS Image Metadata (WIM / ESD)
    # -------------------------------------------------------------------------
    $imageFile = Join-Path $drive "sources\install.wim"
    if (-not (Test-Path $imageFile)) {
        $imageFile = Join-Path $drive "sources\install.esd"
    }

    if (-not (Test-Path $imageFile)) {
        Write-Host "[-] [FAIL] Neither install.wim nor install.esd found in \sources\ folder!" -ForegroundColor Red
        return
    }

    Write-Host "[*] Reading OS Image Metadata from $(Split-Path $imageFile -Leaf)..." -ForegroundColor Cyan

    # Query Index 1 specifically so DISM populates the full architecture object
    $index1Details = Get-WindowsImage -ImagePath $imageFile -Index 1
    $allEditions   = Get-WindowsImage -ImagePath $imageFile

    Write-Host "`n---------------- OS Editions in Image ----------------" -ForegroundColor DarkGray
    $allEditions | Select-Object ImageIndex, ImageName, EditionId | Format-Table -AutoSize

    # Resolve Architecture cleanly
    $osArch = $null
    if ($index1Details.Architecture) {
        $raw = $index1Details.Architecture.ToString().ToLower()
        # Handle numeric and string DISM returns: 9 = amd64/x64, 12 = arm64, 0 = x86
        if ($raw -eq "9" -or $raw -eq "x64" -or $raw -eq "amd64") { $osArch = "amd64" }
        elseif ($raw -eq "12" -or $raw -eq "arm64" -or $raw -eq "aarch64") { $osArch = "arm64" }
        elseif ($raw -eq "0" -or $raw -eq "x86") { $osArch = "x86" }
        else { $osArch = $raw }
    } else {
        # Fallback to DISM /Get-WimInfo CLI if PowerShell property is empty
        $dismInfo = dism.exe /Get-WimInfo /WimFile:$imageFile /Index:1
        if ($dismInfo -match "Architecture\s*:\s*(.*)") {
            $parsed = $Matches.Trim().ToLower()
            $osArch = if ($parsed -match "x64|amd64") { "amd64" } elseif ($parsed -match "arm64") { "arm64" } else { $parsed }
        }
    }

    Write-Host "Detected Target OS Architecture: " -NoNewline
    Write-Host "$osArch" -ForegroundColor Yellow

    # -------------------------------------------------------------------------
    # 3. Architecture Compatibility Validation
    # -------------------------------------------------------------------------
    Write-Host "`n---------------- Validation Results ----------------" -ForegroundColor DarkGray
    $archMismatch = $false

    foreach ($arch in $xmlArchs) {
        if ($arch.ToLower() -ne $osArch) {
            $archMismatch = $true
            Write-Host "[-] [MISMATCH] XML specifies processorArchitecture='$arch', but OS Image is '$osArch'!" -ForegroundColor Red
        }
    }

    if (-not $archMismatch -and $osArch) {
        Write-Host "[+] [PASS] Architecture MATCH: Both the Image and Autounattend.xml are configured for '$osArch'." -ForegroundColor Green
    } else {
        Write-Host "[-] [FAIL] Setup will ignore Autounattend.xml due to architecture mismatch!" -ForegroundColor Red
    }

    # -------------------------------------------------------------------------
    # 4. Answer File Integrity Checks
    # -------------------------------------------------------------------------
    # Check for EFI/GPT disk configuration
    $diskConfig = $xml.unattend.settings | Where-Object { $_.pass -eq "windowsPE" } |
                  Select-Object -ExpandProperty component |
                  Where-Object { $_.name -match "Microsoft-Windows-Setup" } |
                  Select-Object -ExpandProperty DiskConfiguration -ErrorAction SilentlyContinue

    if ($diskConfig) {
        Write-Host "[+] [PASS] Disk partitioning is defined for automated wipe/install." -ForegroundColor Green
    } else {
        Write-Host "[!] [WARN] No DiskConfiguration found in windowsPE." -ForegroundColor Yellow
    }

    # Check for LabConfig bypasses
    $runSynch = $xml.unattend.settings | Where-Object { $_.pass -eq "windowsPE" } |
                Select-Object -ExpandProperty component |
                Where-Object { $_.name -match "Microsoft-Windows-Setup" } |
                Select-Object -ExpandProperty RunSynchronous -ErrorAction SilentlyContinue

    $bypasses = $runSynch.RunSynchronousCommand.Path | Where-Object { $_ -match "LabConfig" }
    if ($bypasses) {
        Write-Host "[+] [PASS] LabConfig bypass commands found ($($bypasses.Count) hardware checks bypassed)." -ForegroundColor Green
    } else {
        Write-Host "[!] [WARN] No LabConfig bypasses detected." -ForegroundColor Yellow
    }

    # Check for FirstLogonCommands
    $firstLogon = $xml.unattend.settings | Where-Object { $_.pass -eq "oobeSystem" } |
                  Select-Object -ExpandProperty component |
                  Where-Object { $_.name -match "Microsoft-Windows-Shell-Setup" } |
                  Select-Object -ExpandProperty FirstLogonCommands -ErrorAction SilentlyContinue

    if ($firstLogon) {
        Write-Host "[+] [PASS] FirstLogonCommands detected ($($firstLogon.SynchronousCommand.Count) post-install commands configured)." -ForegroundColor Green
    }

}
finally {
    # Only dismount after all reading and processing is finished
    Write-Host "`n[*] Dismounting ISO..." -ForegroundColor Cyan
    Dismount-DiskImage -ImagePath $IsoPath | Out-Null
    Write-Host "[+] Dismount complete.`n" -ForegroundColor Green
}
