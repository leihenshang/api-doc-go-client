<#
.SYNOPSIS
  Windows 安装包（NSIS）构建脚本 —— 对应 Linux 侧的 scripts/build-deb.sh。

.DESCRIPTION
  一条命令完成：go build（mygo 壳 exe）→（可选）rsrc 注入图标/清单 → makensis 打包。

  与迁移前的区别：不再调用 `wails build`。原来那一步同时负责三件事，现在各自有了替代：
    1. 构建 exe（含 windowsgui 子系统）      → go build -ldflags "-H windowsgui"
    2. exe 的图标 / 清单资源                  → rsrc 生成 rsrc.syso（可选，见 -NoIcon）
    3. wails_tools.nsh（NSIS 宏库）           → 仓库内 build/windows/installer/nsis_compat.nsh
  WebView2 引导器不再捆绑（2MB 二进制 + 离线必失败），改由安装后的注册表检测给出指引。

  安装包本身仍由本脚本直接调 makensis 产出 installer.nsi，保留全部定制：
    正式版/开发版并存（不同 ProductName / 目录 / 卸载键）、升级前静默卸载旧版、
    machine（Program Files，UAC）/ user（%LOCALAPPDATA%\Programs，免提权）两种安装范围。

.EXAMPLE
  ./scripts/build-win.ps1                        # amd64，仅正式版
  ./scripts/build-win.ps1 -Dev                   # 正式版 + 开发版（可并存安装）
  ./scripts/build-win.ps1 -Version 1.2.3
  ./scripts/build-win.ps1 -Arch arm64
  ./scripts/build-win.ps1 -InstallScope user     # 装到 %LOCALAPPDATA%\Programs，免管理员
  ./scripts/build-win.ps1 -SkipBuild             # 复用 build\bin 下已有 exe，只重打安装包
  ./scripts/build-win.ps1 -SkipFrontend          # 复用 frontend\dist（默认会先 npm run build）
  ./scripts/build-win.ps1 -NoIcon                # 跳过 rsrc（离线 / 未安装时）
#>
[CmdletBinding()]
param(
  [ValidateSet('amd64', 'arm64')]
  [string]$Arch = 'amd64',

  # 版本号：显式 -Version > mygo.json 的 version > 0.0.0-dev
  [string]$Version = '',

  # 同时产出开发版安装包（与正式版不同产品名/安装目录/卸载键，可并存）
  [switch]$Dev,

  # machine = Program Files（需管理员，默认）；user = %LOCALAPPDATA%\Programs（免提权）
  [ValidateSet('machine', 'user')]
  [string]$InstallScope = 'machine',

  # 复用 build\bin 下已有的 exe，跳过编译
  [switch]$SkipBuild,

  # 跳过前端构建（默认会先跑 npm --prefix frontend run build）
  [switch]$SkipFrontend,

  # 跳过 rsrc（exe 将没有图标/清单资源；安装包与快捷方式仍有图标）
  [switch]$NoIcon
)

# 用 Continue 而非 Stop：原生命令（go / makensis）把进度写进 stderr 时，
# Stop 模式会当成终止错误，把后面的收尾步骤打断（dev.ps1 里踩过同一个坑）。
$ErrorActionPreference = 'Continue'

# 刻意不设 Set-StrictMode：严格模式会被子作用域继承，而本脚本调用的只是
# 工具链 shim（npm.ps1 / rsrc / makensis）。以 version-fox 的 npm.ps1 为例，它内部读
# $MyInvocation.Statement —— 该属性 PS 5.1 根本没有，StrictMode 下直接抛
# PropertyNotFoundStrict，表现为「npm 一行没跑就退出码 1」。
# 需要严格性的地方（如变量是否赋值）已用显式初始化代替。


$Root = Split-Path -Parent $PSScriptRoot

# 发布构建必须用 go.mod 锁定的 share 版本，不受开发者本地 go.work 影响：
# 本地 share 副本落后时，会出现「Linux 能编、Windows 报字段不存在」这类差异。
$env:GOWORK = 'off'
Write-Host '[build-win] GOWORK=off（使用 go.mod 锁定的 api-doc-go-share 版本）' -ForegroundColor DarkGray
Set-Location $Root

$BinDir = Join-Path $Root 'build\bin'
$NsisDir = Join-Path $Root 'build\windows\installer'
$InstallerNsi = Join-Path $NsisDir 'installer.nsi'
$CompatNsh = Join-Path $NsisDir 'nsis_compat.nsh'
$IconProd = Join-Path $Root 'build\windows\icon.ico'
$IconDev = Join-Path $Root 'build\windows\icon-dev.ico'

