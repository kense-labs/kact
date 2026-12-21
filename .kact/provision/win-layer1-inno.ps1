# Layer 1 (Toolchain) Idempotent Provisioner for Windows Inno Setup Packager
$ErrorActionPreference = "Stop"
$InnoVer = if ($env:INNO_VER) { $env:INNO_VER } else { "6.3.3" }
Write-Host "Ensuring Inno Setup $InnoVer is installed for native EXE packaging"
