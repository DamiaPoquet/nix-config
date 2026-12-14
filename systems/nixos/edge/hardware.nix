# Baseline Proxmox KVM (AMD EPYC/Ryzen) hardware profile for Ginernet `edge`.
# Regenerate during `nixos-anywhere` with:
#   --generate-hardware-config nixos-generate-config ./systems/nixos/edge/hardware.nix
{
  lib,
  modulesPath,
  ...
}:
{
  imports = [
    (modulesPath + "/profiles/qemu-guest.nix")
  ];

  boot.initrd.availableKernelModules = [
    "virtio_pci"
    "virtio_scsi"
    "virtio_blk"
    "virtio_net"
    "sd_mod"
    "sr_mod"
  ];

  boot.kernelParams = [
    "console=tty0"
    "console=ttyS0,115200n8"
  ];

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
}
