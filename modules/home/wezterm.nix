{ lib, pkgs, ... }:
{
  # On macOS, WezTerm.app is installed via the Homebrew cask in modules/darwin/homebrew.nix.
  # On Linux/NixOS, install WezTerm from nixpkgs.
  home.packages = lib.optionals pkgs.stdenv.hostPlatform.isLinux [
    pkgs.wezterm
  ];

  xdg.configFile."wezterm/wezterm.lua".source = ./wezterm.lua;
}
