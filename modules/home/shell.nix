{ lib, pkgs, ... }:
{
  home = {
    packages = with pkgs; [
      fnm
      zsh-completions
    ];

    sessionPath = [
      "$HOME/.local/bin"
      "$HOME/.krew/bin"
    ];
  };

  programs.zsh = {
    enable = true;
    enableCompletion = true;
    completionInit = ''
      autoload -Uz compinit
      _zcompdump="''${ZDOTDIR:-$HOME}/.zcompdump"
      _zcompdump_fresh=($_zcompdump(N.mh-24))
      if (( ''${#_zcompdump_fresh} )) && ! [[ -e /run/current-system/sw && /run/current-system/sw -nt "$_zcompdump" ]]; then
        compinit -C -d "$_zcompdump"
      else
        compinit -d "$_zcompdump"
      fi
      unset _zcompdump _zcompdump_fresh
    '';
    autosuggestion.enable = true;
    syntaxHighlighting.enable = true;
    historySubstringSearch.enable = true;

    history = {
      size = 50000;
      save = 50000;
      ignoreDups = true;
      ignoreSpace = true;
      share = true;
    };

    shellAliases = {
      k = "kubectl";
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

    initContent = lib.mkMerge [
      # Opt-in startup profiler: run `ZSH_PROFILE=1 zsh -i -c exit`
      (lib.mkOrder 100 ''
        [[ -n "''${ZSH_PROFILE:-}" ]] && zmodload zsh/zprof
      '')

      # Add zsh-completions to fpath before compinit (570)
      (lib.mkOrder 550 ''
        fpath=(${pkgs.zsh-completions}/share/zsh/site-functions $fpath)
      '')

      # Load fzf-tab after compinit (570) and before autosuggestions (700) / syntax-highlighting (1200)
      (lib.mkOrder 600 ''
        source ${pkgs.zsh-fzf-tab}/share/fzf-tab/fzf-tab.plugin.zsh

        zstyle ':completion:*' menu no
        zstyle ':completion:*:descriptions' format '[%d]'
        zstyle ':completion:*:git-checkout:*' sort false
        zstyle ':fzf-tab:*' use-fzf-default-opts yes

        # Live previews: directories, files, kill PIDs, and git branches/commits
        zstyle ':fzf-tab:complete:cd:*' fzf-preview 'eza -1 --color=always --icons=always "$realpath"'
        zstyle ':fzf-tab:complete:__zoxide_z:*' fzf-preview 'eza -1 --color=always --icons=always "$realpath"'
        zstyle ':fzf-tab:complete:*:*' fzf-preview 'if [[ -d "$realpath" ]]; then eza -1 --color=always --icons=always "$realpath"; elif [[ -f "$realpath" ]]; then bat --color=always --style=numbers --line-range=:200 "$realpath"; fi'
        zstyle ':fzf-tab:complete:(kill|ps):argument-rest' fzf-preview 'ps -p "$word" -o pid,user,%cpu,%mem,command'
        zstyle ':fzf-tab:complete:(kill|ps):argument-rest' fzf-flags --preview-window=down:3:wrap
        zstyle ':fzf-tab:complete:git-(checkout|switch):*' fzf-preview \
          'case "$group" in
            "modified file") git diff --color=always -- "$word" ;;
            "recent commit object name") git show --color=always "$word" ;;
            *) git log --color=always --oneline -n 20 "$word" 2>/dev/null || true ;;
           esac'
      '')

      (lib.mkOrder 1000 ''
        eval "$(fnm env --use-on-cd --shell zsh)"
      '')

      (lib.mkOrder 1500 ''
        [[ -n "''${ZSH_PROFILE:-}" ]] && zprof
      '')
    ];
  };

  programs.starship = {
    enable = true;
    enableZshIntegration = true;
    presets = [ "nerd-font-symbols" ];
    settings = {
      kubernetes.disabled = false;
    };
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