# ---- 0) 工具与版本号 ----

function Assert-Tool {
  param([string]$Name, [string]$Hint)
  if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
    throw "缺少 $Name。$Hint"
  }
}

<#
  定位 makensis.exe。
  NSIS 安装包默认**不**勾选「Add installation dir to PATH」，于是：
    - 即使装了 NSIS，PowerShell 的 Get-Command 也找不到 makensis；
    - 重开终端也没用（PATH 里根本没有它）。
  所以先认 PATH，再回落到官方默认安装目录（x86 优先，与安装包一致）。
#>
function Resolve-Makensis {
  $cmd = Get-Command 'makensis' -ErrorAction SilentlyContinue
  if ($cmd) { return $cmd.Source }

  $candidates = @()
  foreach ($vf in 'ProgramFiles(x86)', 'ProgramFiles') {
    $dir = [Environment]::GetEnvironmentVariable($vf)
    if ($dir) { $candidates += (Join-Path $dir 'NSIS\makensis.exe') }
  }
  foreach ($c in $candidates) {
    if (Test-Path $c) { return $c }
  }
  return $null
}

$script:Makensis = Resolve-Makensis
if (-not $script:Makensis) {
  throw "找不到 makensis.exe。安装 NSIS（https://nsis.sourceforge.io/Download）后把它加进 PATH，或确认它装在默认目录（如 ${env:ProgramFiles(x86)}\NSIS\）。"
}
Write-Host "makensis = $script:Makensis" -ForegroundColor DarkGray

if (-not $SkipBuild) {
  Assert-Tool -Name 'go' -Hint '安装 Go 1.27.3+ 并确保它在 PATH 里'
}

if (-not $Version) {
  try {
    $cfg = Get-Content (Join-Path $Root 'mygo.json') -Raw | ConvertFrom-Json
    $Version = $cfg.version
  } catch {
    $Version = $null
  }
}
if (-not $Version) { $Version = '0.0.0-dev' }

# NSIS 的 VIProductVersion 要「三段数字」：去掉 -dev 这类后缀，再校验
$NsisVersion = ($Version -replace '-.*$', '')
if ($NsisVersion -notmatch '^\d+\.\d+\.\d+$') {
  throw "版本号 '$Version' 不是 x.y.z 形式（去后缀后为 '$NsisVersion'）：NSIS 的 VIProductVersion 只接受三段数字。"
}

Write-Host "架构=$Arch  版本=$NsisVersion  安装范围=$InstallScope  开发版=$([bool]$Dev)" -ForegroundColor Cyan

# ---- 1) 构建 exe ----

# rsrc 用来把图标与清单写进 exe（go build 会自动收集包目录下的 *.syso）。
# 注意：它的产物落在 %USERPROFILE%\go\bin，通常**不在 PATH** —— 只查 PATH 会静默降级成
# 「exe 无图标」（资源管理器与快捷方式显示空白图标），所以这里多查两处 GOPATH\bin。
function Resolve-Rsrc {
  $cmd = Get-Command 'rsrc' -ErrorAction SilentlyContinue
  if ($cmd) { return $cmd.Source }

  $candidates = @()
  try {
    $gp = (& go env GOPATH 2>$null)
    if ($gp) { $candidates += (Join-Path $gp.Trim() 'bin\rsrc.exe') }
  } catch { }
  if ($env:USERPROFILE) {
    $candidates += (Join-Path $env:USERPROFILE 'go\bin\rsrc.exe')
  }
  foreach ($c in $candidates) {
    if ($c -and (Test-Path $c)) { return $c }
  }
  return $null
}

