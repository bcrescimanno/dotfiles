# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Overview

This is a Nix flake managing Home Manager configurations for multiple machines and devshells for development environments.

## Key Commands

Apply configuration to the current machine:
```
hms
```
`hms` is defined in `home/hms.nix`. **It refuses to run where Home Manager is part of a NixOS system** (celes, terra, liquidark on NixOS, the servers): there homelab-nix layers its own `home-manager.users.brian` modules over these dotfiles, and a standalone switch would build the dotfiles half alone and delete the rest — this once cost liquidark its Konveyor layout and keys. On those hosts, rebuild the system from homelab-nix (`--override-input dotfiles path:$HOME/code/dotfiles` to try local changes). Everywhere else (the Mac, Arch liquidark) it works the same on every machine: it builds from `~/code/dotfiles` if that clone exists (fast-forwarding it first, unless the tree is dirty) and otherwise from GitHub with `--refresh`. The underlying command is:
```
home-manager switch --flake github:bcrescimanno/dotfiles#brian@<machine> --refresh
```
`hms` authenticates its GitHub fetches, because nix resolves `github:` flake refs through `api.github.com` and that allows only 60 requests an hour per IP unauthenticated — a budget a shared or NAT'd network burns through on its own. It takes the token from `$GITHUB_TOKEN`, falling back to `gh auth token`, and passes it to nix via a function-scoped `NIX_CONFIG` so it never touches disk or the nix store. With no token available it runs unauthenticated, as it always did. Note that this covers `hms` only — `nix develop`, `nix flake check`, and the pre-commit hook still use the unauthenticated pool.

Check the standalone machines, including the Mac (evaluation is cross-platform even though building isn't):
```
./.github/scripts/check-machines.sh
```
Check the NixOS hosts — homelab-nix's real profile for each, with this checkout as its `dotfiles` input (point `HOMELAB_FLAKE` at a local homelab-nix to test both repos' changes together):
```
./.github/scripts/check-homelab.sh
HOMELAB_FLAKE=git+file:$HOME/code/homelab-nix ./.github/scripts/check-homelab.sh
```
Check only the current system:
```
nix flake check --no-build
```
`--all-systems` does not work here — the `cpp` devshell pulls in valgrind, which nixpkgs marks broken on aarch64-darwin. That's why `check-machines.sh` evaluates each machine explicitly instead. To evaluate just one:
```
nix eval --raw '.#checks.aarch64-darwin."brian@mac".drvPath'
```
Note: A pre-commit hook runs `nix flake check --no-build` automatically on commits in flake repos, so it only covers x86_64-linux — a change that breaks the Mac gets caught by CI, not by the hook. The hook reads the git tree, so `git add -N` new files first or they'll appear missing.

Enter a devshell:
```
nix develop .#ruby    # or cpp, rust, default
```

## Architecture

### Module Composition

Machine configs in `machines/` compose `home/` modules:

- `home/common.nix` — imported by every machine: zsh, neovim, tmux, fzf, oh-my-posh, direnv, git hooks, bin scripts
- `home/hms.nix` — imported by common.nix: defines `hms`. Each machine sets `dotfiles.configName = "brian@<machine>"` so it knows what to build
- `home/arch.nix` — Arch Linux only: adds archlinux OMZ plugin
- `home/darwin.nix` — macOS only: Ghostty Application Support path, font-size override
- `home/terminal.nix` — all graphical machines: Ghostty, Halloy, Vesktop
- `home/xdg.nix` — liquidark: default apps and standard folders
- `home/qsynth.nix` — liquidark: start/stop scripts Lutris runs around EverQuest
- `home/mail.nix` — celes, liquidark-nixos: iCloud mail in neomutt on a local Maildir (mbsync in, msmtp out, notmuch only for search and the `V` whole-conversation view). The app-specific password lives in the desktop's Secret Service (KWallet), stored once with `secret-tool store --label='iCloud mail' service icloud-mail`. Folders are the truth, as on iCloud: archive/delete/junk move the message's file and mbsync uploads it. Two sync lanes so the inbox never waits behind the archive: `mail-sync` (INBOX, Sent, Drafts; 5-min timer + IMAP IDLE) and `mail-sync-archive` (every other folder; hourly, idle CPU/IO, own lock), as mbsync group `icloud` = channels `icloud-priority` + `icloud-archive`; the inbox lane hands uploads to the archive lane rather than using `--push-new`, which completes an interrupted first fill. Both services are sd-switch `keep-old`, so a switch never restarts a sync in flight. To set up another machine, copy `~/Mail` (timers stopped) rather than re-downloading. The header lists the keys and explains all of it
- `home/wayland.nix` — Linux/Wayland only: Hyprland, Quickshell, Mako, wleave, uwsm, elephant
- `home/dev-tools.nix` — dev packages (gcc, nodejs, python3, etc.) — not used on Arch to avoid conflicts with system packages
- `home/headless.nix` — headless/server profile: minimal server tools only
- `home/greeter.nix` — the greetd login screen (ReGreet in a Hyprland greeter); see below

