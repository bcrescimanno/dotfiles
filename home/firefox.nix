# home/firefox.nix — Firefox, kept the same on liquidark and celes.
#
# Firefox Sync already carries add-ons, bookmarks and most preferences. This
# adds what it leaves out, the toolbar layout: .config/firefox/user.js opts it
# in, and the layout itself then travels through Sync in both directions.
# Tridactyl's rc and theme come from common.nix; it needs a native messenger to
# read them (liquidark: installed by hand in ~/.local/share/tridactyl; celes:
# programs.firefox.nativeMessagingHosts in homelab-nix).
#
# - Firefox reads a layout only at startup, so a synced change appears at the
#   next restart. If the layout is also changed on the other machine before that
#   restart, the last write wins.
# - sidebar.verticalTabs is left out on purpose: flipping it moves widgets
#   between areas live, and Sync would race that with the layout itself.
#   browser.tabs.inTitlebar too: the right value depends on the window manager.
# - user.js is copied, not linked: the profile's name is random and Firefox
#   creates it, so home.file cannot name it. A user.js without the marker line
#   is left alone. A new profile gets it at the next activation.
{ lib, ... }:

{
  home.activation.firefoxUserJs = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    for prefs in "$HOME"/.mozilla/firefox/*/prefs.js "$HOME"/.config/mozilla/firefox/*/prefs.js; do
      [ -e "$prefs" ] || continue
      userjs="$(dirname "$prefs")/user.js"
      if [ -e "$userjs" ] && ! grep -q 'Managed by dotfiles' "$userjs"; then
        warnEcho "firefox: $userjs is not managed by dotfiles, leaving it alone"
        continue
      fi
      run install -m 644 ${../.config/firefox/user.js} "$userjs"
    done
  '';
}