# 返回是否真的把图标嵌进了 exe（供最后汇总），构建失败则抛错
function Build-Exe {
  param(
    [Parameter(Mandatory)][string]$OutFile,
    [Parameter(Mandatory)][string]$Tags,
    [string]$Icon
  )

  $syso = Join-Path $Root 'rsrc.syso'
  $useIcon = -not $NoIcon
  if ($useIcon) {
    # 图标是发布必需项：缺一节就 throw，不再静默降级成「无图标 exe」。
    # 之前是长表达式 + 静默 false，最后只看到汇总里的「未嵌入」，无从定位。
    if (-not $Icon) { throw '未指定 -Icon（明确不想要图标请加 -NoIcon）' }
    if (-not (Test-Path $Icon)) { throw "图标文件不存在：$Icon" }
    if (-not $script:Rsrc) { throw 'rsrc 不可用：go install github.com/akavel/rsrc@latest' }

    # 只注入图标、不注入 manifest：
    #   build\windows\wails.exe.manifest 是 Wails 的**未渲染模板**（name 是
    #   com.wails.{{.Name}}、version 是 {{.Info.ProductVersion}}.0），直接打包进去会
    #   让 Windows 判为非法清单，启动时报
    #   「side-by-side configuration is incorrect」。
    #   DPI 感知不需要它：mygo 启动时自己调 SetProcessDpiAwarenessContext(PerMonitorV2)
    #   （internal/windows/app.go）。
    #
    # 不加管道、只重定向 stdout：管道会让 $LASTEXITCODE 的取值变得不可靠，
    # 而这里必须拿到 rsrc 的真实退出码。
    & $script:Rsrc -arch $Arch -ico $Icon -o $syso > $null
    $rsrcCode = $LASTEXITCODE
    if ($rsrcCode -ne 0) { throw "rsrc 失败（退出码 $rsrcCode）：$Icon" }
    if (-not (Test-Path $syso)) { throw "rsrc 未生成 $syso" }
    Write-Host ("  图标资源已生成：rsrc.syso（{0} 字节）" -f (Get-Item $syso).Length) -ForegroundColor DarkGray
  }

  try {
    # -H windowsgui：GUI 子系统，避免双击时先弹一个控制台窗口
    & go build -tags $Tags -trimpath -ldflags '-H windowsgui -s -w' -o $OutFile . > $null
    if ($LASTEXITCODE -ne 0) { throw "go build 失败（退出码 $LASTEXITCODE，tags=$Tags）" }
  } finally {
    if (Test-Path $syso) { Remove-Item $syso -Force -ErrorAction SilentlyContinue }
  }

  return $useIcon
}

# rsrc 缺失时自动装一次：装完必须重新解析（go install 不改当前进程的 PATH）
$script:Rsrc = $null
if (-not $SkipBuild -and -not $NoIcon) {
  $script:Rsrc = Resolve-Rsrc
  if (-not $script:Rsrc) {
    Write-Host '[build-win] 未找到 rsrc（exe 图标需要它），自动执行 go install …' -ForegroundColor Yellow
    & go install github.com/akavel/rsrc@latest
    if ($LASTEXITCODE -eq 0) { $script:Rsrc = Resolve-Rsrc }
    if (-not $script:Rsrc) {
      Write-Warning 'rsrc 不可用：本次 exe 不含图标（资源管理器与快捷方式会显示空白图标）。联网后执行 go install github.com/akavel/rsrc@latest 再重跑。'
    }
  }
  if ($script:Rsrc) { Write-Host "rsrc = $script:Rsrc" -ForegroundColor DarkGray }
}

# 图标是否真的嵌进了 exe（-SkipBuild / -NoIcon 时为 false，仅用于最后的汇总展示）
# 注意变量名不要再叫 IconProd / IconDev —— 上面那两个是图标「文件路径」，
# 复用同名会把路径覆盖成 $false，Build-Exe 收到的 -Icon 就成了布尔值。
$script:IconEmbeddedProd = $false
$script:IconEmbeddedDev = $false

