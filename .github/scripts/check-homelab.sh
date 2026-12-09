#!/usr/bin/env bash
# Evaluate the Home Manager profile homelab-nix actually builds for each of
# its hosts, with this checkout standing in for its `dotfiles` input.
#
# Run by .github/workflows/check.yml on every push. Works locally too:
#   ./.github/scripts/check-homelab.sh
#   HOMELAB_FLAKE=git+file:$HOME/code/homelab-nix ./.github/scripts/check-homelab.sh
#
# The NixOS hosts have no standalone configuration here (see flake.nix), so
# this is their only check, and it is the right one: it uses homelab-nix's
# nixpkgs and home-manager, and every module homelab-nix layers over
# homeModules. A change that breaks celes's real profile fails here instead of
# on homelab-nix's next lock bump. Evaluation only — nothing is built.
#
# Hosts are discovered, not listed: any nixosConfiguration with a
# home-manager user `brian` is checked, so a new host is covered on arrival.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.."

homelab="${HOMELAB_FLAKE:-github:bcrescimanno/homelab-nix}"
# git+file, not path: only tracked files (as the flake itself sees them), and
# never the .claude/worktrees checkouts beside them. shallow=1 because CI's
# checkout is shallow, and without it nix refuses ("revCount is not
# available") — homelab-nix's lock never needs this input's revCount.
override=(--override-input dotfiles "git+file:$PWD?shallow=1")

hosts=$(nix eval --raw "${override[@]}" "$homelab#nixosConfigurations" --apply \
  'cs: with builtins; concatStringsSep "\n" (filter
     (n: (cs.${n}.options ? home-manager) && (cs.${n}.config.home-manager.users ? brian))
     (attrNames cs))')

[[ -n "$hosts" ]] || { echo "no homelab-nix host has a home-manager user brian" >&2; exit 1; }

while read -r host; do
  echo "checking homelab-nix#$host (home-manager.users.brian)..."
  nix eval --raw "${override[@]}" \
    "$homelab#nixosConfigurations.\"$host\".config.home-manager.users.brian.home.activationPackage.drvPath" \
    >/dev/null || exit 1
done <<< "$hosts"

echo "all homelab-nix profiles evaluate"
