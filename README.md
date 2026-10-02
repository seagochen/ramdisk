# ramdisk — AI agent 路径转 tmpfs

把 Claude / Codex / VSCode 的 scratch、session、日志目录指向 per-user tmpfs
（`/run/user/$UID/ramdisk`），减少 SSD 写入。共 19 个路径（18 个 ramdisk 目录）。

| 文件 | 作用 |
|------|------|
| `setup_ramdisk_for_ai.sh` | 建立 tmpfs 目录与符号链接（⏰ 每次登录由 systemd 触发） |
| `check_ramdisk_for_ai.sh` | 只读校验：确认路径真的落在 tmpfs，而非静默回落磁盘 |
| `ramdisk-dirs.service` | systemd user unit 的**权威副本**，由上面的脚本安装 |

## ⚠️ 不要在 agent 运行时执行 setup

`.claude/shell-snapshots` 存着运行中的 Claude Code session 每条命令都要 source 的快照，
`.claude/ide` 存着 IDE 锁文件。在 session 活着的时候换掉这两个目录会直接弄坏它。
干净的时机就是刚登录时——这正是 `ramdisk-dirs.service` 存在的理由。

先看要做什么，再决定跑不跑：

```bash
./setup_ramdisk_for_ai.sh --dry-run
./check_ramdisk_for_ai.sh          # 随时可跑，只读
```

## 行为约定

- **可重复执行**：重启后 `$HOME` 下的符号链接还在但目标没了，再跑一次只是重建目录
- **不迁移数据**：已存在的磁盘目录会被改名为 `*.disk-<时间戳>` 让到一边，agent 从空目录开始
- **从不删除**：`.disk-*` 残留确认不要之后自己手动清

## unit 安装

脚本会把同目录的 `ramdisk-dirs.service` 拷到 `~/.config/systemd/user/`，内容一致时跳过。
unit 里 `ExecStart` 写的是 `%h/projects/scripts/ramdisk/setup_ramdisk_for_ai.sh`——
**移动本目录后必须同步改这个路径**，然后重跑脚本安装新副本并 `daemon-reload`。
