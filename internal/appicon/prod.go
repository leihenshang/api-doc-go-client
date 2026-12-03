//go:build !(dev || devbuild)

// Package appicon 提供窗口 / 任务栏图标，以及稳定的 WM_CLASS 程序名。
// prod 版本使用正式版绿色插头图标，程序名为 ApiDocClient。
package appicon

import _ "embed"

// Data 是 Linux 用的图标（1024×1024，GTK 会按需缩放）。
//
//go:embed appicon.png
var Data []byte

// WindowsData 专供 Windows：mygo 的 Window.SetIcon 把原始 PNG 字节直接交给
// CreateIconFromResourceEx，那个 API 既不缩放、也只接受 ≤256×256 的 PNG。
// 传 1024 的图会静默失败 —— 表现为窗口与任务栏都没有图标（见 internal/shell 无关，
// 是图标数据本身超限）。所以 Windows 用这张 256 的。
//
//go:embed appicon_256.png
var WindowsData []byte

// ProgramName 作为 GTK g_set_prgname() 的值，决定窗口的 WM_CLASS。
// Deepin/DDE 等桌面环境的任务栏通过 StartupWMClass 与此值匹配，从而实现
// 正确的图标显示、分组与固定。
const ProgramName = "ApiDocClient"
