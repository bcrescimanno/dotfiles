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
# then `mail-sync` (or wait for the timer). The first sync downloads the
# whole mailbox and can take a while.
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

  mailSync = pkgs.writeShellApplication {
    name = "mail-sync";
    runtimeInputs = with pkgs; [ isync notmuch util-linux coreutils gnused ];
    text = ''
      export NOTMUCH_CONFIG=${lib.escapeShellArg notmuchConfig}
      maildir=${lib.escapeShellArg maildir}

      # The timer, IMAP IDLE and a manual run can all fire together.
      exec 9>"''${XDG_RUNTIME_DIR:-/tmp}/mail-sync.lock"
      flock -w 900 9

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

      if [ -d "$maildir/INBOX" ]; then
        move 'tag:deleted and not ${folder "Deleted Messages"}' "" "Deleted Messages"
        move 'tag:spam and not tag:deleted and not ${folder "Junk"}' "" "Junk"
        move '${folder "INBOX"} and not tag:inbox and not tag:deleted and not tag:spam' "INBOX" "Archive"
        move 'tag:inbox and ${folder "Archive"} and not tag:deleted and not tag:spam' "Archive" "INBOX"
      fi

      mbsync icloud
      notmuch new --quiet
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
        # "both": the folders mail-sync moves into exist on the server too.
        create = "both";
        expunge = "both";
        # Notes is Apple Notes' storage, not mail.
        patterns = [ "*" "!Notes" ];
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

  home.packages = [ mailSync openHtml pkgs.libsecret ];

  services.imapnotify = {
    enable = true;
    # goimapnotify runs passwordCmd and onNewMail through `sh -c`, looked up
    # on this PATH — which otherwise holds only notmuch and isync.
    path = [ pkgs.bash ];
  };

  systemd.user.services.mail-sync = {
    Unit.Description = "Sync iCloud mail (mbsync) and index it (notmuch)";
    Service = {
      Type = "oneshot";
      ExecStart = "${mailSync}/bin/mail-sync";
    };
  };
  systemd.user.timers.mail-sync = {
    Unit.Description = "Sync iCloud mail every 5 minutes";
    Timer = {
      OnStartupSec = "1min";
      OnUnitActiveSec = "5min";
    };
    Install.WantedBy = [ "timers.target" ];
  };
}
