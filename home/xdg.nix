# home/xdg.nix — default apps and standard folders (Linux desktops).
#
# force: apps replace these files with their own copy when they register
# themselves, and without it the next hms would stop on the collision. So a
# default app chosen in an app or in System Settings lasts until the next hms;
# to keep it, add it here. Apps that are the only handler for their own links
# (Bitwarden, Claude Code, Wine games) need no entry.
{ ... }:

{
  xdg.mimeApps = {
    enable = true;
    defaultApplications = {
      "x-scheme-handler/http" = "firefox.desktop";
      "x-scheme-handler/https" = "firefox.desktop";
      "text/html" = "firefox.desktop";
      "application/xhtml+xml" = "firefox.desktop";
      "x-scheme-handler/discord" = "vesktop.desktop";
    };
  };
  xdg.configFile."mimeapps.list".force = true;
  xdg.dataFile."applications/mimeapps.list".force = true;

  # ~/Desktop, ~/Documents, ~/Music and so on: the defaults.
  xdg.userDirs = {
    enable = true;
    setSessionVariables = false;
  };
  xdg.configFile."user-dirs.dirs".force = true;
}
