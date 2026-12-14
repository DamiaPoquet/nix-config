# QEMU / KVM + libvirtd virtualization host for AMD Ryzen 5 5600X (AMD-V + IOMMU).
{ pkgs, user, ... }:
{
  boot.kernelModules = [ "kvm-amd" ];
  boot.kernelParams = [
    "amd_iommu=on"
    "iommu=pt"
  ];

  security.polkit.enable = true;

  virtualisation = {
    libvirtd = {
      enable = true;
      onBoot = "ignore";
      onShutdown = "shutdown";
      qemu = {
        package = pkgs.qemu_kvm;
        runAsRoot = true;
        # Note: virtualisation.libvirtd.qemu.ovmf was removed in NixOS 25.11+;
        # QEMU exposes bundled EDK II OVMF firmware automatically under /run/libvirt/nix-ovmf.
        swtpm.enable = true;
        vhostUserPackages = [ pkgs.virtiofsd ];
      };
    };

    spiceUSBRedirection.enable = true;
  };

  programs.virt-manager.enable = true;
  programs.dconf.enable = true;

  users.users.${user.username}.extraGroups = [
    "kvm"
    "libvirtd"
  ];

  # Allow NAT DHCP/DNS/forwarding on libvirt's default bridge (virbr0).
  networking.firewall.trustedInterfaces = [ "virbr0" ];
  boot.kernel.sysctl."net.ipv4.ip_forward" = 1;

  # Apply Btrfs NoCoW (+C) strictly to /var/lib/libvirt/images while keeping
  # compress=zstd + CoW intact on the rest of the Btrfs filesystem.
  systemd.tmpfiles.rules = [
    "d /var/lib/libvirt/images 0711 root root -"
    "h /var/lib/libvirt/images - - - - +C"
  ];

  environment.systemPackages = with pkgs; [
    cloud-utils
    libguestfs-with-appliance
    spice-gtk
    virt-viewer
  ];
}
