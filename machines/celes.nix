# machines/celes.nix — celes (ASUS Zephyrus G14 laptop) on NixOS with
# Plasma 6. Consumed by homelab-nix's hosts/celes.nix through the home-manager
# NixOS module, like terra. (Until 2026-11-24 this was celes-nixos.nix, beside
# the Arch profile it replaced; that one is in git history.)
#
# No wayland.nix: the desktop is Plasma, configured by its own defaults, so
# Hyprland, Quickshell, uwsm and the hypridle battery/AC split do not apply —
# Plasma's power settings own idle and per-source brightness now. No arch.nix.
# terminal.nix stays for the Ghostty/Vesktop configs; on NixOS the
# apps themselves come from home.packages below (on Arch, pacman installed
# them). The JetBrainsMono Nerd Font Ghostty asks for, and Lutris (it pulls in
# unfree Steam runtime pieces, which only the host allows), are in
# hosts/celes.nix.
{ config, pkgs, lib, ... }:
{
  imports = [
    ../home/common.nix
    ../home/terminal.nix
    ../home/firefox.nix
    ../home/mail.nix
  ];

  dotfiles.configName = "brian@celes";

  # SSH auth + git signing through the Bitwarden desktop agent. The app is a
  # system package in hosts/celes.nix. See home/ssh-agent.nix.
  dotfiles.sshAgent = "bitwarden";

  # `remote`: liquidark's tmux in its own window, approving its commits and
  # ssh with this machine's Bitwarden. See home/remote-session.nix.
  dotfiles.remoteHosts = [ "liquidark" ];

  home.username = "brian";
  home.homeDirectory = "/home/brian";

  home.packages = with pkgs; [
    ghostty
    vesktop
    yazi
    yt-dlp
    rmpc
  ];

  services.mpd = {
    enable = true;
    musicDirectory = "${config.home.homeDirectory}/Music";
    extraConfig = ''
      bind_to_address "/tmp/mpd_socket"

      audio_output {
        type "pipewire"
        name "PipeWire"
      }

    '';
  };

  services.mpdris2.enable = true;

  programs.zsh.initContent = ''
    addliveyt() {
      rmpc clear && yt-dlp -g -f 'bestaudio/best' "$1" | xargs rmpc add && rmpc play
    }
  '';

  home.file.".config/rmpc/config.ron".source = ../.config/rmpc/config.ron;

  # The panel runs at 200%, where the shared 13pt (terminal.nix) is too large.
  # Appended, because Ghostty takes the last font-size. One size serves every
  # screen, so text is smaller on an external at a lower scale. No decoration
  # at all: no titlebar from KWin or from GTK. (Moved from homelab-nix's
  # hosts/celes.nix, which appended to this file from the other repo.)
  home.file.".config/ghostty/config".text = lib.mkAfter ''
    font-size = 11
    window-decoration = none
  '';
}
