// Package ipcbridge 把 App 门面的导出方法暴露成 HTTP 端点：POST /api/App/<Method>，
// 请求体是参数数组，响应是 {ok, data} 或 {ok, error}。
//
// 两种「没有 Wails 绑定」的壳共用这一份实现：
//   - devserver（浏览器调试 + e2e）；
//   - mygo 原生壳（自定义 scheme 里没有 window.go.app.App）。
//
// 前端 ipc.ts 的 call() 在找不到 Wails 绑定时就走这条 HTTP 兜底，因此壳的切换
// 不需要前端改动。
package ipcbridge

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"reflect"
	"strings"
)

// Invoke 按方法名反射调用 target 的导出方法，body 为 JSON 参数数组。
//
// 只接受导出方法（首字母大写），且参数个数必须严格匹配：这是「遥控整个应用」的入口，
// 宽松匹配会把前端契约错误藏起来。
func Invoke(target any, method string, body io.Reader) (any, error) {
	if !isExported(method) {
		return nil, errors.New("未知方法")
	}
	m := reflect.ValueOf(target).MethodByName(method)
	if !m.IsValid() {
		return nil, errors.New("未知方法: " + method)
	}
	mt := m.Type()
	if mt.IsVariadic() {
		return nil, errors.New("不支持可变参数方法")
	}
	var raw []json.RawMessage
	if err := json.NewDecoder(body).Decode(&raw); err != nil && !errors.Is(err, io.EOF) {
		return nil, err
	}
	if len(raw) != mt.NumIn() {
		return nil, fmt.Errorf("%s 参数个数不符: 期望 %d 个，实际 %d 个", method, mt.NumIn(), len(raw))
	}
	in := make([]reflect.Value, mt.NumIn())
	for i := range in {
		v := reflect.New(mt.In(i))
		if err := json.Unmarshal(raw[i], v.Interface()); err != nil {
			return nil, fmt.Errorf("参数 %d 类型不符: %w", i+1, err)
		}
		in[i] = v.Elem()
	}
	out := m.Call(in)
	if len(out) == 0 {
		return nil, nil
	}
	if e, ok := out[len(out)-1].Interface().(error); ok {
		if e != nil {
			return nil, e
		}
		if len(out) > 1 {
			return out[0].Interface(), nil
		}
		return nil, nil
	}
	return out[0].Interface(), nil
}

// Handler 处理 POST /api/App/<Method>。业务错误也返回 HTTP 200（前端按 ok 字段判断），
// 只有传输层错误才用非 200。
func Handler(target any) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		name := strings.TrimPrefix(r.URL.Path, "/api/App/")
		w.Header().Set("Content-Type", "application/json")
		data, err := Invoke(target, name, r.Body)
		if err != nil {
			_ = json.NewEncoder(w).Encode(map[string]any{"ok": false, "error": err.Error()})
			return
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"ok": true, "data": data})
	}
}

// isExported 判断方法名是否是导出方法（Go 的反射只按名字查，必须自己挡小写）。
func isExported(name string) bool {
	if name == "" {
		return false
	}
	c := name[0]
	return 'A' <= c && c <= 'Z'
}
