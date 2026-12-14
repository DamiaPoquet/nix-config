# Shared NixOS base module imported by all Linux hosts in `systems/nixos/<host>`.
{
  lib,
  pkgs,
  self,
  user,
  ...
}:
{
  nixpkgs.config.allowUnfree = true;

  nix = {
    settings = {
      experimental-features = [
        "nix-command"
        "flakes"
      ];
      auto-optimise-store = true;
      warn-dirty = false;
      trusted-users = [
        "root"
        "@wheel"
      ];
      substituters = [
        "https://cache.nixos.org"
        "https://cache.nixos-cuda.org"
      ];
      trusted-public-keys = [
        "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
        "cache.nixos-cuda.org:74DUi4Ye579gUqzH4ziL9IyiJBlDpMRn9MBN8oNan9M="
      ];
    };

    gc = {
      automatic = true;
      dates = "weekly";
      options = "--delete-older-than 14d";
    };
  };

  boot.loader = {
    systemd-boot = {
      enable = lib.mkDefault true;
      configurationLimit = lib.mkDefault 10;
    };
    efi.canTouchEfiVariables = lib.mkDefault true;
  };

  networking = {
    networkmanager.enable = true;
    firewall.enable = true;
  };

  services.avahi = {
    enable = true;
    nssmdns4 = true;
    openFirewall = true;
    settings.publish = {
      disable-publishing = false;
      disable-user-service-publishing = false;
      publish-addresses = true;
    };
  };

  services.openssh = {
    enable = true;
    openFirewall = true;
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "no";
    };
  };

  services.fstrim.enable = true;
  zramSwap.enable = true;

  i18n.defaultLocale = lib.mkDefault "en_US.UTF-8";

  programs.zsh = {
    enable = true;
    # Home Manager runs cached compinit once after extending fpath (avoid double compinit).
    enableGlobalCompInit = false;
  };

  users.users.${user.username} = {
    isNormalUser = true;
    description = user.fullName;
    extraGroups = [
      "wheel"
      "networkmanager"
    ];
    shell = pkgs.zsh;
    # Keeps systemd --user services (PipeWire, headless Sway, Sunshine) alive at boot
    # without requiring an interactive login session.
    linger = true;
  };

  environment.systemPackages = with pkgs; [
    git
    vim
  ];

  system = {
    configurationRevision = self.rev or self.dirtyRev or null;
    stateVersion = "26.11";
  };
}
