# Baseline AMD Ryzen 5 5600X hardware configuration for `workstation`.
# During first-time provisioning, `nixos-anywhere --generate-hardware-config
# nixos-generate-config ./systems/nixos/workstation/hardware.nix` can regenerate
# board-specific initrd modules here (disk filesystems remain managed by disko.nix).
{
  config,
  lib,
  modulesPath,
  ...
}:
{
  imports = [
    (modulesPath + "/installer/scan/not-detected.nix")
  ];

  boot.initrd.availableKernelModules = [
    "nvme"
    "xhci_pci"
    "ahci"
    "usbhid"
    "usb_storage"
    "sd_mod"
  ];

  hardware.enableRedistributableFirmware = true;
  hardware.cpu.amd.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
}
