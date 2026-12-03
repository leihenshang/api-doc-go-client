package app

// 非桌面形态（devserver / 单测）没有装壳：对话框要如实报错，窗口控制要静默忽略而不是 panic。
// 换壳后「是否桌面」由 shell.Ready() 表达（原先靠 a.ctx 是否为 nil）。

import (
	"testing"

	"api-doc-go-client/internal/shell"
)

// TestUnreadyMethodsAreSafe 没有安装壳时，绑定方法必须安全返回。
func TestUnreadyMethodsAreSafe(t *testing.T) {
	shell.Set(nil) // 其它用例可能装过壳，这里显式清掉
	t.Cleanup(func() { shell.Set(nil) })

	a := NewApp()
	if shell.Ready() {
		t.Fatal("测试环境不应有桌面壳")
	}
	if _, err := a.PickDirectory(); err == nil {
		t.Fatal("未就绪时 PickDirectory 应返回错误")
	}
	if _, err := a.PickFile(); err == nil {
		t.Fatal("未就绪时 PickFile 应返回错误")
	}
	// 窗口控制类：静默忽略，不能 panic
	a.WindowMinimise()
	a.WindowToggleMaximise()
	if a.WindowIsMaximised() {
		t.Fatal("未就绪时 IsMaximised 应为 false")
	}
}
