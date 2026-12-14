# Host configuration for `nas` (Supermicro X9 + Xeon E3-1200 v2 + LSI IT-mode HBA).
# Unattended OS boot on dedicated SATA SSD + post-boot SSH-unlocked OpenZFS 4x2 mirror
# pool (`tank`, AES-256-GCM) serving macOS SMB3 shares for `dpoquet` and `mmartinez`.
{ hostname, user, ... }:
{
  imports = [
    ./disko.nix
    ./hardware.nix
    ../../../modules/nixos/nas-storage.nix
    ../../../modules/nixos/samba-macos.nix
  ];

  networking = {
    hostName = hostname;
    # Required 32-bit hex identifier so ZFS detects foreign-host pool imports safely.
    hostId = "a94f3c1e";
  };

  time.timeZone = "Europe/Madrid";

  # Hybrid BIOS (EF02) + UEFI Removable (EF00 /EFI/BOOT/BOOTX64.EFI) GRUB:
  # boots cleanly on Supermicro X9 whether firmware is set to Legacy BIOS, Dual, or UEFI,
  # without relying on buggy early AMI Aptio IV UEFI NVRAM variables.
  boot.loader = {
    systemd-boot.enable = false;
    efi.canTouchEfiVariables = false;
    grub = {
      enable = true;
      efiSupport = true;
      efiInstallAsRemovable = true;
    };
  };

  # Disable fstrim timer errors on ZFS HDD pool (`autotrim = "off"`); fstrim still trims Btrfs OS SSD.
  services.zfs.trim.enable = false;

  # Add your SSH public key(s) below before running `nixos-anywhere`.
  users.users.${user.username}.openssh.authorizedKeys.keys = [
    # "ssh-ed25519 AAAA... dpoquet@macbook"
  ];
}
