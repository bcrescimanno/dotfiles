# home/terminal.nix — terminal emulator configuration.
#
# Cross-platform: imported by all machines with a graphical environment.
# Handles the Ghostty, Halloy and Vesktop configs.

{ config, pkgs, lib, ... }:

let
  # Generate platform-specific ghostty config
  # Linux: JetBrainsMono Nerd Font Mono, size 13
  # macOS: JetBrainsMono Nerd Font Regular, size 14
  isDarwin = pkgs.stdenv.hostPlatform.isDarwin;
  fontFamily = if isDarwin then "JetBrainsMono Nerd Font Regular" else "JetBrainsMono Nerd Font Mono";
  fontSize = if isDarwin then "16" else "13";
  ghosttyConfig = ''
    font-size = ${fontSize}
    font-family = ${fontFamily}

    background-opacity = 0.95
    background-blur = true

    theme = Dracula

    window-padding-x = 10
    window-padding-y = 10

    window-height = 40
    window-width = 90

    confirm-close-surface = false

    initial-command = ${pkgs.tmux}/bin/tmux new-session -A -s main
  '';

  # Runs on every attach, with the client's pid. See the tmux block below.
  tmuxDesktopEnv = pkgs.writeShellScript "tmux-desktop-env" ''
    env=$(tr '\0' '\n' <"/proc/$1/environ" 2>/dev/null) || exit 0
    value() { printf '%s\n' "$env" | sed -n "s/^$1=//p" | head -n 1; }

    # Over ssh, or from a text console: nothing here belongs in a pane.
    [ -z "$(value SSH_CONNECTION)" ] || exit 0
    [ -n "$(value WAYLAND_DISPLAY)$(value DISPLAY)" ] || exit 0

    for var in WAYLAND_DISPLAY DISPLAY XAUTHORITY HYPRLAND_INSTANCE_SIGNATURE \
        XDG_CURRENT_DESKTOP XDG_SESSION_DESKTOP XDG_SESSION_TYPE \
        DBUS_SESSION_BUS_ADDRESS SSH_AUTH_SOCK SSH_CONNECTION SSH_CLIENT SSH_TTY; do
      val=$(value "$var")
      if [ -n "$val" ]; then ${pkgs.tmux}/bin/tmux set-environment -g "$var" "$val"
      else ${pkgs.tmux}/bin/tmux set-environment -gu "$var"; fi
    done
  '';
in
{
  home.file.".config/ghostty/config" = {
    text = ghosttyConfig;
  };

  # By default tmux copies DISPLAY, WAYLAND_DISPLAY, SSH_* and others from
  # whichever client attached last, and drops the ones it lacks. A `remote`
  # attach to the desktop's session (remote-session.nix) therefore left every
  # new pane without a Wayland display (wl-copy fails) and holding a forwarded
  # agent's dead socket, until the next local attach. Take them from local
  # desktop clients only, into the global environment so every session sees
  # them; this also follows a new login's socket names. macOS has no /proc and
  # keeps the default.
  programs.tmux.extraConfig = lib.mkIf (!isDarwin) ''
    set -g update-environment ""
    set-hook -g client-attached 'run-shell -b "${tmuxDesktopEnv} #{client_pid}"'
  '';

  home.file.".config/halloy/config.toml" = {
    source = ../.config/halloy/config.toml;
  };

  home.file.".config/vesktop/settings.json" = {
    source = ../.config/vesktop/settings.json;
  };
}
