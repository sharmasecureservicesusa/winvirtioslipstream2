$virtioDir = "C:\ISOs\virtio-win"

# Get all catalog (.cat) and driver (.sys) files
$driverFiles = Get-ChildItem -Path $virtioDir -Include *.cat, *.sys -Recurse

$results = foreach ($file in $driverFiles) {
    $sig = Get-AuthenticodeSignature -FilePath $file.FullName
    
    # Check if Microsoft is in the certificate chain
    $isWHQL = $false
    if ($sig.SignerCertificate) {
        $subject = $sig.SignerCertificate.Subject
        $issuer  = $sig.SignerCertificate.Issuer
        
        if ($subject -match "Microsoft Windows Hardware Compatibility" -or 
            $issuer -match "Microsoft Windows Hardware Compatibility") {
            $isWHQL = $true
        }
    }

    [PSCustomObject]@{
        Name       = $file.Name
        Folder     = $file.Directory.Name
        Status     = $sig.Status
        IsWHQL     = $isWHQL
        Signer     = if ($sig.SignerCertificate) { $sig.SignerCertificate.Subject.Split(',')[0] } else { "Unsigned" }
    }
}

# Display results in an easy-to-read table
$results | Format-Table -AutoSize


Get-ChildItem -Path "C:\ISOs\virtio-win" -Recurse -Filter "viostor.cat" | ForEach-Object {
    $sig = Get-AuthenticodeSignature $_.FullName
    $isWHQL = ($sig.SignerCertificate.Subject -match "Microsoft Windows Hardware Compatibility")
    [PSCustomObject]@{
        Path   = $_.DirectoryName
        Status = $sig.Status
        IsWHQL = $isWHQL
        Signer = if ($sig.SignerCertificate) { $sig.SignerCertificate.Subject.Split(',')[0] } else { "Unsigned" }
    }
} | Format-Table -AutoSize
