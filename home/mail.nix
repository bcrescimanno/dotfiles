# home/mail.nix — iCloud mail in the terminal: alot over notmuch.
#
#   iCloud IMAP ──mbsync──▶ ~/Mail/icloud (Maildir) ──notmuch──▶ alot
#   iCloud SMTP ◀──msmtp── alot (compose in $EDITOR)
#
# Everything is local; nothing needs an account beyond iCloud itself.
#
# Password: an app-specific password (appleid.apple.com → Sign-In and
# Security → App-Specific Passwords), kept in the desktop's Secret Service
# (KWallet on Plasma), never in this repo or the Nix store. One-time setup:
#
#   secret-tool store --label='iCloud mail' service icloud-mail
#
# then `mail-sync` (or wait for the timer).
#
# Two lanes, so the inbox never waits behind the archive:
#   * mail-sync (priority): INBOX, Sent Messages and Drafts, every 5 minutes
#     and on every IMAP IDLE push. When it has filed something from alot into
#     another folder (an archived or deleted thread), it starts the archive
#     lane in the background to upload it, rather than touching those folders
#     itself: mbsync's --push-new still completes downloads an interrupted run
#     left pending in that folder, which during a first fill is thousands of
#     messages. Until that upload, the thread is in neither folder on iCloud
#     (it is only on this disk); in steady state that is under a minute.
#   * mail-sync-archive (background): every other folder (Archive, Deleted
#     Messages, Junk, anything else), hourly, at idle CPU and I/O priority,
#     with its own lock. A fresh machine has its inbox in seconds and fills in
#     the archive over the following hours.
# Both lanes share mbsync's per-folder state (SyncState * in each maildir),
# so `mbsync icloud` — every folder at once — still works by hand. Copying
# ~/Mail to another machine (timers stopped on both) carries that state, so
# nothing is downloaded twice.
#
# Tags vs folders. notmuch has tags, iCloud has folders, and the phone only
# sees folders. `mail-sync` reconciles in both directions on every run:
#   1. tags → folders, before mbsync: archived (no `inbox` tag) moves INBOX →
#      Archive, `deleted` → Deleted Messages, `spam` → Junk, and `inbox` on a
#      message in Archive moves it back. mbsync then makes the server match.
#   2. folders → tags, after mbsync (notmuch's post-new hook): `inbox`,
#      `deleted` and `spam` are set from where the message now lives, so a
#      message archived or deleted on the phone follows here too.
# Read/replied/flagged need none of this: notmuch writes them into the
# Maildir flags (synchronize_flags) and mbsync pushes them as IMAP flags.
# Moved files drop their `,U=<uid>` so mbsync uploads them as new messages
# instead of tripping over a UID that belongs to another folder.
{ config, pkgs, lib, ... }:
let
  account = config.accounts.email.accounts.icloud;
  maildir = account.maildir.absPath;
  notmuchConfig = "${config.xdg.configHome}/notmuch/default/config";
  # notmuch's folder: is relative to the database root (~/Mail).
  folder = name: ''folder:"icloud/${name}"'';

  secretTool = "${pkgs.libsecret}/bin/secret-tool";

  # The folders the priority lane owns, as mbsync patterns; everything else
  # is the archive lane's. `Sent*` stands for "Sent Messages" because HM
  # writes patterns unquoted, and a space would split the name in two.
  # mbsync's `*` matches INBOX here (INBOX lives under the store's Path), so
  # the archive lane has to exclude it by name.
  priorityPatterns = [ "INBOX" "Sent*" "Drafts" ];
  priorityFolderNames = [ "INBOX" "Sent Messages" "Drafts" ];

  # Every lane channel states these itself: HM's group channels take none of
  # the account-level create/expunge settings.
  laneChannel = patterns: {
    inherit patterns;
    extraConfig = {
      Create = "Both";
      Expunge = "Both";
      Remove = "None";
      SyncState = "*";
    };
  };

  # Shared by both lanes. Every `notmuch new` runs right after the
  # tags → folders pass, under one index lock, so the folders → tags hook
  # never sees a tag change from alot before its file has been moved — the
  # window stays seconds long however long the other lane's download runs.
  mailLib = ''
    export NOTMUCH_CONFIG=${lib.escapeShellArg notmuchConfig}
    maildir=${lib.escapeShellArg maildir}
    run_dir="''${XDG_RUNTIME_DIR:-/tmp}"

    # move QUERY FROM DEST: move the files of messages matching QUERY that
    # sit in folder FROM ("" = any folder) into folder DEST.
    move() {
        local query=$1 from=$2 dest="$maildir/$3" f base
        mkdir -p "$dest/cur" "$dest/new" "$dest/tmp"
        while IFS= read -r -d "" f; do
          [ -e "$f" ] || continue
          case "$f" in "$dest"/*) continue ;; esac
          if [ -n "$from" ]; then
            case "$f" in "$maildir/$from"/*) ;; *) continue ;; esac
          fi
          base=$(basename "$f" | sed -E 's/,U=[0-9]+//')
          case "$base" in *:2,*) ;; *) base="$base:2," ;; esac
          mv -n "$f" "$dest/cur/$base"
        done < <(notmuch search --exclude=false --output=files --format=text0 -- "$query")
      }

    # Tags → folders (see the header).
    file_by_tags() {
      [ -d "$maildir/INBOX" ] || return 0
      move 'tag:deleted and not ${folder "Deleted Messages"}' "" "Deleted Messages"
      move 'tag:spam and not tag:deleted and not ${folder "Junk"}' "" "Junk"
      move '${folder "INBOX"} and not tag:inbox and not tag:deleted and not tag:spam' "INBOX" "Archive"
      move 'tag:inbox and ${folder "Archive"} and not tag:deleted and not tag:spam' "Archive" "INBOX"
    }

    # with_index_lock CMD...: run CMD holding the lock both lanes index under.
    with_index_lock() {
      (
        flock -w 900 8
        "$@"
      ) 8>"$run_dir/mail-index.lock"
    }

    # Is there a message filed into an archive-lane folder that mbsync has
    # not uploaded yet? mbsync names every file it has synced `,U=<uid>`;
    # file_by_tags strips that, so a file without one is still local-only.
    pending_upload() {
      find "$maildir" -mindepth 1 -maxdepth 1 -type d \
        ${lib.concatMapStringsSep " " (d: "! -name ${lib.escapeShellArg d}") priorityFolderNames} \
        -exec find {} -type f \( -path '*/cur/*' -o -path '*/new/*' \) ! -name '*,U=*' -print -quit \; |
        grep -q .
    }

    # Folders → tags happen in notmuch's post-new hook.
    index() {
      file_by_tags
      notmuch new --quiet
    }
  '';

  mailSync = pkgs.writeShellApplication {
    name = "mail-sync";
    runtimeInputs = with pkgs; [ isync notmuch util-linux coreutils gnused findutils gnugrep systemd ];
    text = mailLib + ''
      # The timer, IMAP IDLE and a manual run can all fire together.
      exec 9>"$run_dir/mail-sync.lock"
      flock -w 300 9

      with_index_lock file_by_tags
      mbsync icloud-priority
      # Hand what alot filed into the archive lane's folders to that lane (see
      # the header). Already running, this is a no-op: its loop picks it up.
      if pending_upload; then
        systemctl --user start --no-block mail-sync-archive.service ||
          echo "mail-sync: could not start mail-sync-archive; its timer will upload" >&2
      fi
      with_index_lock index
    '';
  };

  mailSyncArchive = pkgs.writeShellApplication {
    name = "mail-sync-archive";
    runtimeInputs = with pkgs; [ isync notmuch util-linux coreutils gnused findutils gnugrep ];
    text = mailLib + ''
      exec 9>"$run_dir/mail-sync-archive.lock"
      if ! flock -n 9; then
        echo "mail-sync-archive: already running" >&2
        exit 0
      fi

      # Repeat while a message filed from alot during the run is still not
      # uploaded (bounded: a file mbsync keeps refusing must not loop forever).
      for _ in 1 2 3; do
        mbsync icloud-archive
        pending_upload || break
      done
      with_index_lock index
    '';
  };

  # Thread view `O`: the message's HTML part in the browser. Remote content
  # (tracking pixels included) loads there, which is why it is a key and not
  # the default rendering.
  openHtml = pkgs.writers.writePython3Bin "mail-open-html" { } ''
    import email
    import email.policy
    import os
    import subprocess
    import sys
    import tempfile

    msg = email.message_from_binary_file(
        sys.stdin.buffer, policy=email.policy.default)
    part = msg.get_body(preferencelist=("html",))
    if part is None:
        sys.exit("no HTML part in this message")
    fd, path = tempfile.mkstemp(
        prefix="alot-", suffix=".html", dir=os.environ.get("XDG_RUNTIME_DIR"))
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(part.get_content())
    xdg_open = (
        "${pkgs.xdg-utils}/bin/xdg-open")
    subprocess.Popen(
        [xdg_open, path],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        start_new_session=True)
  '';
in
{
  accounts.email = {
    maildirBasePath = "Mail";
    accounts.icloud = {
      primary = true;
      # Already public in this repo (ssh-agent.nix's signingIdentity).
      address = "brian.crescimanno@me.com";
      userName = "brian.crescimanno@me.com";
      realName = "Brian Crescimanno";
      passwordCommand = [ secretTool "lookup" "service" "icloud-mail" ];

      imap = {
        host = "imap.mail.me.com";
        port = 993;
      };
      smtp = {
        host = "smtp.mail.me.com";
        port = 587;
        tls.useStartTls = true;
      };

      # iCloud's own folder names. Apple's SMTP does not file sent mail, so
      # alot writes it to Sent Messages and mbsync uploads it.
      folders = {
        inbox = "INBOX";
        sent = "Sent Messages";
        drafts = "Drafts";
        trash = "Deleted Messages";
      };

      mbsync = {
        enable = true;
        # Group `icloud` = channels icloud-priority and icloud-archive (the two
        # lanes, see the header). `mbsync icloud` runs both, by hand. Create
        # Both, so the folders mail-sync files into exist on the server too.
        # Notes is Apple Notes' storage, not mail.
        groups.icloud.channels = {
          priority = laneChannel priorityPatterns;
          archive = laneChannel ([ "*" "!Notes" ] ++ map (p: "!" + p) priorityPatterns);
        };
      };
      notmuch.enable = true;
      msmtp.enable = true;
      # Plain msmtp rather than HM's msmtpq default: a failed send should
      # fail in alot, not sit in a queue nothing flushes.
      alot.sendMailCommand = "${pkgs.msmtp}/bin/msmtp --read-envelope-from --read-recipients";

      imapnotify = {
        enable = true;
        boxes = [ "INBOX" ];
        onNotify = "${mailSync}/bin/mail-sync";
      };
    };
  };

  programs.mbsync.enable = true;
  programs.msmtp.enable = true;

  programs.notmuch = {
    enable = true;
    settings = {
      new.tags = [ "new" ];
      search.exclude_tags = [ "deleted" "spam" ];
      maildir.synchronize_flags = true;
    };
    # Folders → tags, after every sync (see the header).
    hooks.postNew = ''
      notmuch tag +sent -- 'tag:new and ${folder "Sent Messages"}'
      notmuch tag +draft -- 'tag:new and ${folder "Drafts"}'

      notmuch tag +inbox -- '${folder "INBOX"} and not tag:inbox'
      notmuch tag -inbox -- 'tag:inbox and not ${folder "INBOX"}'
      notmuch tag +deleted -- '${folder "Deleted Messages"} and not tag:deleted'
      notmuch tag -deleted -- 'tag:deleted and not ${folder "Deleted Messages"}'
      notmuch tag +spam -- '${folder "Junk"} and not tag:spam'
      notmuch tag -spam -- 'tag:spam and not ${folder "Junk"}'

      notmuch tag -new -- tag:new
    '';
  };

  programs.alot = {
    enable = true;
    settings = {
      initial_command = "search tag:inbox AND NOT tag:killed";
      auto_remove_unread = true;
      handle_mouse = true;
      prefer_plaintext = true;
      thread_authors_replace_me = true;
    };
    bindings = {
      # Global `d` is bclose and `$` is flush, so delete/junk take capitals.
      search = {
        D = "tag deleted; untag inbox";
        J = "tag spam; untag inbox";
      };
      thread = {
        a = "untag --all inbox; bclose";
        D = "tag --all deleted; untag --all inbox; bclose";
        J = "tag --all spam; untag --all inbox; bclose";
        O = "pipeto --background mail-open-html";
      };
    };
  };

  # HTML-only mail rendered as text inside alot.
  home.file.".mailcap".text = ''
    text/html; ${pkgs.w3m}/bin/w3m -dump -T text/html -O utf-8 %s; copiousoutput; nametemplate=%s.html
  '';

  home.packages = [ mailSync mailSyncArchive openHtml pkgs.libsecret ];

  services.imapnotify = {
    enable = true;
    # goimapnotify runs passwordCmd and onNewMail through `sh -c`, looked up
    # on this PATH — which otherwise holds only notmuch and isync.
    path = [ pkgs.bash ];
  };

  # Both sync services are `keep-old` for sd-switch (what Home Manager uses
  # to apply unit changes): a switch must never restart a sync in flight. It
  # would kill it, then start it again and wait for that run to finish, and
  # a first sync takes hours — on 2026-12-09 that hung a nixos-rebuild until
  # Home Manager's activation timed out. An idle oneshot has nothing to keep,
  # so the new definition simply applies from the next run.
  systemd.user.services.mail-sync = {
    Unit.Description = "Sync the iCloud inbox (mbsync) and index it (notmuch)";
    Unit.X-SwitchMethod = "keep-old";
    Service = {
      Type = "oneshot";
      ExecStart = "${mailSync}/bin/mail-sync";
    };
  };
  systemd.user.timers.mail-sync = {
    Unit.Description = "Sync the iCloud inbox every 5 minutes";
    Timer = {
      OnStartupSec = "1min";
      OnUnitActiveSec = "5min";
    };
    Install.WantedBy = [ "timers.target" ];
  };

  # The background lane. Idle CPU and I/O priority keep a long first download
  # out of the way of the desktop; nothing here limits its network use.
  systemd.user.services.mail-sync-archive = {
    Unit.Description = "Sync the iCloud archive folders (mbsync) and index them (notmuch)";
    Unit.X-SwitchMethod = "keep-old";
    Service = {
      Type = "oneshot";
      ExecStart = "${mailSyncArchive}/bin/mail-sync-archive";
      Nice = 19;
      CPUSchedulingPolicy = "idle";
      IOSchedulingClass = "idle";
    };
  };
  systemd.user.timers.mail-sync-archive = {
    Unit.Description = "Sync the iCloud archive folders hourly";
    Timer = {
      OnStartupSec = "5min";
      OnUnitActiveSec = "1h";
    };
    Install.WantedBy = [ "timers.target" ];
  };
}
