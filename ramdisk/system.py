"""The ramdisk itself: the per-user tmpfs, its size, and the login unit that rebuilds it.

Size: the tmpfs is /run/user/<uid>, mounted by systemd-logind with RuntimeDirectorySize
(default 10% of RAM). `size` writes a logind drop-in, which applies from the next login, and
also remounts the live tmpfs so the new size takes effect immediately.
"""
from __future__ import annotations

import os
import re
import traceback
from pathlib import Path

from . import agy, claude, codex, unit
from .core import AGENTS, Ctx, Fail, Tally, is_empty_dir, require_tmpfs, say

DROPIN = Path("/etc/systemd/logind.conf.d/50-ramdisk.conf")
LEGACY_DROPIN = DROPIN.with_name("50-ramdisk-ai.conf")  # earlier name


def _dropins() -> list[Path]:
    return [d for d in (DROPIN, LEGACY_DROPIN) if d.is_file()]


def codex_home(ctx: Ctx, *, from_environment: bool = False) -> Path:
    default = ctx.home / ".codex"
    try:
        saved = ctx.marker("codex").read_text().splitlines()
    except FileNotFoundError:
        saved = []
    registered = Path(saved[0]) if saved and saved[0] else None
    if registered is None and ctx.enabled("standalone"):
        registered = default
    requested = os.environ.get("CODEX_HOME") if from_environment else None
    if requested:
        home = Path(requested).resolve()
        if registered is not None and home != registered.resolve():
            raise Fail(f"FAIL Codex ramdisk is registered for {registered}; "
                       "unset CODEX_HOME and run ramdisk codex off before switching")
        return home
    return registered or default


def migrate_standalone(ctx: Ctx) -> None:
    if not ctx.enabled("standalone"):
        return
    for agent in AGENTS:
        if not ctx.enabled(agent):
            ctx.mark_enabled(agent, f"{ctx.home / '.codex'}\n" if agent == "codex" else "")
    ctx.mark_disabled("standalone")


def run_agent(ctx: Ctx, agent: str, command: str, *, from_environment: bool = False) -> None:
    ctx.n = Tally()
    if agent == "codex":
        getattr(codex, command)(ctx, codex_home(ctx, from_environment=from_environment))
    else:
        getattr({"claude": claude, "agy": agy}[agent], command)(ctx)


def _disk_usage(path: Path) -> int:
    """Bytes allocated under path, like du -s."""
    total = 0
    for top, dirs, files in os.walk(path):
        for name in dirs + files:
            try:
                total += os.lstat(os.path.join(top, name)).st_blocks * 512
            except OSError:
                pass
    return total


def _human(n: float) -> str:
    for unit_ in "BKMG":
        if n < 1024 or unit_ == "G":
            return f"{n:.0f}{unit_}" if unit_ == "B" else f"{n:.1f}{unit_}"
        n /= 1024
    return str(n)


def status(ctx: Ctx) -> None:
    try:
        require_tmpfs(ctx)
    except Fail as failure:
        say(str(failure))
        ctx.n.fail += 1
    else:
        st = os.statvfs(ctx.run_dir)
        mib = 1024 * 1024
        size = st.f_blocks * st.f_frsize // mib
        used = (st.f_blocks - st.f_bfree) * st.f_frsize // mib
        avail = st.f_bavail * st.f_frsize // mib
        pct = used * 100 // size if size else 0
        say(f"OK   {ctx.run_dir} is tmpfs: {size}M total, {used}M used ({pct}%), {avail}M free")
        if pct >= 80:
            say(f"WARN tmpfs is {pct}% full -- writes fail with ENOSPC when it fills; purge old")
            say(f"     transcripts under {ctx.root}, or ramdisk size <bigger>")
    for d in _dropins():
        lines = [l for l in d.read_text().splitlines() if l.startswith("RuntimeDirectorySize")]
        say(f"INFO size configured in {d}: {lines[0] if lines else '?'}")
    if not _dropins():
        say("INFO size: logind default (RuntimeDirectorySize=10%)")
    if LEGACY_DROPIN.is_file():
        say(f"WARN old drop-in name -- rerun `ramdisk size <S>` (it replaces {LEGACY_DROPIN.name})")
    if ctx.root.is_dir() and not ctx.n.fail:
        say(f"OK   ramdisk root {ctx.root} exists ({_human(_disk_usage(ctx.root))})")
    elif not ctx.root.exists() and not ctx.root.is_symlink():
        say(f"INFO ramdisk root {ctx.root} does not exist yet")
    legacy = ctx.enabled("standalone")
    if legacy or any(ctx.enabled(a) for a in AGENTS):
        unit.check(ctx)
    elif unit.is_installed():
        say(f"INFO login unit installed (no agent is on, so it only recreates {ctx.root})")
    else:
        say("INFO login unit not installed (fine: no agent is on)")
    for a in AGENTS:
        say(f"ON   {a}  (details: ramdisk {a} check)" if legacy or ctx.enabled(a) else f"OFF  {a}")
    if ctx.n.fail:
        raise Fail()


