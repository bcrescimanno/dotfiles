# machines/liquidark-nixos.nix — liquidark on NixOS + Plasma, consumed by
# homelab-nix's hosts/liquidark.nix. machines/liquidark.nix is the Arch install
# it is being tried against; it goes when that does.
{ config, pkgs, ... }:
{
  imports = [
    ../home/common.nix
    ../home/terminal.nix
    ../home/firefox.nix
    ../home/red-tools.nix
    ../home/xdg.nix
    ../home/qsynth.nix
  ];

  dotfiles.configName = "brian@liquidark-nixos";
  dotfiles.sshAgent = "bitwarden";

  home.username = "brian";
  home.homeDirectory = "/home/brian";

  home.packages = with pkgs; [
    ghostty
    qsynth
    rmpc
    vesktop
    yazi
  ];

  # The music share on erebor (NFS, mounted by the system). force replaces an
  # existing link, but never a real directory.
  home.file."Music" = {
    source = config.lib.file.mkOutOfStoreSymlink "/mnt/erebor/media/music";
    force = true;
  };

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

  home.file.".config/rmpc/config.ron".source = ../.config/rmpc/config.ron;

  # A mono "SM7B" source carved out of the Scarlett's 18-channel capture.
  home.file.".config/pipewire/pipewire.conf.d/scarlett-mic.conf".source =
    ../.config/pipewire/pipewire.conf.d/scarlett-mic.conf;
}