### Machines

Two kinds of machine, and the flake exposes each differently:

- **Standalone** (`homeConfigurations`, switched with `hms`): the Mac and the Arch install.
- **NixOS hosts** (`homeModules`, imported by homelab-nix as `inputs.dotfiles.homeModules.<name>`): homelab-nix builds their Home Manager as part of the system and layers its own `home-manager.users.brian` modules (Konveyor, the Plasma panel, ...) on top. They deliberately have **no** standalone configuration: switching to one would delete what homelab-nix adds, and checking one would test a profile that never runs.

| Output | System | Profile |
|---|---|---|
| `homeConfigurations."brian@liquidark"` | x86_64-linux | common + arch + terminal + firefox + xdg + qsynth + wayland + red-tools + greeter |
| `homeConfigurations."brian@mac"` | aarch64-darwin | common + darwin + dev-tools + terminal |
| `homeModules.liquidark-nixos` | x86_64-linux | common + terminal + firefox + red-tools + xdg + qsynth + mail (NixOS + Plasma 6; on trial beside the Arch install) |
| `homeModules.celes` | x86_64-linux | common + terminal + firefox + mail (NixOS + Plasma 6) |
| `homeModules.terra` | x86_64-linux | common (NixOS) |
| `homeModules.orthanc` | x86_64-linux | common + dev-tools + headless |
| `homeModules.pirateship` | aarch64-linux | common + dev-tools + headless |
| `homeModules.rivendell` | aarch64-linux | common + headless |
| `homeModules.mirkwood` | aarch64-linux | common + headless |

`homeModules` is the interface between the two repos: renaming or removing an entry breaks homelab-nix, which `check-homelab.sh` catches on the PR.

Adding a standalone machine means three edits: a file in `machines/` (including `dotfiles.configName`), and both a `homeConfigurations` and a `checks` entry in `flake.nix`. The `checks` entry is what makes CI validate it. Adding a NixOS host means a file in `machines/` and a `homeModules` entry; homelab-nix imports it, and `check-homelab.sh` finds the new host on its own.

### Config Files

`.config/` contains the raw config files for GUI apps (Hyprland, Ghostty, etc.). These are linked into `~/.config/` via `home.file`. Editing them in the repo takes effect after `home-manager switch`.

Two configs live in separate repos and are symlinked via `mkOutOfStoreSymlink` so edits are live without re-running home-manager:

- **Neovim** — `~/code/kickstart.nvim` → `~/.config/nvim`
  ```
  git clone https://github.com/bcrescimanno/kickstart.nvim ~/code/kickstart.nvim
  ```
- **Quickshell** — `~/code/liquidark-shell` → `~/.config/quickshell`
  ```
  git clone https://github.com/bcrescimanno/liquidark-shell ~/code/liquidark-shell
  ```

### Login Screen (greetd)

`home/greeter.nix` manages liquidark's login screen from `.config/greetd/`
(`regreet.toml`, `regreet.css`) plus the greeter's `hyprland.lua`, which it
generates (the monitor block comes from `dotfiles.greeter.monitors` in the
machine file).

The `greeter` user can't read `~` (mode 700), so nothing is linked there.
Activation publishes the files as a Nix profile at
`/nix/var/nix/profiles/per-user/brian/greeter` instead — world-readable, and a
GC root. Edits take effect the next time the greeter starts (log out), no sudo.

The background image (`dotfiles.greeter.background`, the same file hyprlock
uses) lives in `~/Pictures`, not the repo, so activation imports it with
`nix-store --add` into a second profile, `.../per-user/brian/greeter-background`,
which `regreet.toml` points at. A missing file only costs the background.

`/etc/greetd/config.toml` is the exception: greetd reads it as root and it
names the user the greeter runs as, so it is *copied* into place by
`greeter-install` (sudo) rather than linked to a user-writable profile. It
only points at the profile's `hyprland.lua`, so it rarely changes; `hms` warns
when the installed copy has drifted. `greeter-install` is also the one-time
setup on a new machine (it creates the profile directory).

Preview the theme without logging out (the repo's `regreet.toml` has no
`[background]`; that is appended at build time):
```
regreet --demo -l /dev/null -c .config/greetd/regreet.toml -s .config/greetd/regreet.css
```

