#!/usr/bin/env bash
# 出包脚本自检：这里列的每一条都是踩过的坑，回归一次要重装/重打一轮。
# 只做静态断言（读脚本内容），不依赖 Windows 环境，所以能进日常门禁。
set -euo pipefail
cd "$(dirname "$0")/.."

fail=0
bad() { echo "  ✗ $*" >&2; fail=1; }

# 1) 安装包必须由**仓库里的 installer.nsi** + makensis 产出。
#    改用构建工具自动生成的默认模板，
#    丢掉自定义加固：升级前关进程、先静默卸载旧版、记住安装目录、WebView2 未就绪提示。
grep -q 'installer\.nsi' scripts/build-win.ps1 || bad "build-win.ps1 未使用 build/windows/installer/installer.nsi"
grep -q 'Makensis' scripts/build-win.ps1 || bad "build-win.ps1 未调用 makensis（安装包会退回默认模板）"

# 2) 发布构建必须忽略 go.work：本地 share 副本落后时，只有非 workspace 构建才会暴露
grep -q "GOWORK = 'off'" scripts/build-win.ps1 || bad "build-win.ps1 未设置 GOWORK=off"
grep -q 'GOWORK=off' scripts/build-win.sh || bad "build-win.sh 未设置 GOWORK=off"

# 3) 构建必须走 Build-Exe：exe 名、图标注入、windowsgui 都在那里统一
grep -q 'Build-Exe' scripts/build-win.ps1 || bad "build-win.ps1 未走 Build-Exe（exe 名/图标注入会失控）"
grep -q 'Resolve-Rsrc' scripts/build-win.ps1 || bad "build-win.ps1 丢失 Resolve-Rsrc（只查 PATH 会静默产出无图标 exe）"
grep -q 'windowsgui' scripts/build-win.ps1 || bad "build-win.ps1 未带 -H windowsgui（双击会先弹控制台）"

# 7) 安装包的宏库必须是仓库内的 nsis_compat.nsh：
#    wails_tools.nsh 由 wails 生成、从未入库，Wails 移除后已无法获得
grep -q 'nsis_compat\.nsh' build/windows/installer/installer.nsi || bad "installer.nsi 未 include nsis_compat.nsh"
if grep -qE '^[[:space:]]*!include[[:space:]]+"wails_tools\.nsh"' build/windows/installer/installer.nsi; then
  bad "installer.nsi 仍 include wails_tools.nsh（该文件从未入库，已不可用）"
fi

# 4) -clean 只允许出现在第一条构建：它清空 build\bin，后一条带的话会把前一条产物删掉
n_clean=$(grep -v '^[[:space:]]*#' scripts/build-win.ps1 | grep -c -- '-clean' || true)
if [ "${n_clean:-0}" -gt 1 ]; then
  bad "build-win.ps1 有 $n_clean 处 -clean（只允许第一条构建带，否则后一条清掉前一条产物）"
fi

# 5) 安装器必须无条件检查「客户端是否在运行」：
#    只挂在「有旧版可卸载」分支上时，首次安装 / 旧版注册表缺失都不会拦，
#    结果就是覆盖被占用的 exe 失败（W-5 踩过）。
Nsi=build/windows/installer/installer.nsi
grep -q 'Function checkAppRunning' "$Nsi" || bad "installer.nsi 缺少 checkAppRunning（安装时不检测运行中的客户端）"
grep -q 'Call checkAppRunning' "$Nsi" || bad "installer.nsi 的 .onInit 未调用 checkAppRunning"
grep -q 'tasklist' "$Nsi" || bad "installer.nsi 未用 tasklist 检测进程"

# 6) 版本一致性脚本的口径：前端版本看 lib/version.ts
grep -q 'lib/version.ts' scripts/check-versions.sh || bad "check-versions.sh 未读取 frontend/src/lib/version.ts"

if [ "$fail" != 0 ]; then
  echo "❌ 出包脚本自检失败" >&2
  exit 1
fi
echo "出包脚本自检通过（installer.nsi + makensis，GOWORK=off，$n_clean 处 -clean）"
