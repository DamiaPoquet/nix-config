{ lib, pkgs, ... }:
{
  programs.zsh = {
    enable = true;
    enableCompletion = true;
    autosuggestion.enable = true;
    syntaxHighlighting.enable = true;

    history = {
      size = 50000;
      save = 50000;
      ignoreDups = true;
      ignoreSpace = true;
      share = true;
    };

    shellAliases = {
      ll = "eza -la --git --icons";
      ls = "eza --icons";
      cat = "bat";
      flakeup = "nix flake update --flake ~/.config/nix-config";
    }
    // lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
      drs = "sudo darwin-rebuild switch";
      drb = "darwin-rebuild build";
    }
    // lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
      nrs = "sudo nixos-rebuild switch --flake ~/.config/nix-config";
    };
  };

  programs.starship = {
    enable = true;
    enableZshIntegration = true;
  };

  programs.direnv = {
    enable = true;
    enableZshIntegration = true;
    nix-direnv.enable = true;
  };

  programs.fzf = {
    enable = true;
    enableZshIntegration = true;
  };

  programs.zoxide = {
    enable = true;
    enableZshIntegration = true;
  };

  programs.eza = {
    enable = true;
    enableZshIntegration = true;
  };

  programs.bat.enable = true;
}
