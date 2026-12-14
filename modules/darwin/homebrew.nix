{
  config,
  inputs,
  user,
  ...
}:
{
  # Install and pin Homebrew itself + taps via nix-homebrew.
  nix-homebrew = {
    enable = true;
    enableRosetta = true;
    user = user.username;
    autoMigrate = true;

    taps = {
      "homebrew/homebrew-core" = inputs.homebrew-core;
      "homebrew/homebrew-cask" = inputs.homebrew-cask;
    };

    # Fully declarative taps: run `nix flake update` to update Homebrew taps.
    mutableTaps = false;
  };

  # Declarative formulae, casks, and Mac App Store apps managed by nix-darwin.
  homebrew = {
    enable = true;

    # Keep nix-darwin taps aligned with nix-homebrew pinned taps.
    taps = builtins.attrNames config.nix-homebrew.taps;

    onActivation = {
      # Taps are immutable Nix store paths; updates happen via `nix flake update`.
      autoUpdate = false;
      upgrade = true;
      # Strictly declarative: removes any Homebrew package/cask not listed here.
      cleanup = "zap";
    };

    brews = [
      "pi-coding-agent"
    ];

    casks = [
      "1password-cli"
      "antigravity"
      "antigravity-cli"
      "aws-vault"
      "betterdisplay"
      "codex"
      "librewolf"
      "paseo"
      "raycast"
      "tailscale-app"
      "visual-studio-code"
      "wezterm"
    ];

    masApps = { };
  };
}
