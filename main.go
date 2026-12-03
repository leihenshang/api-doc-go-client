// api-doc-go-client 的入口：装配内核，然后用 mygo 起原生窗口 + 系统 WebView。
//
// 前端仍是 frontend/dist 里的 Vue 应用。一个自定义 scheme 同时承担 Wails 里
// AssetServer 的四件事：静态产物（SPA 回退）、IPC 反射桥、事件流、文档图片。
package main

import (
	"embed"
	"encoding/json"
	"flag"
	"fmt"
	"io/fs"
	"log"
	"net/http"
	"os"
	"runtime"
	"strings"
	"time"

	"api-doc-go-client/internal/app"
	"api-doc-go-client/internal/appicon"
	"api-doc-go-client/internal/ipcbridge"
	mcpsrv "api-doc-go-client/internal/mcp"
	"api-doc-go-client/internal/platform"
	"api-doc-go-client/internal/shell"

	"github.com/egoist/mygo"
)

//go:embed all:frontend/dist
var assets embed.FS

func main() {
	// 须在壳初始化（GTK）之前：无会话总线时改用内存 backend，避免文件对话框刷 dconf 警告
	platform.EnsureGSettingsBackend()

	// -dir：启动即打开指定集合（命令行 / 桌面快捷方式 / 自动化截图都用得上）。
	// 放在窗口就绪后执行：OpenCollection 会 emit 事件，需要壳已装上。
	dir := flag.String("dir", "", "启动时直接打开的集合目录")
	flag.Parse()

	core := app.NewApp()
	// 内嵌 MCP 服务：实现放在 internal/mcp（那边已经要用 App 的集合运行时，
	// 反向依赖会成环），这里注入；设置页「MCP 服务」分区靠它启停。
	core.SetMCPBackend(mcpsrv.NewBackend(log.New(os.Stderr, "mcp ", log.LstdFlags)))

	// embed.FS 的根是模块目录，前端产物在 frontend/dist 下；
	// Wails 的 AssetServer 内部做过这层 Sub，这里要自己来。
	dist, err := fs.Sub(assets, "frontend/dist")
	if err != nil {
		log.Fatal(err)
	}
	static := mygo.FileServer(dist)
	api := ipcbridge.Handler(core)
	docAssets := core.DocAssetHandler()
	// 一个 handler 同时服务：scheme 页面（正式构建）与 vite 代理（dev 模式）。
	handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case strings.HasPrefix(r.URL.Path, "/api/App/"):
			api(w, r)
		case r.URL.Path == "/api/events":
			// 前端 ipc.ts 订阅这条流（onAppEvent）；scheme writer 支持 Flush，是真流式。
			serveEvents(core, w, r)
		case strings.HasPrefix(r.URL.Path, "/doc-assets/"):
			docAssets.ServeHTTP(w, r)
		default:
			static.ServeHTTP(w, r)
		}
	})
	if err := mygo.Protocol.Handle("mygo", handler); err != nil {
		log.Fatal(err)
	}

	// `mygo dev` 下页面由 vite 提供（HMR），而 vite 的 /api 代理指向 127.0.0.1:8175。
	// 壳必须在那里也暴露同一套 handler，否则开发态所有 IPC 都会 ECONNREFUSED
	// （vite.config.ts 的 proxy 目标就是这个地址）。正式构建不会走到这里。
	if mygo.IsDev() {
		go serveDevAPI(handler)
	}

	// 单实例：正式版与开发版各自独立（appTitle 做 key）。
	mygo.App.SetName(appTitle)
	if !mygo.App.RequestSingleInstanceLock() {
		return // 已有实例在跑：它会被唤醒，本进程直接退出
	}
	mygo.App.OnSecondInstance(func([]string, string) {
		core.RevealMainWindow()
	})

	mygo.App.WhenReady(func() {
		transparent := shellTransparent()
		// 前端要据此决定「画不画 32px 留白 + 自绘阴影 + CSS 圆角」：
		// 透明窗口靠留白透出桌面才好看；不透明窗口里留白只会变成一圈实色边。
		// 用 query 同步传，避免首帧先按一套渲染再跳成另一套。
		bg := "opaque"
		if transparent {
			bg = "transparent"
		}
		win := mygo.NewWindow(mygo.WindowOptions{
			Title:     appTitle,
			Width:     app.MinWindowWidth(),
			Height:    app.MinWindowHeight(),
			MinWidth:  app.MinWindowWidth(),
			MinHeight: app.MinWindowHeight(),
			// shell=desktop 是前端 hasDesktopShell() 的第一判据：不依赖 mygo 注入的
			// window.__mygo，也不依赖 location.protocol（Windows 上 scheme 被映射成
			// http://mygo.localhost，协议判据在那里必然失效）。
			URL: "/?windowBg=" + bg + "&shell=desktop",
			// 先隐藏：Ready 里按屏幕可用范围自适应后再 Show，避免启动闪一下超大窗口。
			Hidden:    true,
			Frameless: true,
			// 透明窗口 + 前端 CSS 圆角（与迁移前 Wails 版的观感一致，见 styles/base.css）。
			Transparent: transparent,
		})

		// 窗口/任务栏图标：appicon 已按 dev / 正式版构建选好 PNG。
		// GTK 可能在首帧前丢掉图标，就绪后再设一次（api-doc-mygo 的实测结论）。
		icon := appicon.Data
		if runtime.GOOS == "windows" {
			// Windows 的 CreateIconFromResourceEx 不缩放、只接受 ≤256×256 的 PNG，
			// 正式版那张 1024 的会静默失败（窗口与任务栏都看不到图标）。
			icon = appicon.WindowsData
		}
		setIcon := func() {
			if err := win.SetIcon(icon); err != nil {
				log.Printf("[icon] 设置图标失败: %v", err)
			}
		}
		setIcon()
		win.OnReadyToShow(setIcon)

		// 壳必须在跑内核生命周期之前装好：托盘回调与事件立刻会用到它。
		shell.Set(shell.NewNative(win))
		// 关闭守卫：前端确认未保存改动后调 SetQuitAllowed 放行。
		win.OnClose(func(e *mygo.CloseEvent) {
			if core.ShouldClose() {
				e.PreventDefault()
			}
		})

		core.Startup()
		core.Ready()

		if *dir != "" {
			info, err := core.InitCollection(*dir)
			log.Printf("[startup] -dir=%s err=%v", *dir, err)
			if err == nil && info != nil {
				if roots, e := core.ListCollections(); e == nil {
					log.Printf("[startup] roots=%d", len(roots))
				}
			}
		}
	})

	if err := mygo.App.Run(); err != nil {
		log.Fatal(err)
	}
}

