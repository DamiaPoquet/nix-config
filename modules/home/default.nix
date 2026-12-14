{
  lib,
  pkgs,
  user,
  ...
}:
{
  imports = [
    ./devops.nix
    ./git.nix
    ./shell.nix
    ./wezterm.nix
  ];

  home = {
    username = user.username;
    homeDirectory = lib.mkDefault (
      if pkgs.stdenv.hostPlatform.isDarwin then "/Users/${user.username}" else "/home/${user.username}"
    );
    stateVersion = "26.11";

    sessionVariables = {
      EDITOR = "nvim";
      VISUAL = "nvim";
    };

    packages = with pkgs; [
      btop
      curl
      fd
      gnupg
      go
      jq
      neovim
      pnpm
      ripgrep
      tree
      unzip
      uv
      wget
      yq-go
    ];
  };

  xdg.enable = true;

  programs.home-manager.enable = true;
}
