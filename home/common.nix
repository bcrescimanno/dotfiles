# home/common.nix — shared configuration for all machines.
#
# This module is imported by every machine configuration. It defines
# everything that should be consistent everywhere: zsh, neovim, tmux,
# fzf, oh-my-posh, and shared packages.

{ config, pkgs, lib, ... }:

{
  # The `hms` command. Each machine sets dotfiles.configName to say which
  # homeConfigurations entry it is.
  imports = [ ./hms.nix ./ssh-agent.nix ./remote-session.nix ];

  # ---------------------------------------------------------------------------
  # Home-manager basics
  # ---------------------------------------------------------------------------

  # home.username and home.homeDirectory are set in each machine file
  # since the path differs between Linux (/home/brian) and macOS (/Users/brian).

  # This is the home-manager equivalent of system.stateVersion — set it
  # once at install time and never change it.
  home.stateVersion = "25.11";

  # nixpkgs-unstable always reports a version ahead of the latest HM release,
  # so the version-match check is a false alarm for this setup.
  home.enableNixpkgsReleaseCheck = false;

  # Let home-manager manage itself.
  programs.home-manager.enable = true;

  # Suppress the news/changelog notification on every switch.
  news.display = "silent";

  # ---------------------------------------------------------------------------
  # Packages available in your user environment
  # ---------------------------------------------------------------------------

  home.packages = with pkgs; [
    # Shell tools
    ripgrep       # fast grep, used by neovim telescope
    fd            # fast find, used by neovim telescope
    jq            # JSON processing

    # Neovim dependencies
    tree-sitter   # CLI required by nvim-treesitter to compile grammars at runtime

    # Nix tools
    nvd           # diff two store closures to see package version changes
  ];

  # ---------------------------------------------------------------------------
  # Zsh
  # ---------------------------------------------------------------------------
  #
  # Home-manager's programs.zsh generates a ~/.zshrc from these declarations.
  # It replaces zinit entirely — plugins are installed as Nix packages and
  # sourced automatically. No git cloning on first run, no bootstrap step.

  programs.zsh = {
    enable = true;

    # Replaces `bindkey -v` — sets vi keybindings
    defaultKeymap = "viins";

    # Skip insecure directory check — Nix store paths trigger it spuriously
    completionInit = "autoload -U compinit && compinit -u";

    # Replaces the HIST* variables and setopt lines
    history = {
      size = 2000;
      save = 2000;
      ignoreDups = true;
      ignoreAllDups = true;
      ignoreSpace = true;
      share = true;
    };

    # Plugin load order matters:
    #   compinit → fzf-tab → zsh-autosuggestions → zsh-syntax-highlighting
    # fzf-tab must come before autosuggestions/syntax-highlighting because those
    # wrap zsh widgets and would prevent fzf-tab from intercepting completion.
    # Using the plugins list (sourced after compinit) instead of the dedicated
    # autosuggestion/syntaxHighlighting options (which are sourced too early).
    plugins = [
      {
        name = "zsh-completions";
        src = pkgs.zsh-completions;
      }
      {
        name = "fzf-tab";
        src = "${pkgs.zsh-fzf-tab}/share/fzf-tab";
      }
      {
        name = "zsh-autosuggestions";
        src = "${pkgs.zsh-autosuggestions}/share/zsh-autosuggestions";
      }
      {
        name = "git";
        src = "${pkgs.oh-my-zsh}/share/oh-my-zsh/plugins/git";
      }
      {
        name = "sudo";
        src = "${pkgs.oh-my-zsh}/share/oh-my-zsh/plugins/sudo";
      }
      {
        name = "zsh-syntax-highlighting";
        src = "${pkgs.zsh-syntax-highlighting}/share/zsh-syntax-highlighting";
        file = "zsh-syntax-highlighting.zsh";
      }
    ];

    # Keybindings — replaces the bindkey lines
    initContent = lib.mkMerge [ ''
      # Reduce ESC timeout from 400ms to 10ms so command mode feels instant
      KEYTIMEOUT=1

      bindkey -M viins '^p' history-search-backward
      bindkey -M viins '^n' history-search-forward
      bindkey -M viins '^f' autosuggest-accept

      # Completion styling — replaces the zstyle lines
      zstyle ':completion:*' list-colors "''${(s.:.)LS_COLORS}"
      zstyle ':completion:*' menu no
      zstyle ':fzf-tab:complete:cd:*' fzf-preview 'ls --color $realpath'

      # Enter a nix devshell by type (ruby, cpp, rust, default)
      devshell() {
        local type="''${1:-default}"
        nix develop ~/code/dotfiles#"$type"
      }
      # Tab completion for devshell
      _devshell_completions() {
        local -a shells
        shells=(ruby cpp rust default)
        _describe 'devshell type' shells
      }
      compdef _devshell_completions devshell

      # Add homelab-nix scripts to PATH if the repo is present locally.
      # The deploy script there wraps deploy-rs with the correct arguments.
      # This is a no-op on machines that don't have the repo (Pis, mac).
      [[ -d ~/code/homelab-nix/scripts ]] && path=("$HOME/code/homelab-nix/scripts" $path)
    ''
    # Oh My Posh calls this before every prompt; its init defines a no-op, so
    # this has to come after it. It replaces oh-my-posh's own SSHSession, which
    # goes by SSH_CONNECTION. In tmux that says who attached before the shell
    # started: after one `remote` from another machine every new pane claimed to
    # be remote, long after the connection was gone. So ask who is here now —
    # the most recently active client — and fall back to the variable outside
    # tmux, with nobody attached, or without /proc (macOS).
    (lib.mkAfter ''
      set_poshcontext() {
        local remote="''${SSH_CONNECTION:-}" pid environ
        if [[ -n "''${TMUX:-}" ]]; then
          pid="$(tmux display-message -p '#{client_pid}' 2>/dev/null)"
          if [[ -n "$pid" && -r "/proc/$pid/environ" ]] &&
              environ="$(cat "/proc/$pid/environ" 2>/dev/null | tr '\0' '\n')" &&
              [[ -n "$environ" ]]; then
            remote=
            [[ $'\n'"$environ" == *$'\n'SSH_CONNECTION=* ]] && remote=1
          fi
        fi
        if [[ -n "$remote" ]]; then export PROMPT_REMOTE=1; else unset PROMPT_REMOTE; fi
      }
    '') ];

    # Replaces the alias lines
    shellAliases = {
      grep = "grep --color=auto";
      vim = "nvim";
      ls = "ls --color=auto";
    };
  };

  # ---------------------------------------------------------------------------
  # Oh My Posh
  # ---------------------------------------------------------------------------

  programs.oh-my-posh = {
    enable = true;
    # Override with your actual omp.toml. home-manager will place the file
    # and pass its path to oh-my-posh automatically.
    settings = builtins.fromTOML (builtins.readFile ../.config/omp.toml);
  };

  # ---------------------------------------------------------------------------
  # Fzf
  # ---------------------------------------------------------------------------
  #
  # Replaces `eval "$(fzf --zsh)"` — home-manager generates the shell
  # integration automatically.

  programs.fzf = {
    enable = true;
    enableZshIntegration = true;
  };

  # ---------------------------------------------------------------------------
  # Neovim
  # ---------------------------------------------------------------------------
  #
  # We install neovim via Nix but let lazy.nvim manage all plugins exactly
  # as it does today. Your kickstart.nvim config is symlinked from a local
  # clone of your repo rather than copied into the Nix store — this means
  # you can edit your neovim config and see changes immediately without
  # running `home-manager switch`.
  #
  # HOW mkOutOfStoreSymlink WORKS:
  # Normally home.file copies files into /nix/store (immutable, read-only).
  # mkOutOfStoreSymlink instead creates a symlink pointing at a live path
  # on your filesystem. Edits to that path take effect immediately.
  # The tradeoff is that the path must exist on the machine — if you point
  # it at a repo that isn't cloned yet, neovim won't have a config.
  #
  # SETUP REQUIRED ON EACH MACHINE:
  # Clone your kickstart.nvim repo to ~/code/kickstart.nvim before running
  # home-manager switch:
  #   git clone https://github.com/bcrescimanno/kickstart.nvim ~/code/kickstart.nvim

  programs.neovim = {
    enable = true;
    defaultEditor = true;
    vimAlias = true;
    viAlias = true;
    withRuby = false;
    withPython3 = false;
    # Suppress auto-generated init.lua. New HM renamed extraLuaConfig → initLua
    # via mkRenamedOptionModule; the rename + types.lines interaction produces
    # initLua = "\n" (two empty-string definitions merged), which triggers
    # xdg.configFile."nvim/init.lua" generation. That conflicts with the
    # home.file.".config/nvim" mkOutOfStoreSymlink below (the builder follows
    # the symlink outside the nix store → "outside $HOME" error).
    initLua = lib.mkForce "";
  };

  home.file.".config/nvim" = {
    source = config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/code/kickstart.nvim";
  };

  # ---------------------------------------------------------------------------
  # Tmux
  # ---------------------------------------------------------------------------

  programs.tmux = {
    enable = true;
    # Keep the socket in /tmp. secureSocket puts it under $XDG_RUNTIME_DIR,
    # which systemd wipes on logout, and Ghostty's initial-command starts tmux
    # without sourcing hm-session-vars.sh so its server lands in /tmp regardless
    # -- leaving ssh sessions unable to find it.
    secureSocket = false;
    terminal = "tmux-256color";
    historyLimit = 10000;
    keyMode = "vi";
    mouse = true;
    prefix = "C-Space";
    baseIndex = 1;
    plugins = with pkgs.tmuxPlugins; [
      sensible
        vim-tmux-navigator
        {
          plugin = dracula;
          extraConfig = ''
            set -g @dracula-plugins "weather time"
            set -g @dracula-refresh-rate 5
            set -g @dracula-show-empty-plugins false
            set -g @dracula-show-location false
            set -g @dracula-weather-hide-errors true
            set -g @dracula-fixed-location "San Jose"
            set -g @dracula-time-format "%l:%M %P"
            set -g @dracula-show-powerline true
            set -g @dracula-show-edge-icons false
            '';
        }
    ];
    extraConfig = ''
      bind C-Space send-prefix
      # Vim style pane selection
      bind h select-pane -L
      bind j select-pane -D
      bind k select-pane -U
      bind l select-pane -R
      bind s split-window -v -c "#{pane_current_path}"
      bind v split-window -h -c "#{pane_current_path}"
      bind r source-file ~/.config/tmux/tmux.conf \; display-message "Tmux config reloaded"
      set -g pane-base-index 1
      set-window-option -g pane-base-index 1
      set-option -g renumber-windows on
      '';
  };

  # ---------------------------------------------------------------------------
  # Btop
  # ---------------------------------------------------------------------------

  programs.btop = {
    enable = true;
    settings = {
      # Dracula theme — resolves to the Nix store path of the btop package
      color_theme = "${pkgs.btop}/share/btop/themes/dracula.theme";
      # Transparent background
      theme_background = false;
      # Custom box layout presets (cycle with 1/2/3 keys)
      presets = "cpu:1:default,proc:0:default cpu:0:default,mem:0:default,net:0:default cpu:0:block,net:0:tty";
      terminal_sync = true;
      proc_sorting = "memory";
      proc_per_core = true;
      use_fstab = true;
      # Must be false — home-manager generates a read-only Nix store symlink
      # and btop cannot write back to it.
      save_config_on_exit = false;
    };
  };

  # ---------------------------------------------------------------------------
  # direnv
  # ---------------------------------------------------------------------------

  programs.direnv = {
    enable = true;
    nix-direnv.enable = true;
  };

  # ---------------------------------------------------------------------------
  # Tridactyl (Firefox vim keybindings)
  # ---------------------------------------------------------------------------

  home.file.".config/tridactyl/tridactylrc" = {
    source = ../.config/tridactyl/tridactylrc;
  };
  home.file.".config/tridactyl/themes/dracula_custom.css".source =
    ../.config/tridactyl/themes/dracula_custom.css;

  # ---------------------------------------------------------------------------
  # Bin scripts
  # ---------------------------------------------------------------------------

  home.file.".config/bin" = {
    source = ../.config/bin;
    recursive = true;
  };

  # Ensure ~/.config/bin is in PATH — replaces the PATH block in .zshrc
  home.sessionPath = [ "${config.home.homeDirectory}/.config/bin" ];

  home.file.".config/git/hooks/pre-commit" = {
    executable = true;
    text = ''
      #!/bin/sh
      if git rev-parse --show-toplevel 2>/dev/null | xargs -I{} test -f {}/flake.nix; then
        echo "Checking flake..."
        nix flake check --no-build
        if [ $? -ne 0 ]; then
          echo "Flake check failed, aborting commit"
          exit 1
        fi
      fi
    '';
  };

  programs.git = {
    settings = {
      core.hooksPath = "~/.config/git/hooks";
      core.excludesFile = "~/.config/git/ignore";
    };
  };

  home.file.".config/git/ignore".text = ''
    .envrc
    .direnv
  '';

  # ---------------------------------------------------------------------------
  # SSH
  # ---------------------------------------------------------------------------
  #
  # Connection multiplexing (ControlMaster) reuses an existing authenticated
  # connection for subsequent SSH sessions to the same host. This means tools
  # like Claude Code that make multiple git operations only trigger one
  # password-manager confirmation prompt per session instead of one per
  # operation. IdentityAgent is set in ./ssh-agent.nix.

  programs.ssh = {
    enable = true;
    enableDefaultConfig = false;
    settings."*" = {
      ControlMaster = "auto";
      ControlPath = "~/.ssh/sockets/%r@%h:%p";
      ControlPersist = "30m";
    };
  };

  home.activation.createSshSocketsDir = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    mkdir -p ${config.home.homeDirectory}/.ssh/sockets
    chmod 700 ${config.home.homeDirectory}/.ssh/sockets
  '';
}
