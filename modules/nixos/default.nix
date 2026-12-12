# Shared NixOS base module stub for future Linux hosts in `systems/nixos/<host>`.
# Wire this up in `flake.nix` under `nixosConfigurations` alongside
# `home-manager.nixosModules.home-manager` importing `modules/home`.
{
  lib,
  pkgs,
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
      trusted-users = [
        "root"
        "@wheel"
      ];
    };

    gc = {
      automatic = true;
      dates = "weekly";
      options = "--delete-older-than 14d";
    };
  };

  programs.zsh = {
    enable = true;
    # Home Manager runs cached compinit once after extending fpath (avoid double compinit).
    enableGlobalCompInit = false;
  };

  users.users.${user.username} = {
    isNormalUser = true;
    description = user.fullName;
    extraGroups = [ "wheel" ];
    shell = lib.mkDefault pkgs.zsh;
  };
}
