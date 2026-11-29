#!/bin/bash
# Point the AI agents' scratch/session paths at the per-user tmpfs, and (re)create the tmpfs
# directories they need. Safe to run repeatedly: after a reboot the symlinks under $HOME survive
# but their targets are gone, so a later run only has to recreate the directories.
#
# Policy (decided 2026-08-12): every path in the table below lives on RAM, and pre-existing
# on-disk data is NOT migrated -- it is renamed aside once, so the agents start with empty
# directories. Nothing is ever deleted here; purge the `*.disk-<stamp>` leftovers by hand once
# you are sure you do not want them.
#
# ⚠️ Do not run this while an agent or the VSCode server is live. `.claude/shell-snapshots`
# holds the snapshot a running Claude Code session sources for every shell command, and
# `.claude/ide` holds its IDE lock files; swapping those directories underneath a running
# session breaks it. The clean moment is right after login -- which is what
# ramdisk-dirs.service is for.
#
# Companion: check_ramdisk_for_ai.sh verifies the result (and catches an app update that
# clobbered a symlink back into a real directory).
set -euo pipefail

R="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/ramdisk"
STAMP="$(date +%Y%m%d-%H%M%S)"
DRY=0
ONLY_UNIT=0
for arg in "$@"; do
  case "$arg" in
    --dry-run)     DRY=1 ;;
    --install-unit) ONLY_UNIT=1 ;;   # install/refresh the systemd unit and stop (touches no agent path)
    -h|--help)
      echo "usage: ${0##*/} [--dry-run] [--install-unit]"
      exit 0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

# The systemd unit that runs this script at login. The canonical copy lives beside this script;
# a real COPY (not a symlink) is installed into the unit search path, so moving or renaming the
# canonical file can never leave systemd with a dangling link. The cost of a copy is drift, and
# it is paid off here: every run compares the two and refreshes the copy, and
# check_ramdisk_for_ai.sh §4 reports a copy that differs from the canonical file.
UNIT_SRC="$(dirname -- "$(readlink -f -- "$0")")/ramdisk-dirs.service"
UNIT_DST="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/ramdisk-dirs.service"

# ramdisk directory  ->  the path that should point at it.
# This table is the source of the layout; the only other copy of these 35 names is
# check_ramdisk_for_ai.sh's EXPECTED_SUBDIRS, so keep the two in step.
# Entries marked "(absent today)" have no counterpart on disk yet -- the symlink is created
# anyway so that if a future version starts writing there, it lands on RAM rather than the SSD.
MAP=(
  "claude-projects:$HOME/.claude/projects"
  "claude-shell-snapshots:$HOME/.claude/shell-snapshots"
  "claude-sessions:$HOME/.claude/sessions"
  "claude-ide:$HOME/.claude/ide"
  "claude-session-env:$HOME/.claude/session-env"
  "claude-file-history:$HOME/.claude/file-history"
  "claude-backups:$HOME/.claude/backups"
  "claude-state:$HOME/.claude/state"                         # (absent today)
  "codex-sessions:$HOME/.codex/sessions"
  "codex-cache:$HOME/.codex/cache"
  "codex-tmp:$HOME/.codex/tmp"
  "codex-generated-images:$HOME/.codex/generated-images"      # (absent today)
  "codex-state:$HOME/.codex/state"                            # (absent today)
  "codex-logs:$HOME/.codex/logs"                              # (absent today; see NOTE below)
  "codex-thread-history:$HOME/.codex/thread-history"           # (absent today)
  "codex-shell-snapshots:$HOME/.codex/shell_snapshots"
  "codex-generated-images:$HOME/.codex/generated_images"      # same dir as generated-images
  "agy-cli-conversations:$HOME/.gemini/antigravity-cli/conversations"
  "agy-cli-brain:$HOME/.gemini/antigravity-cli/brain"
  "agy-cli-log:$HOME/.gemini/antigravity-cli/log"
  "agy-cli-crashes:$HOME/.gemini/antigravity-cli/crashes"
  "agy-cli-presence:$HOME/.gemini/antigravity-cli/presence"
  "agy-cli-annotations:$HOME/.gemini/antigravity-cli/annotations"
  "agy-cli-implicit:$HOME/.gemini/antigravity-cli/implicit"
  "agy-cli-updater:$HOME/.gemini/antigravity-cli/updater"
  "agy-conversations:$HOME/.gemini/antigravity/conversations"
  "agy-brain:$HOME/.gemini/antigravity/brain"
  "agy-log:$HOME/.gemini/antigravity/log"
  "agy-crashes:$HOME/.gemini/antigravity/crashes"
  "agy-presence:$HOME/.gemini/antigravity/presence"
  "agy-annotations:$HOME/.gemini/antigravity/annotations"
  "agy-daemon:$HOME/.gemini/antigravity/daemon"
  "agy-cache:$HOME/.cache/antigravity"
  "gemini-logs:$HOME/.gemini/logs"
  "claude-mcp-logs:$HOME/.cache/claude-cli-nodejs"
  "vscode-logs:$HOME/.vscode-server/data/logs"
)
# NOTE: agy's cache/ dirs (~/.gemini/antigravity-cli/cache holds onboarding.json and
# default_project_id.txt) and auth/settings files stay on disk on purpose.
# NOTE: codex also keeps versioned single FILES at the top of ~/.codex (history.jsonl,
# logs_2.sqlite*, state_5.sqlite*, thread_history_1.sqlite). Those were symlinked by hand into
# codex-state / codex-logs / codex-thread-history; this script does not create file links (a
# versioned name breaks on the next bump, e.g. logs_3.sqlite), it only recreates the parent
# directories above so the existing links keep resolving after a reboot.

