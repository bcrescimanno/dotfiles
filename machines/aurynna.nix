# machines/aurynna.nix — Heather's desktop (NixOS + Plasma), where Brian has an
# account for administration. Consumed by homelab-nix's hosts/aurynna.nix
# through the home-manager NixOS module, like terra.
#
# Deliberately just common: the desktop is laid out for Heather by homelab-nix
# (macOS-style Plasma), and Brian works here over SSH, not at the desk.
{ ... }:
{
  imports = [
    ../home/common.nix
  ];

  dotfiles.configName = "brian@aurynna";

  home.username = "brian";
  home.homeDirectory = "/home/brian";
}
