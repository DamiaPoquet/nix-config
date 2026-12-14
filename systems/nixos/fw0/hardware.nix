# Baseline bare-metal router hardware profile for `fw0` (Intel X710 + onboard RJ45).
# Regenerate board-specific initrd modules during `nixos-anywhere` with:
#   --generate-hardware-config nixos-generate-config ./systems/nixos/fw0/hardware.nix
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

  # Include Intel X710 (`i40e`/`iavf`) alongside onboard RJ45 drivers so stage-1 initrd
  # LUKS SSH unlock (:2222) works on any port before stage-2 `vpp.service` binds X710 to vfio-pci.
  boot.initrd.availableKernelModules = [
    "nvme"
    "xhci_pci"
    "ahci"
    "usbhid"
    "usb_storage"
    "sd_mod"
    "i40e"
    "iavf"
    "igc"
    "igb"
    "e1000e"
  ];

  # Enable VGA + Serial-over-LAN console for IPMI / headless recovery (matching IPng routers).
  boot.kernelParams = [
    "console=tty0"
    "console=ttyS0,115200n8"
  ];

  hardware.enableRedistributableFirmware = true;
  hardware.cpu.intel.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;
  hardware.cpu.amd.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
}
