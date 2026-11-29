#!/bin/bash
# Delete Codex sessions that have not been updated for more than N days (default 7).
# Codex has no retention setting of its own; Claude Code does (cleanupPeriodDays in
# ~/.claude/settings.json), so this script only covers Codex.
#
# "Not updated" means the file's mtime: a rollout-*.jsonl is appended to on every turn, so a
# session that is resumed stays alive. Run daily by codex-session-expire.timer.
#
# Covered paths (sessions/ and shell_snapshots/ live on the ramdisk, see
# setup_ramdisk_for_ai.sh; a reboot already empties them, this handles long uptimes):
#   ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl
#   ~/.codex/archived_sessions/rollout-*.jsonl
#   ~/.codex/shell_snapshots/*.sh
set -euo pipefail

DAYS=7
DRY=0
ONLY_UNIT=0
while (( $# )); do
  case "$1" in
    --days)         DAYS="${2:?--days needs a number}"; shift ;;
    --dry-run)      DRY=1 ;;
    --install-unit) ONLY_UNIT=1 ;;   # install/refresh the service+timer and stop
    -h|--help)
      echo "usage: ${0##*/} [--days N] [--dry-run] [--install-unit]"
      exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done
[[ "$DAYS" =~ ^[0-9]+$ ]] || { echo "--days must be a non-negative integer: $DAYS" >&2; exit 2; }

# Same copy-not-link install as ramdisk-dirs.service (see setup_ramdisk_for_ai.sh).
install_units() {
  local src_dir dst_dir u changed=0
  src_dir="$(dirname -- "$(readlink -f -- "$0")")"
  dst_dir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
  mkdir -p -- "$dst_dir"
  for u in codex-session-expire.service codex-session-expire.timer; do
    if cmp -s "$src_dir/$u" "$dst_dir/$u"; then
      echo "OK   unit up to date: $dst_dir/$u"
    else
      cp -- "$src_dir/$u" "$dst_dir/$u"
      echo "NEW  unit installed/refreshed: $dst_dir/$u"
      changed=1
    fi
  done
  (( changed )) && systemctl --user daemon-reload
  systemctl --user enable --now codex-session-expire.timer
}

if (( ONLY_UNIT )); then
  install_units
  exit 0
fi

expire() {   # <dir> <find name pattern>
  local dir="$1" pat="$2" f n=0
  [[ -d "$dir" ]] || return 0
  # -L: sessions/ and shell_snapshots/ are symlinks into the ramdisk.
  while IFS= read -r -d '' f; do
    if (( DRY )); then echo "DRY  rm ${f/#"$HOME"/"~"}"; else rm -f -- "$f"; fi
    n=$((n + 1))
  done < <(find -L "$dir" -type f -name "$pat" -mmin +"$((DAYS * 1440))" -print0)
  echo "${dir/#"$HOME"/"~"}: $n file(s) older than $DAYS day(s)$( (( DRY )) || echo ' removed')"
  # Drop the YYYY/MM/DD directories the removal emptied (never the top directory itself).
  (( DRY )) || find -L "$dir" -mindepth 1 -type d -empty -delete
}

expire "$HOME/.codex/sessions"          'rollout-*.jsonl'
expire "$HOME/.codex/archived_sessions" 'rollout-*.jsonl'
expire "$HOME/.codex/shell_snapshots"   '*.sh'
