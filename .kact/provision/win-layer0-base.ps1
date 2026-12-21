# Layer 0 (OS Base) Idempotent Provisioner for Windows 11 QEMU Packager VMs
$ErrorActionPreference = "Stop"
# Enable OpenSSH Server & VirtIO services (SSH key injected via ephemeral seed.iso)
Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0 -ErrorAction SilentlyContinue
Set-Service -Name sshd -StartupType Automatic
Start-Service sshd