say()  { printf '%s\n' "$*"; }
act()  { if (( DRY )); then say "DRY  $*"; else "$@"; fi }

n_ok=0 n_new=0 n_moved=0 n_skip=0

link_one() {
  local name="$1" target="$2" rd="$R/$1" label="${2/#$HOME/~}" cur
  act mkdir -p "$rd"

  if [[ -L "$target" ]]; then
    cur="$(readlink -- "$target")"
    if [[ "$cur" == "$rd" ]]; then
      say "OK   $label -> $rd"; n_ok=$((n_ok + 1)); return 0
    fi
    # Someone else's symlink: report and leave it. Silently retargeting a link we did not create
    # is how you lose data you did not know was elsewhere.
    say "SKIP $label is a symlink to $cur (not ours) -- left alone"; n_skip=$((n_skip + 1)); return 0
  fi

  if [[ -e "$target" ]]; then
    # Discard policy: rename aside rather than migrate or delete.
    act mv -- "$target" "$target.disk-$STAMP"
    say "MOVE $label -> ${label}.disk-$STAMP (on-disk data kept, not migrated)"
    n_moved=$((n_moved + 1))
  fi

  act mkdir -p "$(dirname -- "$target")"
  act ln -s -- "$rd" "$target"
  say "NEW  $label -> $rd"; n_new=$((n_new + 1))
}

install_unit() {
  if [[ ! -f "$UNIT_SRC" ]]; then
    say "SKIP unit source missing: $UNIT_SRC"
    return 0
  fi
  # An older setup linked the unit instead of copying it. Replace the link so that from here on
  # systemd reads a file of its own, independent of where the canonical copy lives.
  local was_link=0
  if [[ -L "$UNIT_DST" ]]; then
    act rm -f -- "$UNIT_DST"
    say "MOVE unit was a symlink -- replacing it with a real copy"
    was_link=1
  fi
  # cmp would follow a symlink we only *pretended* to remove (--dry-run), so a link always
  # means "install", never "up to date".
  if (( ! was_link )) && cmp -s "$UNIT_SRC" "$UNIT_DST"; then
    say "OK   unit up to date: $UNIT_DST"
    return 0
  fi
  act mkdir -p "$(dirname -- "$UNIT_DST")"
  act cp -- "$UNIT_SRC" "$UNIT_DST"
  say "NEW  unit installed/refreshed: $UNIT_DST"
  if [[ -n "${INVOCATION_ID:-}" ]]; then
    # We are running AS that unit. Reloading the manager from inside its own job is asking for
    # trouble, and it is not needed: the refreshed file is read at the next login anyway.
    say "     (running under systemd -- daemon-reload skipped, effective next login)"
  else
    act systemctl --user daemon-reload
    # reenable, not enable: it recreates the install symlinks, so a wants/ entry left over from
    # the old link-based setup starts pointing at the copy.
    act systemctl --user reenable ramdisk-dirs.service
  fi
}

if (( DRY )); then
  say "== dry run: nothing will be changed =="
fi
say "ramdisk root: $R"

install_unit
if (( ONLY_UNIT )); then
  say ""
  say "--install-unit: stopping here, no agent path was touched"
  exit 0
fi

for entry in "${MAP[@]}"; do
  link_one "${entry%%:*}" "${entry#*:}"
done

say ""
say "already linked: $n_ok   new links: $n_new   moved aside: $n_moved   skipped: $n_skip"
if (( n_moved > 0 && ! DRY )); then
  say ""
  say "Renamed-aside copies are still on disk. Review, then purge with:"
  say "  ls -d \$HOME/.claude/*.disk-* \$HOME/.codex/*.disk-* \$HOME/.cache/*.disk-* \\"
  say "        \$HOME/.gemini/*.disk-* \$HOME/.gemini/antigravity*/*.disk-* \\"
  say "        \$HOME/.vscode-server/data/*.disk-* 2>/dev/null"
fi