if (-not $SkipBuild) {
  # 前端必须重建：dist 在 .gitignore 里，且换壳后「是否桌面态」的判据变过
  # （hasWailsRuntime → hasDesktopShell）。用旧 dist 打包会打出一个「窗口控制按钮整组消失、
  # 界面按浏览器态渲染」的 exe —— 这个坑已经踩过一次。
  if (-not $SkipFrontend) {
    Assert-Tool -Name 'npm' -Hint '安装 Node.js 20+（前端产物要 //go:embed 进二进制）'
    Write-Host "`n[0/2] 构建前端（vite）" -ForegroundColor Cyan
    # 用 cmd /c 调 npm，而不是直接 & npm：
    # PATH 里的 npm 往往是工具链 shim（version-fox / nvm-windows 生成的 npm.ps1），
    # 实测它的参数转发有 bug（`npm run build` 会传成 `pm`，npm 报 Unknown command: "pm"）。
    # cmd.exe 不解析 .ps1，只会命中官方的 npm.cmd，参数按原样进 argv。
    $npmCode = 1
    Push-Location (Join-Path $Root 'frontend')
    try {
      if (-not (Test-Path (Join-Path $Root 'frontend\node_modules'))) {
        Write-Host '  未发现 node_modules，先 npm ci …' -ForegroundColor DarkGray
        & cmd /c 'npm ci'
        if ($LASTEXITCODE -ne 0) { throw "依赖安装失败（npm ci 退出码 $LASTEXITCODE）" }
      }
      & cmd /c 'npm run build'
      $npmCode = $LASTEXITCODE
    } finally {
      Pop-Location
    }
    if ($npmCode -ne 0) { throw "前端构建失败（npm run build 退出码 $npmCode）" }
  }

  if (-not (Test-Path (Join-Path $Root 'frontend\dist\index.html'))) {
    throw "缺少 frontend\dist（前端产物要 //go:embed 进二进制）。去掉 -SkipFrontend，或先在 frontend 目录下执行 npm run build。"
  }

  $env:GOOS = 'windows'
  $env:GOARCH = $Arch
  $env:CGO_ENABLED = '0'

  New-Item -ItemType Directory -Force -Path $BinDir | Out-Null

  Write-Host "`n[1/2] 构建正式版 exe" -ForegroundColor Cyan
  $script:IconEmbeddedProd = Build-Exe -OutFile (Join-Path $BinDir 'api-doc-client.exe') -Tags 'mygo' -Icon $IconProd

  if ($Dev) {
    Write-Host "`n[1/2] 构建开发版 exe（tags=mygo,devbuild）" -ForegroundColor Cyan
    $script:IconEmbeddedDev = Build-Exe -OutFile (Join-Path $BinDir 'api-doc-client-dev.exe') -Tags 'mygo,devbuild' -Icon $IconDev
  }
} else {
  Write-Host "`n[1/2] 跳过构建（-SkipBuild）" -ForegroundColor Cyan
}

$exeProd = Join-Path $BinDir 'api-doc-client.exe'
if (-not (Test-Path $exeProd)) { throw "未找到 $exeProd，请先构建（或去掉 -SkipBuild）。" }
$exeDev = $null
if ($Dev) {
  $exeDev = Join-Path $BinDir 'api-doc-client-dev.exe'
  if (-not (Test-Path $exeDev)) { throw "未找到 $exeDev，请先构建（-Dev）。" }
}

if (-not (Test-Path $InstallerNsi)) {
  throw "找不到 $InstallerNsi（安装包逻辑的权威来源，应在版本库里）。"
}
if (-not (Test-Path $CompatNsh)) {
  throw "找不到 $CompatNsh（installer.nsi 依赖的宏库）。"
}

# ---- 2) makensis 打包 ----

<#
  打一个安装包，返回最终产物路径。
  所有 -D 都在覆盖 nsis_compat.nsh 里的 !ifndef 默认值：
    INFO_PROJECTNAME    → OutFile 名（build\bin\<它>-<arch>-installer.exe）
    INFO_PRODUCTNAME    → 安装目录、开始菜单/桌面快捷方式、卸载列表里的显示名
    PRODUCT_EXECUTABLE  → 安装后的 exe 名（与 Linux 的 /usr/bin/api-doc-client 对齐）
    UNINST_KEY_NAME     → 卸载注册表键；正式版与开发版必须不同，否则互相覆盖卸载信息
    ARG_WAILS_*_BINARY  → 要打进安装包的 exe 绝对路径
#>
function New-Installer {
  param(
    [Parameter(Mandatory)][string]$Binary,
    [Parameter(Mandatory)][string]$ProjectName,
    [Parameter(Mandatory)][string]$ProductName,
    [Parameter(Mandatory)][string]$Executable,
    [Parameter(Mandatory)][string]$UninstKey,
    [Parameter(Mandatory)][string]$OutName
  )

  $binaryDefine = if ($Arch -eq 'arm64') { 'ARG_WAILS_ARM64_BINARY' } else { 'ARG_WAILS_AMD64_BINARY' }

  $defines = @(
    "-D$($binaryDefine)=$Binary"
    "-DARCH=$Arch"
    '-DINFO_COMPANYNAME=api-doc-go'
    "-DINFO_PRODUCTVERSION=$NsisVersion"
    '-DINFO_COPYRIGHT=Copyright (C) 2026 api-doc-go'
    "-DINFO_PROJECTNAME=$ProjectName"
    "-DINFO_PRODUCTNAME=$ProductName"
    "-DPRODUCT_EXECUTABLE=$Executable"
    "-DUNINST_KEY_NAME=$UninstKey"
  )
  if ($InstallScope -eq 'user') {
    $defines += '-DWAILS_INSTALL_SCOPE=user'
    $defines += '-DREQUEST_EXECUTION_LEVEL=user'
  }

  # 必须在 installer 目录里跑：installer.nsi 全用相对路径
  # （!include "nsis_compat.nsh"、MUI_ICON "..\icon.ico"、OutFile "..\..\bin\..."）
  $code = 1
  Push-Location $NsisDir
  try {
    # 先收进变量：makensis 会按行打印 "Command line defined: ..."，直接进管道会混进
    # 本函数返回值，$produced 里就成了这些文本而不是安装包路径。
    # 退出码在管道消费「之前」取，避免 $LASTEXITCODE 被后续 cmdlet 干扰。
    $makensisOut = & $script:Makensis @defines 'installer.nsi' 2>&1
    $code = $LASTEXITCODE
    $makensisOut | ForEach-Object { if ($null -ne $_) { Write-Host "  $_" } }
  } finally {
    Pop-Location
  }
  if ($code -ne 0) { throw "makensis 打包 '$ProductName' 失败（退出码 $code）" }

  $built = Join-Path $BinDir "$ProjectName-$Arch-installer.exe"
  if (-not (Test-Path $built)) { throw "makensis 返回成功但找不到产物：$built" }

  $final = Join-Path $BinDir $OutName
  Move-Item -Force -Path $built -Destination $final
  Write-Host "  → $OutName" -ForegroundColor Green
  return $final
}

