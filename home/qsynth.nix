# home/qsynth.nix — starts and stops Qsynth around EverQuest.
#
# Lutris runs these by path (everquest-legends: prelaunch_command and
# postexit_command), so they stay where they were written by hand.
#
# Qsynth itself comes from pacman on Arch; a NixOS machine adds pkgs.qsynth.
# Nix's build runs as .qsynth-wrapped, so the stop script looks for both names.
{ pkgs, ... }:

{
  home.file.".local/share/lutris/scripts/qsynth-start.sh" = {
    force = true;
    source = pkgs.writeShellScript "qsynth-start.sh" ''
      qsynth &
    '';
  };

  home.file.".local/share/lutris/scripts/qsynth-stop.sh" = {
    force = true;
    source = pkgs.writeShellScript "qsynth-stop.sh" ''
      name='qsynth|\.qsynth-wrapped'

      # SIGTERM first so fluidsynth closes its audio device cleanly. A SIGKILL
      # here leaves the PCM open and wedges the card for everything else.
      ${pkgs.procps}/bin/pkill -x "$name" || exit 0

      for _ in {1..20}; do
        ${pkgs.procps}/bin/pgrep -x "$name" >/dev/null || exit 0
        ${pkgs.coreutils}/bin/sleep 0.25
      done

      ${pkgs.procps}/bin/pkill -9 -x "$name"
    '';
  };
}
