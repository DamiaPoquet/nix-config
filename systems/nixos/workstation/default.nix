# Host configuration for `workstation` (AMD Ryzen 5 5600X + NVIDIA GTX 1070).
# Headless LUKS2 + Lanzaboote Secure Boot gaming, streaming (Artemis/Sunshine),
# SSH workstation (Podman), and QEMU/KVM virtualization host.
{ hostname, user, ... }:
{
  imports = [
    ./disko.nix
    ./hardware.nix
    ../../../modules/nixos/secure-boot.nix
    ../../../modules/nixos/nvidia-pascal.nix
    ../../../modules/nixos/gaming.nix
    ../../../modules/nixos/headless-streaming.nix
    ../../../modules/nixos/virtualization.nix
    ../../../modules/nixos/tailscale.nix
    ../../../modules/nixos/workstation.nix
  ];

  networking.hostName = hostname;
  time.timeZone = "Europe/Madrid";

  # Add your SSH public key(s) below before running `nixos-anywhere`.
  # This list automatically authorizes both stage-2 SSH (`dpoquet@workstation:22`)
  # and stage-1 initrd LUKS unlock SSH (`root@workstation:2222`).
  users.users.${user.username}.openssh.authorizedKeys.keys = [
    # "ssh-ed25519 AAAA... dpoquet@macbook"
  ];
}
