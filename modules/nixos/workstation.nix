# Headless SSH development workstation profile with Podman (Btrfs driver + Docker compat).
{ pkgs, user, ... }:
{
  virtualisation = {
    containers = {
      enable = true;
      storage.settings.storage = {
        driver = "btrfs";
      };
    };

    podman = {
      enable = true;
      dockerCompat = true;
      dockerSocket.enable = true;
      defaultNetwork.settings.dns_enabled = true;
      autoPrune.enable = true;
    };
  };

  users.users.${user.username}.extraGroups = [ "podman" ];

  # Allows running unpatched dynamic Linux binaries (dev CLIs, game tools) cleanly on NixOS.
  programs.nix-ld.enable = true;

  environment.systemPackages = with pkgs; [
    btrfs-progs
    dnsutils
    ethtool
    htop
    lm_sensors
    nvtop
    pciutils
    podman-compose
    rsync
    smartmontools
    tmux
    usbutils
  ];
}
