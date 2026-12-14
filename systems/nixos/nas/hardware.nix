# Hardware profile for `nas` (Supermicro X9SCM BIOS 2.3a + Intel Xeon E3-1230 v2
# + 32 GB ECC DDR3 + Dell/LSI SAS2008 IT-mode HBA FW 20.00.07.00 + dual Intel e1000e).
# Verified against live NixOS 26.11 hardware inspection over IPMI SOL.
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

  boot = {
    initrd.availableKernelModules = [
      "ahci"
      "mpt3sas"
      "ehci_pci"
      "e1000e"
      "usbhid"
      "usb_storage"
      "sd_mod"
    ];
    kernelModules = [
      "kvm-intel"
      "ipmi_si"
      "ipmi_devintf"
    ];
    kernelParams = [
      # Supermicro X9SCM IPMI Serial-over-LAN (SOL) enumerates as COM3 (ttyS2, 0x3e8).
      "console=tty0"
      "console=ttyS2,115200n8"
      # Prevents Intel 82574L (eno1) Hardware Unit Hang & LSI SAS2008 ASPM warnings
      # when AMI Aptio IV BIOS does not delegate PCIe ASPM control to Linux.
      "pcie_aspm=off"
    ];
  };

  hardware.enableRedistributableFirmware = true;
  hardware.cpu.intel.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
}
