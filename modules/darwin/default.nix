{
  pkgs,
  self,
  system,
  user,
  ...
}:
{
  imports = [
    ./defaults.nix
    ./homebrew.nix
  ];

  nixpkgs = {
    hostPlatform = system;
    config.allowUnfree = true;
  };

  # Upstream Nix daemon is managed automatically by nix-darwin when nix.enable = true (default).
  nix = {
    settings = {
      experimental-features = [
        "nix-command"
        "flakes"
      ];
      trusted-users = [
        "root"
        user.username
      ];
    };

    gc = {
      automatic = true;
      options = "--delete-older-than 14d";
    };

    optimise.automatic = true;
  };

  system = {
    primaryUser = user.username;
    configurationRevision = self.rev or self.dirtyRev or null;
    stateVersion = 6;
  };

  users.users.${user.username} = {
    name = user.username;
    home = "/Users/${user.username}";
    shell = pkgs.zsh;
  };

  programs.zsh = {
    enable = true;
    # Home Manager runs cached compinit once after extending fpath (avoid double compinit).
    enableGlobalCompInit = false;
  };

  # Enable Touch ID for sudo (including inside tmux/screen via pam_reattach).
  security.pam.services.sudo_local = {
    touchIdAuth = true;
    reattach = true;
  };

  # Minimal system-level packages; user CLI tools live in modules/home.
  environment.systemPackages = with pkgs; [
    git
    vim
  ];
}