// shellTransparent 决定窗口是否使用透明背景（配合前端 CSS 留白、圆角与自绘阴影）。
//
// **默认关闭**，理由来自实测：Deepin/X11 明明有合成器，但 mygo 的 Transparent 会让
// WebKit 的页面背景一起被合成掉 —— 窗口在、内容全透，用户看到的是「应用一闪而过」
// （进程还活着，只是什么都没画）。Wails 时代 Linux 只开了 WindowIsTranslucent、
// 没开 WebviewIsTransparent，所以没踩到这个坑。
//
// 透明是锦上添花、不可用却是严重故障，因此改为显式开关：
//
//	API_DOC_SHELL_TRANSPARENT=1 mygo dev     # 想要圆角+阴影时试
//	API_DOC_SHELL_OPAQUE=1      mygo dev     # 显式关闭（默认即关闭，保留兼容）
//
// 等真机逐项验证（X11 + Wayland、各合成器）通过后再考虑改默认。
func shellTransparent() bool {
	if os.Getenv("API_DOC_SHELL_OPAQUE") != "" {
		return false
	}
	return os.Getenv("API_DOC_SHELL_TRANSPARENT") != ""
}

// serveDevAPI 在 dev 模式下为 vite 的 /api 代理提供入口：同一套 handler、同一个 App 实例。
//
// 只绑回环，并且只放行「POST + JSON」与事件流 —— 这是「遥控整个应用」的入口，
// 不能让本机任意网页用简单请求（text/plain、form）打进来。
func serveDevAPI(h http.Handler) {
	addr := "127.0.0.1:8175"
	if v := os.Getenv("API_DOC_DEV_API_ADDR"); v != "" {
		addr = v
	}
	mux := http.NewServeMux()
	mux.HandleFunc("/api/", func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/api/events" {
			if r.Method != http.MethodPost {
				http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
				return
			}
			if !strings.HasPrefix(strings.ToLower(r.Header.Get("Content-Type")), "application/json") {
				http.Error(w, "unsupported media type", http.StatusUnsupportedMediaType)
				return
			}
		}
		h.ServeHTTP(w, r)
	})
	srv := &http.Server{Addr: addr, Handler: mux, ReadHeaderTimeout: 5 * time.Second}
	log.Printf("[dev] API 桥 %s（vite 的 /api 代理指向这里）", addr)
	if err := srv.ListenAndServe(); err != nil {
		log.Printf("[dev] API 桥不可用（%v）：开发态 IPC 会失败，检查是否被 cmd/devserver 占用", err)
	}
}

// serveEvents 把内核事件以 SSE 推给前端。
func serveEvents(core *app.App, w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "text/event-stream")
	w.Header().Set("Cache-Control", "no-cache")
	flusher, ok := w.(http.Flusher)
	if !ok {
		http.Error(w, "streaming unsupported", http.StatusInternalServerError)
		return
	}
	flusher.Flush()

	events, done := core.SubscribeEvents()
	defer done()
	notify := r.Context().Done()
	for {
		select {
		case ev := <-events:
			name, _ := ev["name"].(string)
			if name == "" {
				continue
			}
			data, _ := json.Marshal(map[string]any{"name": name, "payload": ev["payload"]})
			if _, err := fmt.Fprintf(w, "data: %s\n\n", data); err != nil {
				return
			}
			flusher.Flush()
		case <-notify:
			return
		}
	}
}
