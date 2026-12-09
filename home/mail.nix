# home/mail.nix — iCloud mail in the terminal: neomutt on a local Maildir.
#
#   iCloud IMAP ──mbsync──▶ ~/Mail/icloud (Maildir) ──▶ neomutt
#                                          └──notmuch──▶ search + `V`
#   iCloud SMTP ◀──msmtp── neomutt (compose in $EDITOR)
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
# Folders are the truth, as on iCloud and the phone. neomutt archives,
# deletes and junks by moving the message's file into Archive, Deleted
# Messages or Junk; mbsync then uploads it there and expunges it where it was.
# notmuch is only an index — search (`\`) and the whole-conversation view
# (`V`) — and nothing is decided from its tags.
#
# List columns: flags, date, sender, [messages in a collapsed thread],
# subject. The flags column is up to three characters: status (N new,
# O unread, r replied, ! flagged, D deleted, * tagged), crypto (s/S signed,
# P encrypted), and you (+ to you alone, T to you and others, C cc'd to
# you, F from you, L a mailing list).
#
# Keys (index = message list, pager = reading a message). The help line at the
# top of each screen shows the rest; `?` lists everything.
#   a        archive this message (index + pager)
#   A        archive the whole thread (index)
#   d        delete → Deleted Messages, applied on sync (index + pager)
#   X        junk → Junk (index + pager)
#   V        read the whole conversation, your Sent replies included, as one
#            page (index + pager; read-only, `q` to return)
#   U        list this message's links; Enter opens one in the browser
#            (index + pager)
#   O        open this message's HTML in the browser (pager)
#   \        search all mail with a notmuch query (index)
#   G        sync now (index)
#   B        show / hide the folder panel; Alt-j / Alt-k move through it,
#            Alt-o opens the highlighted folder (index + pager)
#   q        in the pager: back to the list, applying any moves
#
# Two lanes, so the inbox never waits behind the archive:
#   * mail-sync (priority): INBOX, Sent Messages and Drafts, every 5 minutes
#     and on every IMAP IDLE push. When neomutt has moved something into
#     another folder, it starts the archive lane in the background to upload
#     it, rather than touching those folders itself: mbsync's --push-new still
#     completes downloads an interrupted run left pending in a folder, which
#     during a first fill is thousands of messages. Until that upload the
#     message is in neither folder on iCloud (only on this disk); in steady
#     state that is under a minute.
#   * mail-sync-archive (background): every other folder (Archive, Deleted
#     Messages, Junk, anything else), hourly, at idle CPU and I/O priority,
#     with its own lock. A fresh machine has its inbox in seconds and fills in
#     the archive over the following hours.
# Both lanes share mbsync's per-folder state (SyncState * in each maildir),
# so `mbsync icloud` — every folder at once — still works by hand. Copying
# ~/Mail to another machine (timers stopped on both) carries that state, so
# nothing is downloaded twice.
{ config, pkgs, lib, ... }:
let
  account = config.accounts.email.accounts.icloud;
  maildir = account.maildir.absPath;
  notmuchConfig = "${config.xdg.configHome}/notmuch/default/config";

  secretTool = "${pkgs.libsecret}/bin/secret-tool";
  msmtp = "${pkgs.msmtp}/bin/msmtp --read-envelope-from --read-recipients";

  # The folders the priority lane owns, as mbsync patterns; everything else
  # is the archive lane's. `Sent*` stands for "Sent Messages" because HM
  # writes patterns unquoted, and a space would split the name in two.
  # mbsync's `*` matches INBOX here (INBOX lives under the store's Path), so
  # the archive lane has to exclude it by name.
  priorityPatterns = [ "INBOX" "Sent*" "Drafts" ];
  priorityFolderNames = [ "INBOX" "Sent Messages" "Drafts" ];

  # The folders neomutt lists first, in this order; any other iCloud folder
  # is listed after them, found at startup (so its name is not in this repo).
  knownFolders = [ "Archive" "Sent Messages" "Drafts" "Deleted Messages" "Junk" ];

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

  mailLib = ''
    export NOTMUCH_CONFIG=${lib.escapeShellArg notmuchConfig}
    maildir=${lib.escapeShellArg maildir}
    run_dir="''${XDG_RUNTIME_DIR:-/tmp}"

    # with_index_lock CMD...: run CMD holding the lock every `notmuch new`
    # takes (both lanes and the `V` view), since notmuch allows one writer.
    with_index_lock() {
      (
        flock -w 900 8
        "$@"
      ) 8>"$run_dir/mail-index.lock"
    }

    # Is there a message moved into an archive-lane folder that mbsync has
    # not uploaded yet? mbsync names every file it has synced `,U=<uid>`; a
    # file neomutt writes on a move has a fresh name without one.
    pending_upload() {
      find "$maildir" -mindepth 1 -maxdepth 1 -type d \
        ${lib.concatMapStringsSep " " (d: "! -name ${lib.escapeShellArg d}") priorityFolderNames} \
        -exec find {} -type f \( -path '*/cur/*' -o -path '*/new/*' \) ! -name '*,U=*' -print -quit \; |
        grep -q .
    }
  '';

  mailSync = pkgs.writeShellApplication {
    name = "mail-sync";
    runtimeInputs = with pkgs; [ isync notmuch util-linux coreutils findutils gnugrep systemd ];
    text = mailLib + ''
      # The timer, IMAP IDLE and a manual run can all fire together.
      exec 9>"$run_dir/mail-sync.lock"
      flock -w 300 9

      mbsync icloud-priority
      # Hand what neomutt moved into the archive lane's folders to that lane
      # (see the header). Already running, this is a no-op: its loop picks it
      # up.
      if pending_upload; then
        systemctl --user start --no-block mail-sync-archive.service ||
          echo "mail-sync: could not start mail-sync-archive; its timer will upload" >&2
      fi
      with_index_lock notmuch new --quiet
    '';
  };

  mailSyncArchive = pkgs.writeShellApplication {
    name = "mail-sync-archive";
    runtimeInputs = with pkgs; [ isync notmuch util-linux coreutils findutils gnugrep ];
    text = mailLib + ''
      exec 9>"$run_dir/mail-sync-archive.lock"
      if ! flock -n 9; then
        echo "mail-sync-archive: already running" >&2
        exit 0
      fi

      # Repeat while a message moved during the run is still not uploaded
      # (bounded: a file mbsync keeps refusing must not loop forever).
      for _ in 1 2 3; do
        mbsync icloud-archive
        pending_upload || break
      done
      with_index_lock notmuch new --quiet
    '';
  };

  # `V`: the whole conversation as one page. neomutt pipes the message here;
  # notmuch finds its thread in every folder (so your replies from Sent
  # Messages are in it), and each message is printed once, oldest first, with
  # quoted text dimmed. Read-only: acting happens back in neomutt. The index
  # is refreshed first (briefly, under the lanes' lock) so a message moved a
  # moment ago is found where it is now.
  threadView = pkgs.writers.writePython3Bin "mail-thread-view" {
    flakeIgnore = [ "E501" ];
  } ''
    import email
    import email.policy
    import email.utils
    import os
    import subprocess
    import sys

    NOTMUCH = "${pkgs.notmuch}/bin/notmuch"
    FLOCK = "${pkgs.util-linux}/bin/flock"
    W3M = "${pkgs.w3m}/bin/w3m"
    LESS = "${pkgs.less}/bin/less"
    ME = "${account.address}".lower()
    ROOT = "${maildir}/"
    os.environ["NOTMUCH_CONFIG"] = "${notmuchConfig}"

    BOLD, DIM, CYAN, RESET = "\033[1m", "\033[2m", "\033[36m", "\033[0m"


    def parse(data):
        return email.message_from_bytes(data, policy=email.policy.default)


    def notmuch(*args):
        return subprocess.run([NOTMUCH, *args], capture_output=True).stdout


    def body(msg):
        part = msg.get_body(preferencelist=("plain", "html"))
        if part is None:
            return "(no text part)"
        text = part.get_content()
        if part.get_content_type() == "text/html":
            text = subprocess.run(
                [W3M, "-dump", "-T", "text/html", "-O", "utf-8"],
                input=text.encode(), capture_output=True).stdout.decode("utf-8", "replace")
        return text.strip()


    def render(msg, path):
        name, addr = email.utils.parseaddr(str(msg.get("From", "")))
        who = "You" if addr.lower() == ME else (name or addr)
        where = ""
        if path and path.startswith(ROOT):
            where = "  (" + path[len(ROOT):].split("/")[0] + ")"
        date = str(msg.get("Date") or "")
        out = [f"{BOLD}{CYAN}{who}{RESET}  {DIM}{date}{where}{RESET}", ""]
        for line in body(msg).splitlines():
            out.append(f"{DIM}{line}{RESET}" if line.lstrip().startswith(">") else line)
        return "\n".join(out)


    def when(msg):
        try:
            return email.utils.parsedate_to_datetime(str(msg.get("Date"))).timestamp()
        except (TypeError, ValueError):
            return 0.0


    current = parse(sys.stdin.buffer.read())
    mid = str(current.get("Message-ID", "")).strip().strip("<>")

    run_dir = os.environ.get("XDG_RUNTIME_DIR", "/tmp")
    subprocess.run([FLOCK, "-w", "10", f"{run_dir}/mail-index.lock",
                    NOTMUCH, "new", "--quiet"], capture_output=True)

    messages = {}
    if mid:
        thread = notmuch("search", "--output=threads", "--exclude=false", f"id:{mid}").decode().strip()
        if thread:
            files = notmuch("search", "--output=files", "--format=text0",
                            "--exclude=false", thread.splitlines()[0]).split(b"\0")
            for f in files:
                if not f:
                    continue
                path = f.decode("utf-8", "replace")
                try:
                    with open(path, "rb") as fh:
                        msg = parse(fh.read())
                except OSError:
                    continue
                key = str(msg.get("Message-ID", path)).strip()
                # One copy per message; prefer the one outside Sent/Drafts
                # only for the folder label, which is the less useful one.
                messages.setdefault(key, (msg, path))
    key = str(current.get("Message-ID", "current")).strip()
    messages.setdefault(key, (current, None))

    ordered = sorted(messages.values(), key=lambda mp: when(mp[0]))
    subject = str(ordered[0][0].get("Subject", "(no subject)"))
    rule = DIM + "─" * 72 + RESET
    page = [f"{BOLD}{subject}{RESET}  {DIM}{len(ordered)} messages{RESET}", rule]
    for msg, path in ordered:
        page += [render(msg, path), rule]

    pager = subprocess.Popen([LESS, "-R", "-Ps(q to return) %pb%"],
                             stdin=subprocess.PIPE)
    pager.communicate("\n".join(page).encode())
  '';

  # `U`: the message's links in a list; Enter opens one in the browser and
  # closes the list. --run-safe runs the opener without a shell, so a URL
  # can never be interpreted as shell syntax.
  mailLinks = pkgs.writeShellScriptBin "mail-links" ''
    exec ${pkgs.urlscan}/bin/urlscan --dedupe --single --run-safe ${lib.escapeShellArg "${pkgs.xdg-utils}/bin/xdg-open {}"}
  '';

  # The Dracula theme for mutt (MIT). Untouched upstream since 2022, so a
  # fixed pin costs nothing.
  dracula = pkgs.fetchFromGitHub {
    owner = "dracula";
    repo = "mutt";
    rev = "3072ba9aa0af9781c1f9d361e4c8e736c1349ed1";
    hash = "sha256-mn4mGGxt4XG3lm+lBTTQxV73ljBizs+JkHV9qPwfqxg=";
  };

  # Every displayed message passes through this: it drops the
  # "[-- Autoview using … --]" banner neomutt prints above rendered HTML,
  # which has no option of its own. Not anchored: neomutt prefixes its
  # `[-- … --]` lines with an invisible colour marker (ESC ] 9 ; n BEL).
  displayFilter = pkgs.writeShellScript "mail-display-filter" ''
    exec ${pkgs.gnused}/bin/sed -e '/\[-- Autoview using .*--\]$/d'
  '';

  # `O`: the message's HTML part in the browser. Remote content (tracking
  # pixels included) loads there, which is why it is a key and not the
  # default rendering.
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
        prefix="mail-", suffix=".html", dir=os.environ.get("XDG_RUNTIME_DIR"))
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(part.get_content())
    xdg_open = (
        "${pkgs.xdg-utils}/bin/xdg-open")
    subprocess.Popen(
        [xdg_open, path],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        start_new_session=True)
  '';

  # Moves in the index are applied at once (<sync-mailbox>), so the list and
  # iCloud follow straight away. In the pager they are applied when you leave
  # it (`q` below), so you can work through several messages in a row.
  move = folder: {
    index = "<save-message>=${folder}<enter><sync-mailbox>";
    pager = "<save-message>=${folder}<enter>";
  };
  macro = map: key: action: { map = [ map ]; inherit key action; };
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
      # neomutt writes it to Sent Messages ($record) and mbsync uploads it.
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
        # Both, so the folders neomutt moves into exist on the server too.
        # Notes is Apple Notes' storage, not mail.
        groups.icloud.channels = {
          priority = laneChannel priorityPatterns;
          archive = laneChannel ([ "*" "!Notes" ] ++ map (p: "!" + p) priorityPatterns);
        };
      };
      msmtp.enable = true;
      notmuch = {
        enable = true;
        # Search and `V` only; no tag-based mailboxes in the sidebar.
        neomutt.enable = false;
      };

      neomutt = {
        enable = true;
        # Plain msmtp rather than HM's msmtpq default: a failed send should
        # fail in neomutt, not sit in a queue nothing flushes.
        sendMailCommand = msmtp;
        # The known folders, then every other iCloud folder (custom ones),
        # found at startup. One command, because a `mailboxes` with nothing
        # after it is an error neomutt shows on every folder change — which a
        # custom-folders-only line was on a machine without custom folders.
        extraConfig = ''
          mailboxes `m=${lib.escapeShellArg maildir}; for k in ${
            lib.concatMapStringsSep " " lib.escapeShellArg knownFolders
          }; do printf '"%s/%s" ' "$m" "$k"; done; cd "$m" 2>/dev/null && for d in */; do d=''${d%/}; case "$d" in ${
            lib.concatMapStringsSep "|" lib.escapeShellArg ([ "INBOX" ] ++ knownFolders)
          }|"*") ;; *) printf '"%s/%s" ' "$m" "$d" ;; esac; done`
        '';
      };

      imapnotify = {
        enable = true;
        boxes = [ "INBOX" ];
        onNotify = "${mailSync}/bin/mail-sync";
      };
    };
  };

  programs.mbsync.enable = true;
  programs.msmtp.enable = true;
  programs.notmuch.enable = true;

  programs.neomutt = {
    enable = true;
    # Conversations newest first; within one, oldest first.
    sort = "reverse-last-date-received";
    sidebar = {
      enable = true;
      shortPath = true;
      width = 24;
    };
    checkStatsInterval = 60;
    settings = {
      use_threads = "threads";
      sort_aux = "date-received";
      # The conversation's message list stays on screen above the message.
      pager_index_lines = "8";
      pager_stop = "yes";
      # The list's columns: status flags (see the header), date, sender (the
      # recipient on mail you sent), how many messages a collapsed thread
      # holds, subject. neomutt's default also had a message number and a
      # size, which were noise here.
      index_format = "\"%Z  %{%b %d}  %-22.22F  %?M?[%M] ?%s\"";
      # No banner over rendered HTML, no `+` at the start of wrapped lines.
      display_filter = "\"${displayFilter}\"";
      markers = "no";
      # Read means read: no "old" state, no prompts on moves and syncs.
      mark_old = "no";
      delete = "yes";
      confirm_append = "no";
      wait_key = "no";
      # mbsync changes the folders underneath; look for that every 30 s.
      timeout = "30";
      mail_check = "30";
      # `\` searches this notmuch database.
      nm_default_url = "\"notmuch://${config.home.homeDirectory}/Mail\"";
    };
    binds = [
      { map = [ "index" ]; key = "\\\\"; action = "vfolder-from-query"; }
      # The folder panel: B shows/hides it; Alt-j / Alt-k move its
      # highlight, Alt-o opens the highlighted folder.
      { map = [ "index" "pager" ]; key = "B"; action = "sidebar-toggle-visible"; }
      { map = [ "index" "pager" ]; key = "\\ej"; action = "sidebar-next"; }
      { map = [ "index" "pager" ]; key = "\\ek"; action = "sidebar-prev"; }
      { map = [ "index" "pager" ]; key = "\\eo"; action = "sidebar-open"; }
    ];
    macros = [
      (macro "index" "a" (move "Archive").index)
      (macro "pager" "a" (move "Archive").pager)
      (macro "index" "A" "<tag-thread><tag-prefix><save-message>=Archive<enter><sync-mailbox>")
      (macro "index" "X" (move "Junk").index)
      (macro "pager" "X" (move "Junk").pager)
      (macro "index" "d" "<delete-message><sync-mailbox>")
      (macro "index" "V" "<pipe-message>mail-thread-view<enter>")
      (macro "pager" "V" "<pipe-message>mail-thread-view<enter>")
      (macro "pager" "O" "<pipe-message>mail-open-html<enter>")
      (macro "index" "U" "<pipe-message>mail-links<enter>")
      (macro "pager" "U" "<pipe-message>mail-links<enter>")
      (macro "index" "G" "<shell-escape>systemctl --user start --no-block mail-sync.service<enter>")
      (macro "pager" "q" "<exit><sync-mailbox>")
    ];
    extraConfig = ''
      # Raw message to the `V` and `O` helpers, not neomutt's rendering of it.
      set pipe_decode = no
      # HTML first, rendered to text by w3m (~/.mailcap): most senders' plain
      # part is an afterthought with markdown-style or bracketed URLs inline.
      # w3m shows link text only; `U` lists the URLs.
      # alternative_order appends and the first match wins, and HM has already
      # set `text/enriched text/plain text`: clear that list first.
      auto_view text/html
      unalternative_order *
      alternative_order text/html text/plain text/enriched

      # Dracula, then what it leaves out. mbsync files every message under
      # cur/, which neomutt calls "old" (`O`) when unread, so the theme's
      # "new" colour never fires: unread is bold, in its cyan, regardless.
      source ${dracula}/dracula.muttrc
      color index bold color117 default ~U
      color sidebar_new bold color117 default
      color sidebar_highlight color231 color241
      color sidebar_indicator color141 color236
      color sidebar_divider color241 default
    '';
  };

  # HTML-only mail rendered as text inside neomutt.
  home.file.".mailcap".text = ''
    text/html; ${pkgs.w3m}/bin/w3m -dump -T text/html -O utf-8 %s; copiousoutput; nametemplate=%s.html
  '';

  home.packages = [ mailSync mailSyncArchive threadView mailLinks openHtml pkgs.libsecret ];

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
