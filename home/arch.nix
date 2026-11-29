  # The archlinux OMZ plugin provides arch helpers
  # and pacman aliases that aren't relevant on non-arch systems
  { pkgs, ... }:

  {
    programs.zsh.plugins = [
      {
        name = "archlinux";
        src = "${pkgs.oh-my-zsh}/share/oh-my-zsh/plugins/archlinux";
      }
    ];

    # Arch's nix package ships /etc/nix/nix.conf with `max-jobs = 1`, which
    # serialises every build (terra's first closure spent most of its time
    # waiting on one Rust link at a time). The user config overrides the system
    # file, and brian is a trusted-user there, so the daemon honours it.
    # Written raw rather than via `nix.settings`, which would require HM to
    # own `nix.package` on a system whose nix comes from pacman.
    #
    # Bounded, not `auto`: `auto` with the default `cores = 0` lets 16 jobs
    # each use every core — up to 256 compiler threads on liquidark. Thirty
    # minutes after that went live (2026-10-09), terra's closure build hard-froze
    # the machine with kernel `Bad page state` errors in cc1plus and nix-daemon.
    # memtest86+ confirmed it (2026-10-10): the EXPO I memory profile fails
    # within one pass and hard-locks; JEDEC passes. EXPO is now off in the
    # BIOS, and that was the fix — not this cap. 4 × 4 stays because it keeps
    # total build threads near nproc. If liquidark crashes under a build,
    # check first whether EXPO is back on.
    # min-free/max-free: the weekly nix.gc below can't absorb a bad week. On
    # 2026-11-28, five days after its last run, 59 GiB of fresh build garbage had
    # filled / and builds died with ENOSPC. Below 20 GiB free the daemon now
    # collects garbage mid-build until 60 GiB are free. Only dead paths: it never
    # removes generations. A user setting is enough because brian is trusted —
    # checked against a private daemon, where an untrusted client's is ignored.
    xdg.configFile."nix/nix.conf".text = ''
      max-jobs = 4
      cores = 4

      min-free = 21474836480
      max-free = 64424509440
    '';

    # Nothing on Arch collects Nix garbage (NixOS hosts get nix.gc from the
    # system), and this machine builds orthanc's and terra's full closures on
    # every deploy. With 219 home-manager generations pinning old closures the
    # root fs hit 100% (2026-10-09). A user timer is enough: generations live in
    # brian's profile, and the collection itself runs through the daemon.
    # nix.package is null here, so HM runs pkgs.nix's nix-collect-garbage,
    # which only speaks the daemon protocol — the pacman version is unaffected.
    nix.gc = {
      automatic = true;
      dates = "weekly";
      options = "--delete-older-than 14d";
      persistent = true;
    };

    # No core dumps from Bitwarden. It wipes memory on every vault lock by
    # crashing its own renderer, and upstream zeroes the core limit only in the
    # main process, so each lock wrote a renderer dump — possibly with vault
    # data — to /var/lib/systemd/coredump and stalled the app ~25 s (432 of them
    # by 2026-11-28). The limit has to be set before launch so every child
    # inherits it. nixpkgs' wrapper does that (`ulimit -c 0`), so celes is fine;
    # Arch's /opt build needs it on both launch paths: the autostart unit, and
    # the menu entry (which shadows /usr/share/applications). Running
    # `bitwarden` from a shell is not covered.
    xdg.configFile."systemd/user/app-bitwarden@autostart.service.d/no-coredump.conf".text = ''
      [Service]
      LimitCORE=0
    '';
    xdg.dataFile."applications/bitwarden.desktop".text = ''
      [Desktop Entry]
      Name=Bitwarden
      Exec=/usr/bin/prlimit --core=0:0 /usr/bin/bitwarden %U
      Terminal=false
      Type=Application
      Icon=bitwarden
      StartupWMClass=bitwarden
      GenericName=Password Manager
      Comment=A secure and free password manager for all of your devices.
      MimeType=x-scheme-handler/bitwarden;
      Categories=Utility;
    '';
  }
