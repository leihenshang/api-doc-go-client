#!/usr/bin/env bash
# 启动 mygo dev（前端 vite + Go 应用 + 文件监听）。
# 用法：./scripts/dev.sh [mygo dev 的参数]
#
# 为什么不再自己做进程组清理：
#   旧版 `wails dev` 在 Windows 上收尾不可靠，所以外面套了一层 trap + `kill -TERM -$$`。
#   但 `-$$` 杀的是**脚本自己的**进程组，脚本收到 TERM 会再次触发 trap → 无限循环
#   （现象：刷屏的「结束 dev 进程组…」，最后 SIGKILL 到整个组，应用侧报段错误）。
#   mygo 的 CLI 是 Go 程序，自己监听 SIGINT/SIGTERM 并结束它拉起的 devCommand（vite），
#   所以这里直接 exec，让信号直达 CLI —— 少一层包装就少一类死循环。
set -uo pipefail
cd "$(dirname "$0")/.."

if ! command -v mygo >/dev/null 2>&1; then
  echo "找不到 mygo：go install github.com/egoist/mygo/cmd/mygo@v0.11.1" >&2
  exit 1
fi

echo "[dev] 启动 mygo dev $*"
exec mygo dev "$@"
