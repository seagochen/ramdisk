#!/bin/bash
# Verify that the AI-agent files setup_ramdisk_for_ai.sh is supposed to
# redirect onto the per-user tmpfs are actually living there, not silently
# falling back to disk (e.g. because ramdisk-dirs.service never ran, or a
# symlink got clobbered by an app reinstall).
set -uo pipefail

R="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/ramdisk"

# Same directories setup_ramdisk_for_ai.sh creates under $R.
EXPECTED_SUBDIRS=(
  claude-projects claude-shell-snapshots claude-sessions claude-ide
  claude-session-env claude-file-history claude-backups claude-state claude-mcp-logs
  codex-sessions codex-cache codex-tmp codex-generated-images codex-state codex-logs codex-thread-history
  codex-shell-snapshots
  agy-cli-conversations agy-cli-brain agy-cli-log agy-cli-crashes
  agy-cli-presence agy-cli-annotations agy-cli-implicit agy-cli-updater
  agy-conversations agy-brain agy-log agy-crashes
  agy-presence agy-annotations agy-daemon agy-cache gemini-logs
  vscode-logs
)

# Known symlink locations that should point into $R.
AGENT_LINK_DIRS=(
  "$HOME/.claude"
  "$HOME/.codex"
  "$HOME/.gemini/antigravity-cli"
  "$HOME/.gemini/antigravity"
)
# Single links checked by name (their parent dir holds unrelated entries we must not scan).
AGENT_LINK_FILES=(
  "$HOME/.cache/claude-cli-nodejs"
  "$HOME/.cache/antigravity"
  "$HOME/.gemini/logs"
  "$HOME/.vscode-server/data/logs"
)

fail=0
warn=0

echo "== 1. tmpfs backing =="
fstype=$(findmnt -no FSTYPE --target "$R" 2>/dev/null)
if [[ "$fstype" == "tmpfs" ]]; then
  echo "OK   $R is backed by tmpfs"
else
  echo "FAIL $R is NOT on tmpfs (fstype=${fstype:-unknown}) -- ramdisk protection is not active"
  fail=1
fi

echo
echo "== 2. expected ramdisk subdirectories =="
missing_dirs=0
for sub in "${EXPECTED_SUBDIRS[@]}"; do
  if [[ ! -d "$R/$sub" ]]; then
    echo "FAIL $R/$sub missing"
    missing_dirs=1
  fi
done
if [[ "$missing_dirs" -eq 0 ]]; then
  echo "OK   all ${#EXPECTED_SUBDIRS[@]} expected subdirectories exist"
else
  echo "  -> run: $(dirname "$0")/setup_ramdisk_for_ai.sh"
  fail=1
fi

echo
echo "== 3. agent symlinks resolve into ramdisk =="
found_any=0
check_link() {
  local link="$1"
  local raw_target resolved parent label
  raw_target=$(readlink -- "$link") || return
  label="${link/#$HOME/~}"
  found_any=1

  # Relative symlinks (e.g. ~/.gemini/antigravity-cli/cli.log -> log/cli-*.log) are valid
  # when they resolve inside $R through a redirected sibling directory.
  if [[ "$raw_target" != /* ]]; then
    resolved=$(readlink -m -- "$link")
    case "$resolved" in
      "$R"/*)
        echo "OK   $label -> $raw_target (resolves to $resolved)"
        return
        ;;
    esac
  fi

  case "$raw_target" in
    "$R"/*) ;;
    *)
      echo "FAIL $label -> $raw_target (does not point into $R)"
      fail=1
      return
      ;;
  esac

  if [[ "$(dirname -- "$raw_target")" == "$R" ]]; then
    # top-level dir symlink (e.g. .claude/sessions -> $R/claude-sessions):
    # init script guarantees this directory exists.
    if [[ -d "$raw_target" ]]; then
      echo "OK   $label -> $raw_target"
    else
      echo "FAIL $label -> $raw_target (target directory missing)"
      fail=1
    fi
  else
    # file nested inside a ramdisk subdir (e.g. .codex/history.jsonl):
    # only the subdir needs to exist; the file itself may not have been
    # (re)written yet since the last ramdisk reset.
    parent=$(dirname -- "$raw_target")
    if [[ -d "$parent" ]]; then
      if [[ -e "$raw_target" ]]; then
        echo "OK   $label -> $raw_target"
      else
        echo "OK   $label -> $raw_target (not yet written, parent dir present)"
      fi
    else
      echo "FAIL $label -> $raw_target (parent dir $parent missing)"
      fail=1
    fi
  fi
}

for base in "${AGENT_LINK_DIRS[@]}"; do
  [[ -d "$base" ]] || continue
  while IFS= read -r -d '' link; do
    check_link "$link"
  done < <(find "$base" -maxdepth 1 -type l -print0 2>/dev/null)
done
for link in "${AGENT_LINK_FILES[@]}"; do
  [[ -L "$link" ]] && check_link "$link"
done

if [[ "$found_any" -eq 0 ]]; then
  echo "WARN no agent symlinks found at all -- nothing is actually redirected onto the"
  echo "     ramdisk, so every agent write still lands on disk"
  echo "     -> run: $(dirname "$0")/setup_ramdisk_for_ai.sh   (--dry-run first)"
  echo "        NOT while an agent/VSCode is live: it swaps .claude/shell-snapshots and"
  echo "        .claude/ide, which a running session holds. Logging out and back in does it"
  echo "        via ramdisk-dirs.service."
  warn=1
fi

echo
echo "== 4. auto-recreation on login/boot =="
# is-enabled fails both when the unit is disabled AND when it does not exist, which used to
# report a never-installed unit as "not enabled" -- two very different repairs. Separate them.
if systemctl --user is-enabled ramdisk-dirs.service &>/dev/null; then
  echo "OK   ramdisk-dirs.service is enabled"
elif ! systemctl --user cat ramdisk-dirs.service &>/dev/null; then
  echo "WARN ramdisk-dirs.service does not exist -- the unit file was never installed,"
  echo "     so nothing recreates the ramdisk dirs after reboot"
  echo "     -> install ~/.config/systemd/user/ramdisk-dirs.service, then:"
  echo "        systemctl --user daemon-reload && systemctl --user enable ramdisk-dirs.service"
  warn=1
else
  echo "WARN ramdisk-dirs.service exists but is not enabled -- ramdisk dirs won't be"
  echo "     recreated automatically after reboot"
  echo "     -> systemctl --user enable ramdisk-dirs.service"
  warn=1
fi

echo
if [[ "$fail" -ne 0 ]]; then
  echo "RESULT: FAIL"
  exit 1
elif [[ "$warn" -ne 0 ]]; then
  echo "RESULT: WARN"
  exit 0
else
  echo "RESULT: OK -- all agent files are redirected onto ramdisk"
  exit 0
fi
