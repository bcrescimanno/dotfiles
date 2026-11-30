# home/remote-session.nix — work on another machine's tmux from this one.
#
# For each host in `dotfiles.remoteHosts`:
#
# 1. `remote [host] [session]` (and a launcher entry) attaches to the host's
#    tmux. Run inside the local tmux it opens a separate Ghostty window, so
#    the two never nest: Ghostty's initial-command is the local tmux, and `-e`
#    replaces it. After a dropped connection (suspend, roaming) it reconnects
#    until it succeeds; Ctrl-C stops it. A failed first connection just exits.
#
# 2. ssh to the host forwards this machine's Bitwarden agent, so commits and
#    ssh made over there are approved here. home/ssh-agent.nix on the far side
#    finds it. While connected, anything running as you on that host can ask
#    this agent to sign (subject to Bitwarden's prompt) — list only machines
#    you trust as much as this one, never `*`.
#
# Multiplexing is off for these hosts: a ControlPersist master would keep
# forwarding the agent for 30 minutes after the window closed.

{ config, pkgs, lib, ... }:

let
  hosts = config.dotfiles.remoteHosts;

  remote = pkgs.writeShellScriptBin "remote" ''
    case "''${1:-}" in -h|--help) echo "usage: remote [host] [tmux session]"; exit 0 ;; esac
    host=''${1:-${lib.head hosts}}
    session=''${2:-main}

    if [ -n "''${TMUX:-}" ]; then
      # Not the running Ghostty: a new window there could start its own tmux.
      unset TMUX TMUX_PANE
      exec ${pkgs.util-linux}/bin/setsid -f ghostty --gtk-single-instance=false \
        -e "$0" "$host" "$session" >/dev/null 2>&1 </dev/null
    fi

    trap 'exit 130' INT
    # A login shell, so tmux is the home-manager one whose server is running.
    # That tmux has Nix's ncurses, which does not search the distro's terminfo:
    # on Arch it needs the path to know xterm-ghostty, or it exits at once. The
    # empty first entry keeps the built-in search path.
    far='export TERMINFO_DIRS=$TERMINFO_DIRS:/usr/share/terminfo; exec tmux -u new-session -A -s "$1"'

    connected=
    while :; do
      start=$SECONDS
      ssh -t "$host" "exec zsh -lc $(printf %q "$far") remote $(printf %q "$session")"
      rc=$?
      [ "$rc" -ne 0 ] || exit 0
      if [ $((SECONDS - start)) -ge 90 ]; then connected=1; fi
      # The far tmux client died without restoring the screen or mouse mode.
      printf '\e[?1000l\e[?1002l\e[?1003l\e[?1006l\e[?2004l\e[?1049l\e[?25h'
      if [ "$rc" -ne 255 ] || [ -z "$connected" ]; then
        # Keep a window opened by the launcher up long enough to read the error.
        read -rp "Session on $host failed (exit $rc). Press Enter to close. " _ || true
        exit "$rc"
      fi
      echo "Connection to $host lost; reconnecting (Ctrl-C to stop)."
      sleep 3
    done
  '';
in

{
  options.dotfiles.remoteHosts = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [ ];
    description = "Trusted machines whose tmux sessions are used from here, with this machine's SSH agent forwarded to them.";
  };

  config = lib.mkIf (hosts != [ ]) {
    assertions = [{
      assertion = config.dotfiles.sshAgent == "bitwarden";
      message = "dotfiles.remoteHosts forwards the Bitwarden agent, so it needs dotfiles.sshAgent = \"bitwarden\".";
    }];

    home.packages = [ remote ];

    programs.ssh.settings = lib.genAttrs hosts (host: {
      header = "Host ${host} ${host}.home.theshire.io";
      # Explicit, so it is always this machine's own agent and never one that
      # was forwarded here.
      ForwardAgent = "~/.bitwarden-ssh-agent.sock";
      ControlMaster = "no";
      ControlPath = "none";
      # Notice a dead connection in ~45s rather than when TCP gives up.
      ServerAliveInterval = 15;
      ServerAliveCountMax = 3;
    });

    xdg.desktopEntries = lib.listToAttrs (map (host: lib.nameValuePair "remote-${host}" {
      name = "${host} (remote tmux)";
      exec = "ghostty --gtk-single-instance=false -e ${remote}/bin/remote ${host}";
      icon = "com.mitchellh.ghostty";
      categories = [ "System" "TerminalEmulator" ];
    }) hosts);
  };
}
