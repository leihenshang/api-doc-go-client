import vue from '@vitejs/plugin-vue'
import { defineConfig } from 'vite'

// 浏览器开发模式：`npm run dev` + `go run ./cmd/devserver`，
// /api 由 vite 代理到 devserver（与桌面壳共用 internal/ipcbridge 的 HTTP 桥）。
export default defineConfig({
  plugins: [vue()],
  resolve: {
    alias: { '@': '/src' },
  },
  server: {
    port: 5275,
    proxy: {
      '/api': 'http://127.0.0.1:8175',
      // 文档图片（Markdown 本地图片）：devserver 的只读路由
      '/doc-assets': 'http://127.0.0.1:8175',
    },
  },
})