Write-Host "`n[2/2] makensis 打包" -ForegroundColor Cyan
$produced = @()

# 显示名用 api-doc-go（与窗口标题/Linux 包显示名一致）；ProjectName（产物名）/ Exe 名 / 卸载键保持不动，
# 旧版本升级时仍能按 UNINST_KEY 找到安装目录并先静默卸载再装到新目录。
$prodParams = @{
  Binary      = $exeProd
  ProjectName = 'api-doc-client'
  ProductName = 'api-doc-go'
  Executable  = 'api-doc-client.exe'
  UninstKey   = 'api-doc-go.ApiDocClient'
  OutName     = "api-doc-client_${NsisVersion}_${Arch}-setup.exe"
}
$produced += New-Installer @prodParams

if ($Dev) {
  $devParams = @{
    Binary      = $exeDev
    ProjectName = 'api-doc-client-dev'
    ProductName = 'api-doc-go-dev'
    Executable  = 'api-doc-client-dev.exe'
    UninstKey   = 'api-doc-go.ApiDocClientDev'
    OutName     = "api-doc-client-dev_${NsisVersion}_${Arch}-setup.exe"
  }
  $produced += New-Installer @devParams
}

# ---- 3) 汇总 ----

Write-Host "`n完成：" -ForegroundColor Green
foreach ($p in $produced) {
  $size = '{0:N1} MB' -f ((Get-Item $p).Length / 1MB)
  Write-Host "  $p  ($size)"
}

# exe 资源图标 = 资源管理器里的 exe、开始菜单/桌面快捷方式、卸载列表 DisplayIcon 用的那个图标；
# 与窗口/任务栏图标（运行时 SetIcon 的 PNG）是两套东西，前者丢了只影响外观。
Write-Host "`n图标（exe 资源）：" -ForegroundColor Cyan
if ($NoIcon) {
  Write-Host '  已按 -NoIcon 跳过：exe 与快捷方式会显示空白图标'
} elseif ($SkipBuild) {
  Write-Host '  本次未构建（-SkipBuild），沿用 build\bin 里已有 exe 的状态'
} elseif ($script:IconEmbeddedProd) {
  Write-Host '  正式版：已嵌入'
  if ($Dev) {
    Write-Host ("  开发版：" + $(if ($script:IconEmbeddedDev) { '已嵌入' } else { '未嵌入' }))
  }
} else {
  Write-Host '  未嵌入 ← 资源管理器与快捷方式会显示空白图标' -ForegroundColor Yellow
  Write-Host '  原因多半是 rsrc 不可用（见上面的警告）。修复：go install github.com/akavel/rsrc@latest 后重跑。'
}

Write-Host ''
Write-Host '升级说明：本安装包走「先静默卸载旧版再全新安装」，升级前会自动关闭运行中的客户端。'
Write-Host '注意：machine 与 user 范围是两个独立安装（不同目录/不同注册表 hive），升级请固定同一 -InstallScope。'
Write-Host '安装：双击上面的 -setup.exe（machine 范围会弹 UAC）。'
Write-Host '静默安装：  <安装包> /S'
Write-Host '卸载：      控制面板「程序和功能」，或安装目录下的 uninstall.exe'
