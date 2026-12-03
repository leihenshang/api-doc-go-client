// mygo 桌面壳实现：把 Shell 接口的调用转给 mygo 的窗口对象。
//
// 事件在 mygo 里是强类型（mygo.Event[T]），这里按名字懒声明并缓存；
// 「还原」没有独立调用，用 ToggleMaximize 在最大化时还原。
package shell

import (
	"log"
	"path/filepath"
	"sync"

	"github.com/egoist/mygo"
)

// native 把调用转给 mygo 的窗口对象。
type native struct {
	win *mygo.Window
}

// NewNative 返回绑定到 mygo 窗口的 Shell。必须在窗口创建之后调用。
func NewNative(win *mygo.Window) Shell { return &native{win: win} }

func (n *native) Show() { n.win.Show() }
func (n *native) Hide() { n.win.Hide() }
func (n *native) Minimise() {
	n.win.Minimize()
}
func (n *native) Maximise() { n.win.Maximize() }

// Unminimise 还原窗口：mygo 没有独立调用，最大化时用 ToggleMaximize 还原。
func (n *native) Unminimise() {
	if n.win.IsMaximized() {
		n.win.ToggleMaximize()
	}
}

func (n *native) ToggleMaximise() { n.win.ToggleMaximize() }
func (n *native) IsMaximised() bool {
	return n.win.IsMaximized()
}
func (n *native) SetSize(width, height int) { n.win.SetSize(width, height) }
func (n *native) Center()                   { n.win.Center() }
func (n *native) Quit()                     { mygo.App.Quit() }

// events 缓存按名字声明过的事件。mygo 要求事件名唯一（重复声明会 panic），
// 所以声明必须串行且只做一次。
var (
	eventsMu sync.Mutex
	events   = map[string]*mygo.Event[any]{}
)

func (n *native) event(name string) *mygo.Event[any] {
	eventsMu.Lock()
	defer eventsMu.Unlock()
	if e, ok := events[name]; ok {
		return e
	}
	e := mygo.NewEvent[any](name)
	events[name] = e
	return e
}

func (n *native) Emit(name string, payload any) {
	if err := n.event(name).Emit(n.win, payload); err != nil {
		log.Printf("shell: emit %s: %v", name, err)
	}
}

// PrimaryScreen 返回主屏的逻辑像素尺寸（与 Wails 的 ScreenGetAll 口径一致）。
func (n *native) PrimaryScreen() (int, int, bool) {
	d := mygo.Screen.PrimaryDisplay()
	if d.Bounds.Width <= 0 || d.Bounds.Height <= 0 {
		return 0, 0, false
	}
	return d.Bounds.Width, d.Bounds.Height, true
}

func (n *native) Open(opts OpenOptions) ([]string, error) {
	o := mygo.OpenDialogOptions{
		Parent:      n.win,
		Title:       opts.Title,
		DefaultPath: opts.DefaultDir,
		Directory:   opts.Directory,
		Multiple:    opts.Multiple,
	}
	for _, f := range opts.Filters {
		o.Filters = append(o.Filters, mygo.FileFilter{Name: f.Name, Extensions: f.Extensions})
	}
	paths, err := mygo.Dialog.Open(o)
	if err != nil {
		return nil, err
	}
	if len(paths) == 0 {
		return nil, nil
	}
	return paths, nil
}

func (n *native) Save(opts SaveOptions) (string, error) {
	path := opts.DefaultName
	if opts.DefaultDir != "" {
		path = filepath.Join(opts.DefaultDir, opts.DefaultName)
	}
	o := mygo.SaveDialogOptions{
		Parent:      n.win,
		Title:       opts.Title,
		DefaultPath: path,
	}
	for _, f := range opts.Filters {
		o.Filters = append(o.Filters, mygo.FileFilter{Name: f.Name, Extensions: f.Extensions})
	}
	return mygo.Dialog.Save(o)
}