### Commit Signing

Commits are signed with SSH, by the key held in the machine's password-manager
agent (`home/ssh-agent.nix`). Verification is configured there too, for every
machine: `gpg.ssh.allowedSignersFile` points at `~/.config/git/allowed_signers`,
which home-manager writes.

**`git log --format=%G?` printing `N` does not mean a commit is unsigned.** It
means git could not verify it, and an unverifiable signature and an absent one
look identical in that column. Before concluding anything from `N`, check the
raw object for a signature:

```
git cat-file commit HEAD | grep -c gpgsig
```

`1` means the commit is signed and the verification setup is what's wrong;
`0` means it really is unsigned. The bot's nightly `flake.lock` commits are
genuinely unsigned — GitHub Actions pushes them with `GITHUB_TOKEN` — so `N`
on those is correct and expected.

`E` is also not a failure: it's what GitHub's own GPG web-flow signatures
(merges, web edits) show, and no SSH allowed-signers file can ever verify one.

If your own commits start showing `N` again, the cause is almost never signing.
Check that the managed setting is the one actually in effect:

```
git config --show-origin --get gpg.ssh.allowedSignersFile
```

An unmanaged `~/.gitconfig` is read *after* `~/.config/git/config` and wins, so
a stale entry there silently overrides the one home-manager writes.

### Remote Sessions

`remote [host] [session]` (`home/remote-session.nix`, enabled per machine with `dotfiles.remoteHosts`) attaches to another machine's tmux without nesting and forwards the local Bitwarden agent there. On the far side `home/ssh-agent.nix` prefers a forwarded agent that answers over the local Bitwarden, checked on every ssh and every signature. So a commit made on liquidark from a celes session is approved on celes. To see which agent would be used: `ssh -G github.com | grep identityagent`.

### CI

Two workflows, both driven by scripts in `.github/scripts/` that also run locally.

**`check.yml`** runs `check-machines.sh` and `check-homelab.sh` on every push to `main`, on pull requests, and on demand. The first evaluates the standalone machines, so an edit that only breaks the Mac fails here rather than at its next `hms`. The second evaluates homelab-nix's real profile for every NixOS host (its nixpkgs, its home-manager, its layered modules) with the PR's dotfiles substituted, so an edit that breaks celes or a Pi fails here rather than on homelab-nix's next lock bump.

**`update-lock.yml`** runs `update-lock.sh` at 09:00 UTC nightly (and on `workflow_dispatch`), then commits the new `flake.lock` straight to `main`. Combined with `hms` using `--refresh`, running `hms` on any machine picks up the latest packages without anyone updating the lock by hand.

`update-lock.sh` only keeps an update that still evaluates — it validates with the same `check-machines.sh`. It does not need `check-homelab.sh`: homelab-nix makes this flake's nixpkgs and home-manager follow its own, so this lock never reaches the NixOS hosts. If the combined update fails it retries with only `nixpkgs`, then only `home-manager`, and pushes the first that works. If none do, nothing is pushed and the workflow fails (GitHub emails on failed scheduled runs).

Note that the nightly job's own push does not trigger `check.yml`: GitHub does not fire workflows for pushes made with `GITHUB_TOKEN`. That's fine, since `update-lock.sh` has already run the same check before pushing.

### Merging (ruleset "Protect Main")

`main` is protected by a repository ruleset named "Protect Main", modeled on homelab-nix's. It blocks deleting `main` and force-pushes to it, and it requires the `check` status from `check.yml`. The repo allows auto-merge and deletes head branches on merge. The ruleset lives in GitHub's settings, not in this repo: `gh api repos/bcrescimanno/dotfiles/rulesets`.

PRs merge through auto-merge: open the PR, then arm it and GitHub merges once `check` passes:
```
gh pr merge <n> --auto --squash   # or --merge to keep a PR's commits separate
```
Admins (the repo owner) can bypass the ruleset, so a direct push to `main` still works. Prefer a PR, so CI covers the Mac and the NixOS hosts first.

The nightly lock job can't be a bypass actor (GitHub only allows the Actions app as one on organization repos), and a PR opened with `GITHUB_TOKEN` never triggers `check.yml`. So `update-lock.yml` attests its own check instead. It pushes the commit to a scratch `update-lock/<run id>` branch, creates a passing `check` run on it from the result `update-lock.sh` already got, fast-forwards `main`, and deletes the branch. If the nightly push starts getting rejected, look there first.

### Unfree Packages

`pkgsFor` in `flake.nix` uses `allowUnfreePredicate` to allow `claude-code` specifically. Add other unfree package names there as needed.
