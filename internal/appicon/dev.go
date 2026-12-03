//go:build dev || devbuild

// Package appicon 提供窗口 / 任务栏图标，以及稳定的 WM_CLASS 程序名。
// dev 版本使用开发版图标与程序名，避免与正式版在任务栏混叠。
package appicon

import _ "embed"

// Data 是 Linux 用的图标。
//
//go:embed appicon_dev.png
var Data []byte

// WindowsData 与 Data 相同：开发版这张图只有 200×200，已经落在
// CreateIconFromResourceEx 的 ≤256 上限内（正式版 1024 那张必须换成
// appicon_256.png，原因见 prod.go）。
var WindowsData = Data

// ProgramName 作为 GTK g_set_prgname() 的值，决定窗口的 WM_CLASS。
// 使用与正式版不同的类名，使开发版在 Deepin/DDE 任务栏中独立显示与分组。
const ProgramName = "ApiDocClientDev"
