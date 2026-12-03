package ipcbridge

import (
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

// fixture 是被反射调用的目标：覆盖「有返回值 + error」「只有 error」「无返回值」三种形状。
type fixture struct{}

func (fixture) Add(a, b int) int                  { return a + b }
func (fixture) Hello(name string) (string, error) { return "hi " + name, nil }
func (fixture) Fail() (string, error)             { return "", errors.New("boom") }
func (fixture) Touch()                            {}

func TestInvokeCallsExportedMethod(t *testing.T) {
	got, err := Invoke(fixture{}, "Hello", strings.NewReader(`["doc"]`))
	if err != nil {
		t.Fatalf("Hello 应成功: %v", err)
	}
	if got != "hi doc" {
		t.Fatalf("Hello 返回 %v，期望 hi doc", got)
	}
}

func TestInvokeNoArgs(t *testing.T) {
	if _, err := Invoke(fixture{}, "Touch", strings.NewReader(`[]`)); err != nil {
		t.Fatalf("Touch 应成功: %v", err)
	}
}

func TestInvokePropagatesError(t *testing.T) {
	if _, err := Invoke(fixture{}, "Fail", strings.NewReader(`[]`)); err == nil || err.Error() != "boom" {
		t.Fatalf("Fail 应返回 boom，实际 %v", err)
	}
}

func TestInvokeRejectsBadInput(t *testing.T) {
	cases := []struct{ name, body string }{
		{"", `[]`},         // 空方法名
		{"add", `[1,2]`},   // 非导出
		{"NoSuch", `[]`},   // 不存在
		{"Add", `[1]`},     // 参数个数不符
		{"Add", `["x",2]`}, // 参数类型不符
	}
	for _, c := range cases {
		if _, err := Invoke(fixture{}, c.name, strings.NewReader(c.body)); err == nil {
			t.Fatalf("Invoke(%q, %s) 应报错", c.name, c.body)
		}
	}
}

func TestHandlerWrapsResult(t *testing.T) {
	w := httptest.NewRecorder()
	r := httptest.NewRequest(http.MethodPost, "/api/App/Add", strings.NewReader(`[2,3]`))
	Handler(fixture{})(w, r)
	if w.Code != http.StatusOK {
		t.Fatalf("状态码 %d，期望 200", w.Code)
	}
	if body := w.Body.String(); !strings.Contains(body, `"ok":true`) || !strings.Contains(body, `"data":5`) {
		t.Fatalf("响应体不符: %s", body)
	}
}

func TestHandlerReportsError(t *testing.T) {
	w := httptest.NewRecorder()
	r := httptest.NewRequest(http.MethodPost, "/api/App/NoSuch", strings.NewReader(`[]`))
	Handler(fixture{})(w, r)
	if w.Code != http.StatusOK {
		t.Fatalf("业务错误也应返回 200，实际 %d", w.Code)
	}
	if body := w.Body.String(); !strings.Contains(body, `"ok":false`) || !strings.Contains(body, "未知方法") {
		t.Fatalf("响应体不符: %s", body)
	}
}
