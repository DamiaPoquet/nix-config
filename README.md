# nix-config

Declarative macOS workstation (and NixOS-ready) configuration managed with **upstream Nix**, **`nix-darwin`**, **Home Manager**, and **`nix-homebrew`**.

## One-Liner Bootstrap (Fresh or Existing Apple Silicon Mac)

```bash
curl -sSfL https://raw.githubusercontent.com/DamiaPoquet/nix-config/main/init | zsh
```

Pass an explicit host name or target directory if needed:

```bash
curl -sSfL https://raw.githubusercontent.com/DamiaPoquet/nix-config/main/init | zsh -s -- macbook
curl -sSfL https://raw.githubusercontent.com/DamiaPoquet/nix-config/main/init | zsh -s -- --dir ~/src/nix-config macbook
```

### What `init` Does
1. Checks macOS prerequisites (Rosetta 2 on Apple Silicon, Xcode Command Line Tools).
2. Installs **upstream multi-user Nix** (`https://nixos.org/nix/install --daemon`) if missing and loads `nix-daemon.sh` in-process.
3. Clones `DamiaPoquet/nix-config` into `~/.config/nix-config` (using an ephemeral Nix `git` if needed).
4. Backs up unmanaged `/etc/{nix/nix.conf,bashrc,zshrc,zprofile}` files to `*.before-nix-darwin` on first run and symlinks `/etc/nix-darwin/flake.nix` to your checkout.
5. Builds `.#darwinConfigurations.<host>.system` unprivileged, sets `/nix/var/nix/profiles/system`, and activates `nix-darwin`, `nix-homebrew` (pinned taps + casks), and Home Manager.

## Daily Workflow

Because `/etc/nix-darwin/flake.nix` symlinks to `~/.config/nix-config/flake.nix`, you can rebuild from anywhere:

| Task | Command |
| :--- | :--- |
| Rebuild & activate macOS system + Home Manager + Homebrew | `sudo darwin-rebuild switch` (alias: `drs`) |
| Dry-run build without activating | `darwin-rebuild build` (alias: `drb`) |
| Update `nixpkgs`, `nix-darwin`, Home Manager & Homebrew taps | `nix flake update --flake ~/.config/nix-config` (alias: `flakeup`) |
| Format Nix files | `nix fmt` |

## Repository Structure

```text
.
├── .github/workflows/ci.yml        # Apple Silicon macOS CI build verification
├── flake.nix                       # Flake inputs & system constructors
├── init                            # Pipe-safe bootstrap & redeploy script
├── modules/
│   ├── darwin/                     # Shared nix-darwin system, macOS defaults & nix-homebrew
│   ├── home/                       # Cross-platform Home Manager (zsh, starship, git, direnv, wezterm, devops)
│   └── nixos/                      # Shared NixOS base stub for future Linux hosts
└── systems/
    └── darwin/
        └── macbook/                # Host-specific overrides for "macbook"
```

## Adding a Second Mac

1. Create `systems/darwin/<new-hostname>/default.nix`.
2. Register it in `flake.nix` under `darwinConfigurations`:
   ```nix
   <new-hostname> = mkDarwinSystem { hostname = "<new-hostname>"; };
   ```
3. Commit/push and run the one-liner on the new Mac.

## Custom Short URL (Optional)

If you want a shorter URL like `https://damiapoquet.es/init`, serve a redirect (or copy of `./init`) from your `damiapoquet.es` site pointing to `https://raw.githubusercontent.com/DamiaPoquet/nix-config/main/init`.
