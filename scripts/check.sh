#!/usr/bin/env bash
# 客户端工程门禁（本地与 CI 共用）
#
#   bash scripts/check.sh                # 静态检查 + 单测（带 -race，默认 / CI 用这个）
#   bash scripts/check.sh --smoke        # 加上前端构建 + e2e 冒烟（@smoke，约 30 秒）
#   bash scripts/check.sh --full         # 加上前端构建 + 全量 e2e（排除 @demo，约 3 分钟）
#   bash scripts/check.sh --e2e-ui       # 打开 Playwright UI（交互式，不跑静态检查）
#   bash scripts/check.sh --skip-build   # 与 e2e 模式组合：跳过前端构建（dist 已是最新时用）
#   bash scripts/check.sh --no-race       # 单测不开 -race（更快，仅本地临时用）
#
# e2e 前置：frontend 下装过依赖与浏览器（npm i && npx playwright install chromium）；
# 用例细节见 frontend/e2e/README.md。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

MODE="fast"
SKIP_BUILD=0
# 默认开 -race：collection watcher 与 syncengine 的并发写只有竞态检测能发现。
RACE="-race"
for arg in "$@"; do
  case "$arg" in
  --fast) MODE="fast" ;;
  --smoke) MODE="smoke" ;;
  --full) MODE="full" ;;
  --e2e-ui) MODE="e2e-ui" ;;
  --skip-build) SKIP_BUILD=1 ;;
  --no-race) RACE="" ;;
  -h | --help)
    sed -n '2,13p' "$0"
    exit 0
    ;;
  *)
    echo "未知参数：$arg（可用：--fast / --smoke / --full / --e2e-ui / --skip-build / --no-race）" >&2
    exit 2
    ;;
  esac
done

step() {
  echo
  echo "== $* =="
}

# -race 需要 cgo + C 编译器（Windows 上是 gcc/MinGW）。没装工具链的本地默认降级为不开 race 并提示，
# 而不是在 go test -race 处直接失败（CI 环境有 gcc，仍按默认 -race 跑竞态检测）。
# 显式传 --no-race 时 RACE 已为空，不重复检测。
if [[ -n "$RACE" ]] && [[ "$MODE" != "e2e-ui" ]]; then
  ccfound=""
  for c in gcc cc clang; do
    if command -v "$c" >/dev/null 2>&1; then
      ccfound="$c"
      break
    fi
  done
  if [[ -z "$ccfound" ]]; then
    RACE=""
    echo "⚠️  未检测到 C 编译器（gcc/cc/clang）：本次单测自动跳过 -race（CI 有 gcc，仍会跑竞态检测）。"
  fi
fi

# ---- 静态检查与单测（所有模式都跑，--e2e-ui 除外） ----

if [[ "$MODE" != "e2e-ui" ]]; then
  step "gofmt（列出未格式化文件，有输出即失败）"
  unformatted="$(cd "$ROOT" && gofmt -l cmd internal main.go)"
  if [[ -n "$unformatted" ]]; then
    echo "$unformatted"
    echo "-> 请运行：gofmt -w cmd internal main.go"
    exit 1
  fi

  step "三仓 share 版本一致性（P2-2）"
  bash "$ROOT/scripts/share-version.sh"

  step "静默吞错棘轮（P2-4）"
  bash "$ROOT/scripts/silent-error.sh"

  step "go build"
  (cd "$ROOT" && go build ./...)

  # 免 cgo 是换 mygo 壳的核心收益：这条步骤保证任意机器都能出 linux 二进制，
  # 也顺带守住「谁不小心 import 了需要 cgo 的包」。
  step "go build（CGO_ENABLED=0，验证免 cgo）"
  (cd "$ROOT" && CGO_ENABLED=0 go build -o /dev/null .)

  step "go vet"
  (cd "$ROOT" && go vet ./...)

  step "前端类型检查"
  (cd "$ROOT/frontend" && npm run --silent type-check)

  step "前端 ESLint"
  (cd "$ROOT/frontend" && npm run --silent lint)

  step "i18n key 一致性"
  (cd "$ROOT/frontend" && npm run --silent i18n:check)

  step "出包脚本自检（-clean/-o .exe/GOWORK/编码）"
  bash "$ROOT/scripts/check-build-scripts.sh"

  step "naive-ui 组件导入检查（防控件静默消失）"
  (cd "$ROOT/frontend" && node scripts/check-naive-imports.mjs)

  step "前后端模型契约门禁（type-contract）"
  (cd "$ROOT/frontend" && node scripts/type-contract.mjs)

  step "go test $RACE + 覆盖率门禁（含集合文件层/执行器/e2e 夹具/配置/历史/Cookie 单测）"
  RACE_ARG=""
  if [[ -z "$RACE" ]]; then
    RACE_ARG="--no-race"
  fi
  bash "$ROOT/scripts/cover-check.sh" $RACE_ARG
fi

# ---- e2e（可选模式） ----

build_frontend() {
  if [[ "$SKIP_BUILD" == "1" ]]; then
    echo "（--skip-build：沿用现有 frontend/dist）"
    return
  fi
  step "L2-0 前端构建（e2e 跑的是真实构建产物）"
  (cd "$ROOT/frontend" && npm run --silent build)
}

run_e2e() {
  step "L2 e2e（$*）"
  (cd "$ROOT/frontend" && npx playwright test "$@")
}

case "$MODE" in
e2e-ui)
  step "Playwright UI（退出后手动 Ctrl+C）"
  (cd "$ROOT/frontend" && npx playwright test --ui)
  ;;
smoke)
  build_frontend
  if ! run_e2e --grep @smoke; then
    echo "-> e2e 失败。缺浏览器时先跑：cd frontend && npx playwright install chromium" >&2
    exit 1
  fi
  ;;
full)
  build_frontend
  if ! run_e2e --grep-invert @demo; then
    echo "-> e2e 失败。缺浏览器时先跑：cd frontend && npx playwright install chromium" >&2
    exit 1
  fi
  ;;
esac

echo
echo "✅ 门禁通过（模式：$MODE）"
