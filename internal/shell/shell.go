// Package shell 收口桌面壳能力：窗口控制、系统对话框、应用事件、屏幕信息。
//
// 为什么要有这一层：内核（internal/app）此前直接调用 Wails 的 runtime.*，
// 换壳（mygo）时这些调用要全部重写。收到一个接口后面，换壳只替换实现，
// 内核一行不动；同时 devserver / 单测这类「没有桌面壳」的场景靠 no-op 兜底，
// 不再需要每个调用点先判 ctx。
//
// 约定：
//   - 接口方法不接收 context：实现自己保存壳的上下文（Wails 存 ctx，原生壳存窗口句柄）。
//   - 未调用 Set 时 Use 返回 no-op，窗口操作静默忽略、对话框返回空结果。
//   - 需要区分「无桌面环境」的调用点（如选目录要报错而不是返回空）自行判断 appCtx。
package shell

// Filter 是系统对话框的文件类型过滤。扩展名不带点，如 "proto"。
type Filter struct {
	// Name 是过滤器在对话框里的显示名，如 "Proto 定义 (*.proto)"。
	Name string
	// Extensions 是允许的扩展名（不带点）；空表示不过滤。
	Extensions []string
}

// OpenOptions 描述一次「打开」对话框。
type OpenOptions struct {
	Title      string
	DefaultDir string
	Filters    []Filter
	// Multiple 允许多选。
	Multiple bool
	// Directory 选择目录而不是文件。
	Directory bool
}

// SaveOptions 描述一次「另存为」对话框。
type SaveOptions struct {
	Title       string
	DefaultDir  string
	DefaultName string
	Filters     []Filter
}

// Shell 是桌面壳的最小能力面，只包含内核真正用到的东西。
type Shell interface {
	// ---- 窗口 ----
	Show()
	Hide()
	Minimise()
	Maximise()
	Unminimise()
	ToggleMaximise()
	IsMaximised() bool
	SetSize(width, height int)
	Center()

	// ---- 退出 ----
	Quit()

	// ---- 应用事件（向下行推送） ----
	Emit(name string, payload any)

	// ---- 屏幕 ----
	// PrimaryScreen 返回主屏的逻辑像素尺寸；拿不到（无桌面）时 ok 为 false。
	PrimaryScreen() (width, height int, ok bool)

	// ---- 系统对话框 ----
	// Open 返回选中的路径；用户取消时返回空切片且 error 为 nil。
	Open(opts OpenOptions) ([]string, error)
	// Save 返回目标路径；用户取消时返回空串且 error 为 nil。
	Save(opts SaveOptions) (string, error)
}

// current 是当前生效的壳实现；nil 表示没有桌面壳（devserver、单测）。
var current Shell

// Set 安装当前壳实现。传 nil 表示退回 no-op。
func Set(s Shell) { current = s }

// Ready 报告是否已安装桌面壳。
//
// 内核用它判断「当前是不是桌面环境」：devserver 与单测没有壳（Ready=false），
// 此时系统对话框一类「没有就报错」的能力要如实告知调用方，而不是静默返回空结果。
func Ready() bool { return current != nil }

// Use 返回当前壳实现；未安装时返回 no-op，调用方无需判空。
func Use() Shell {
	if current != nil {
		return current
	}
	return noop{}
}

// noop 是「没有桌面壳」时的实现：窗口操作静默忽略，对话框返回空结果。
type noop struct{}

func (noop) Show()                {}
func (noop) Hide()                {}
func (noop) Minimise()            {}
func (noop) Maximise()            {}
func (noop) Unminimise()          {}
func (noop) ToggleMaximise()      {}
func (noop) IsMaximised() bool    { return false }
func (noop) SetSize(_, _ int)     {}
func (noop) Center()              {}
func (noop) Quit()                {}
func (noop) Emit(_ string, _ any) {}

func (noop) PrimaryScreen() (int, int, bool) { return 0, 0, false }

func (noop) Open(OpenOptions) ([]string, error) { return nil, nil }
func (noop) Save(SaveOptions) (string, error)   { return "", nil }

// PickDirectory 让用户选一个目录；取消返回空串。
func PickDirectory(title string) (string, error) {
	paths, err := Use().Open(OpenOptions{Title: title, Directory: true})
	if err != nil || len(paths) == 0 {
		return "", err
	}
	return paths[0], nil
}

// PickFile 让用户选一个文件；取消返回空串。
func PickFile(title string) (string, error) {
	paths, err := Use().Open(OpenOptions{Title: title})
	if err != nil || len(paths) == 0 {
		return "", err
	}
	return paths[0], nil
}

// PickFiles 让用户选多个文件；取消返回空切片。
func PickFiles(title string, filters []Filter) ([]string, error) {
	return Use().Open(OpenOptions{Title: title, Filters: filters, Multiple: true})
}

// SaveFile 让用户选保存路径；取消返回空串。
func SaveFile(title, defaultName, defaultDir string, filters []Filter) (string, error) {
	return Use().Save(SaveOptions{
		Title:       title,
		DefaultName: defaultName,
		DefaultDir:  defaultDir,
		Filters:     filters,
	})
}
