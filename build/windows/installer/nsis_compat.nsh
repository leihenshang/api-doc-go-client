####
## nsis_compat.nsh —— 替代 wails_tools.nsh 的最小宏库（自包含，不依赖任何构建工具生成）
##
## 为什么需要它：installer.nsi 原本 !include 由 `wails build -nsis` 生成的
## wails_tools.nsh，但 Wails 已从依赖里移除，那个文件也从未入库（.gitignore 里），
## 无法恢复。这里按 installer.nsi 实际用到的宏逐个复刻，语义保持等价：
##
##   wails.checkArchitecture      仅 64 位系统
##   wails.setShellContext        按 WAILS_INSTALL_SCOPE 切 current/all
##   wails.webview2runtime        原本装 WebView2 引导器；这里改为跳过
##                                （installer.nsi 的 CheckWebView2Ready 会检测并给出指引）
##   wails.files                  安装主 exe，落名 PRODUCT_EXECUTABLE
##   wails.associateFiles         文件关联：本项目未使用 → 空实现
##   wails.associateCustomProtocols  自定义协议：本项目未使用 → 空实现
##   wails.writeUninstaller       写卸载器 + 卸载注册表项（含 InstallLocation）
##   wails.unassociateFiles / unassociateCustomProtocols / deleteUninstaller  卸载对应项
##
## 所有 INFO_* / PRODUCT_EXECUTABLE / UNINST_KEY_NAME / WAILS_INSTALL_SCOPE /
## ARG_WAILS_AMD64_BINARY 都由 scripts/build-win.ps1 用 -D 注入，这里只给兜底默认值，
## 每个默认值都用 !ifndef 守护，命令行 -D 一定优先。
####

!include "LogicLib.nsh"
!include "x64.nsh"

# ---- 兜底默认值（-D 优先）----
!ifndef INFO_PROJECTNAME
  !define INFO_PROJECTNAME "api-doc-client"
!endif
!ifndef INFO_PRODUCTNAME
  !define INFO_PRODUCTNAME "api-doc-go"
!endif
!ifndef INFO_COMPANYNAME
  !define INFO_COMPANYNAME "api-doc-go"
!endif
!ifndef INFO_PRODUCTVERSION
  !define INFO_PRODUCTVERSION "0.0.0"
!endif
!ifndef INFO_COPYRIGHT
  !define INFO_COPYRIGHT "Copyright (C) 2026 api-doc-go"
!endif
!ifndef PRODUCT_EXECUTABLE
  !define PRODUCT_EXECUTABLE "api-doc-client.exe"
!endif
!ifndef UNINST_KEY_NAME
  !define UNINST_KEY_NAME "api-doc-go.ApiDocClient"
!endif
!ifndef ARCH
  !define ARCH "amd64"
!endif

# 卸载注册表项（HKCU/HKLM 由 scope 决定）
!define UNINST_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\${UNINST_KEY_NAME}"

!ifdef WAILS_INSTALL_SCOPE
  !if "${WAILS_INSTALL_SCOPE}" == "user"
    !define UNINST_HIVE "HKCU"
  !else
    !define UNINST_HIVE "HKLM"
  !endif
!else
  !define UNINST_HIVE "HKLM"
!endif

# ---- 提权级别（原 wails_tools.nsh 定义；user 范围必须免提权，否则与「装到 LOCALAPPDATA」自相矛盾）----
!ifdef REQUEST_EXECUTION_LEVEL
  !if "${REQUEST_EXECUTION_LEVEL}" == "user"
    RequestExecutionLevel user
  !else
    RequestExecutionLevel admin
  !endif
!else
  RequestExecutionLevel admin
!endif

# ---- 架构检查：只要 64 位系统 ----
!macro wails.checkArchitecture
  ${IfNot} ${RunningX64}
    MessageBox MB_OK|MB_ICONSTOP "本安装包需要 64 位 Windows。"
    Abort
  ${EndIf}
!macroend

# ---- 按安装范围切 Shell 上下文（$SMPROGRAMS / $DESKTOP / $INSTDIR 都受影响）----
!macro wails.setShellContext
  !ifdef WAILS_INSTALL_SCOPE
    !if "${WAILS_INSTALL_SCOPE}" == "user"
      SetShellVarContext current
    !else
      SetShellVarContext all
    !endif
  !else
    SetShellVarContext all
  !endif
!macroend

# ---- WebView2 引导器：不再捆绑（避免 2MB 二进制入库 + 离线必失败）----
!macro wails.webview2runtime
  DetailPrint "跳过内置的 WebView2 引导器；安装后会检测运行时是否就绪。"
!macroend

# ---- 安装主程序 ----
!macro wails.files
  !ifdef ARG_WAILS_AMD64_BINARY
    File "/oname=${PRODUCT_EXECUTABLE}" "${ARG_WAILS_AMD64_BINARY}"
  !endif
  !ifdef ARG_WAILS_ARM64_BINARY
    File "/oname=${PRODUCT_EXECUTABLE}" "${ARG_WAILS_ARM64_BINARY}"
  !endif
!macroend

# ---- 文件关联 / 自定义协议：本项目未使用 ----
!macro wails.associateFiles
!macroend
!macro wails.unassociateFiles
!macroend
!macro wails.associateCustomProtocols
!macroend
!macro wails.unassociateCustomProtocols
!macroend

# ---- 卸载器 + 应用列表项 ----
# 注意：Installer 侧这里只写「卸载信息」，InstallLocation 由 installer.nsi 追加写入
# （它需要覆盖升级时按这个值找回旧目录，语义与 wails_tools 一致）。
!macro wails.writeUninstaller
  WriteUninstaller "$INSTDIR\uninstall.exe"
  SetRegView 64
  WriteRegStr ${UNINST_HIVE} "${UNINST_KEY}" "DisplayName" "${INFO_PRODUCTNAME}"
  WriteRegStr ${UNINST_HIVE} "${UNINST_KEY}" "DisplayVersion" "${INFO_PRODUCTVERSION}"
  WriteRegStr ${UNINST_HIVE} "${UNINST_KEY}" "Publisher" "${INFO_COMPANYNAME}"
  WriteRegStr ${UNINST_HIVE} "${UNINST_KEY}" "DisplayIcon" "$INSTDIR\${PRODUCT_EXECUTABLE}"
  WriteRegStr ${UNINST_HIVE} "${UNINST_KEY}" "UninstallString" '"$INSTDIR\uninstall.exe"'
  WriteRegStr ${UNINST_HIVE} "${UNINST_KEY}" "QuietUninstallString" '"$INSTDIR\uninstall.exe" /S'
  WriteRegDWORD ${UNINST_HIVE} "${UNINST_KEY}" "NoModify" 1
  WriteRegDWORD ${UNINST_HIVE} "${UNINST_KEY}" "NoRepair" 1
!macroend

!macro wails.deleteUninstaller
  Delete "$INSTDIR\uninstall.exe"
  SetRegView 64
  DeleteRegKey ${UNINST_HIVE} "${UNINST_KEY}"
!macroend
