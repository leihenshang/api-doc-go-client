#!/usr/bin/env bash
# 版本号一致性门禁：mygo.json / frontend/package.json / TitleBar.vue 必须同一个版本。
#
# 为什么需要：三处任一漂移都会让用户看到错的版本（0.1.8 时标题栏还是 v0.0.1），
# 而自动更新又依赖这个版本号判断「要不要升级」—— 漂移 = 更新永远不触发。
#
# 迁移前版本源是 wails.json 的 info.productVersion；换 mygo 壳后改为 mygo.json 的 version。
set -euo pipefail
cd "$(dirname "$0")/.."

M=$(grep -oP '"version"\s*:\s*"\K[^"]+' mygo.json | head -1)
P=$(grep -oP '^  "version"\s*:\s*"\K[^"]+' frontend/package.json | head -1)
T=$(grep -oP "APP_VERSION = '\K[^']+" frontend/src/lib/version.ts | sed 's/^v//')

fail=0
[ -n "$M" ] || { echo "mygo.json 缺少 version" >&2; fail=1; }
[ "$M" = "$P" ] || { echo "mygo.json=$M 与 package.json=$P 不一致" >&2; fail=1; }
[ "$M" = "$T" ] || { echo "mygo.json=$M 与 TitleBar.vue=$T 不一致" >&2; fail=1; }
[ "$fail" = 0 ] || { echo "❌ 版本号漂移：改版本请用 scripts/release.sh <版本>" >&2; exit 1; }
echo "版本号一致：v$M"