def on(ctx: Ctx) -> None:
    require_tmpfs(ctx)
    ctx.mkdir(ctx.root, private=True)
    say(f"OK   ramdisk root: {ctx.root}")
    unit.install(ctx)
    say("next: ramdisk claude on / codex on / agy on")


def login(ctx: Ctx) -> None:
    """What the login unit runs. One agent's problem never stops the others; the unit's exit
    status still reports it."""
    require_tmpfs(ctx)
    ctx.mkdir(ctx.root, private=True)
    legacy = ctx.enabled("standalone")
    migrate_standalone(ctx)
    failed = False
    for a in AGENTS:
        if not (legacy or ctx.enabled(a)):
            continue
        try:
            say(f"---- {a}: on ----")
            run_agent(ctx, a, "on")
        except Fail as failure:
            if str(failure):
                say(str(failure))
            failed = True
        except Exception:
            say(f"FAIL {a}: unexpected error")
            say(traceback.format_exc().rstrip())
            failed = True
    if failed:
        raise Fail()


def off(ctx: Ctx) -> None:
    legacy = ctx.enabled("standalone")
    migrate_standalone(ctx)
    for a in AGENTS:
        if legacy or ctx.enabled(a):
            run_agent(ctx, a, "off")
    say()
    unit.uninstall(ctx)
    if ctx.root.is_dir():
        if is_empty_dir(ctx.root):
            if not ctx._dry("rmdir", ctx.root):
                ctx.root.rmdir()
            say(f"GONE {ctx.root}")
        else:
            left = " ".join(sorted(p.name for p in ctx.root.iterdir()))
            say(f"WARN {ctx.root} is not empty (left by hand?) -- not removed: {left}")
    if _dropins():
        say("INFO size drop-in kept; 'ramdisk size default' removes it")


def _size_value(size: str | None) -> str | None:
    """A valid tmpfs size limit, or None. tmpfs reads size=0 as "no limit", so 0 is refused."""
    match = re.fullmatch(r"(\d+)(%|[KMG])", size or "")
    if not match:
        return None
    number, suffix = int(match[1]), match[2]
    if number == 0 or (suffix == "%" and number > 100):
        return None
    return size


def set_size(ctx: Ctx, size: str | None) -> None:
    if size == "default":
        for d in _dropins():
            ctx.run("sudo", "rm", "-f", d)
        value = "10%"
        persistence = "drop-in removed; logind default from the next login"
    elif value := _size_value(size):
        ctx.run("sudo", "mkdir", "-p", DROPIN.parent)
        text = f"# written by `ramdisk size`\n[Login]\nRuntimeDirectorySize={value}\n"
        ctx.run("sudo", "tee", DROPIN, input=text)
        if LEGACY_DROPIN.is_file():
            ctx.run("sudo", "rm", "-f", LEGACY_DROPIN)
        persistence = f"persistent via {DROPIN}"
    else:
        raise Fail("usage: ramdisk size <10%|4G|4096M|default>\n"
                   "       (a percentage from 1% to 100%, or a positive size in K, M or G)",
                   code=2)
    # logind reads the drop-in at the next login; remount so the change is live now as well.
    # Shrinking below what is in use fails, which leaves the old size in place -- harmless.
    if ctx.run("sudo", "mount", "-o", f"remount,size={value}", ctx.run_dir, check=False):
        say(f"NEW  size {value} (live now; {persistence})")
    else:
        say(f"WARN remount failed (more data in use than {value}?) -- applies from the next login")
