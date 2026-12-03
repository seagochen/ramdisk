"""Antigravity and Gemini scratch directories on the ramdisk."""
from __future__ import annotations

from . import unit
from .core import (Ctx, Fail, check_one, leftover_dirs, link_one, report_leftovers,
                   require_not_running, require_tmpfs, say, unlink_one)

AGENT = "agy"
MAP = (
    ("agy-cli-conversations", ".gemini/antigravity-cli/conversations"),
    ("agy-cli-brain", ".gemini/antigravity-cli/brain"),
    ("agy-cli-log", ".gemini/antigravity-cli/log"),
    ("agy-cli-crashes", ".gemini/antigravity-cli/crashes"),
    ("agy-cli-presence", ".gemini/antigravity-cli/presence"),
    ("agy-cli-annotations", ".gemini/antigravity-cli/annotations"),
    ("agy-cli-implicit", ".gemini/antigravity-cli/implicit"),
    ("agy-cli-updater", ".gemini/antigravity-cli/updater"),
    ("agy-conversations", ".gemini/antigravity/conversations"),
    ("agy-brain", ".gemini/antigravity/brain"),
    ("agy-log", ".gemini/antigravity/log"),
    ("agy-crashes", ".gemini/antigravity/crashes"),
    ("agy-presence", ".gemini/antigravity/presence"),
    ("agy-annotations", ".gemini/antigravity/annotations"),
    ("agy-daemon", ".gemini/antigravity/daemon"),
    ("agy-cache", ".cache/antigravity"),
    ("gemini-logs", ".gemini/logs"),
)


def _report_leftovers(ctx: Ctx) -> None:
    report_leftovers(*leftover_dirs(ctx.home / rel for _, rel in MAP))


def on(ctx: Ctx) -> None:
    require_tmpfs(ctx, *(ctx.root / name for name, _ in MAP))
    for process in ("agy", "antigravity"):
        require_not_running(ctx, process, process)
    unit.install(ctx)
    for name, rel in MAP:
        link_one(ctx, name, ctx.home / rel)
    ctx.mark_enabled(AGENT)
    if ctx.n.moved and not ctx.dry:
        _report_leftovers(ctx)


def check(ctx: Ctx) -> None:
    require_tmpfs(ctx, *(ctx.root / name for name, _ in MAP))
    for name, rel in MAP:
        check_one(ctx, name, ctx.home / rel)
    unit.check(ctx)
    _report_leftovers(ctx)
    if ctx.n.fail:
        raise Fail(f"RESULT: FAIL ({ctx.n.fail} problem(s))")
    say("RESULT: OK -- all expected Antigravity directories are redirected onto ramdisk")


def off(ctx: Ctx) -> None:
    for process in ("agy", "antigravity"):
        require_not_running(ctx, process, process)
    for name, rel in MAP:
        unlink_one(ctx, name, ctx.home / rel)
    ctx.mark_disabled(AGENT)
