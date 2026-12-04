// Markdown → HTML 渲染核心（只读预览用），替代 md-editor-v3 的 MdPreview。
//
// 为什么替换：实测 md-editor 的 MdPreview 在组件卸载后仍持有渲染出的整棵 DOM
// （400 KB 文档约 2.4 万节点，每份关闭后残留 24 MB 起，强 GC 也不回收；换成
// markdown-it + v-html 后同一内容残留为 0）。完整数据见 .doc 内存诊断报告 §4.9。
//
// 两条约束：
// 1) **不做任何按内容的缓存** —— 任何 Map/对象缓存都会重现"看过就留一份"的问题；
// 2) 高亮只注册常用语言 —— highlight.js 全量语言包会让包体和初始化成本都变大。
import MarkdownIt from 'markdown-it'
import hljs from 'highlight.js/lib/core'
import bash from 'highlight.js/lib/languages/bash'
import css from 'highlight.js/lib/languages/css'
import go from 'highlight.js/lib/languages/go'
import java from 'highlight.js/lib/languages/java'
import javascript from 'highlight.js/lib/languages/javascript'
import json from 'highlight.js/lib/languages/json'
import markdown from 'highlight.js/lib/languages/markdown'
import python from 'highlight.js/lib/languages/python'
import sql from 'highlight.js/lib/languages/sql'
import typescript from 'highlight.js/lib/languages/typescript'
import xml from 'highlight.js/lib/languages/xml'
import yaml from 'highlight.js/lib/languages/yaml'

const languages: Array<[string, Parameters<typeof hljs.registerLanguage>[1]]> = [
  ['bash', bash],
  ['shell', bash],
  ['sh', bash],
  ['css', css],
  ['go', go],
  ['java', java],
  ['javascript', javascript],
  ['js', javascript],
  ['json', json],
  ['markdown', markdown],
  ['md', markdown],
  ['python', python],
  ['py', python],
  ['sql', sql],
  ['typescript', typescript],
  ['ts', typescript],
  ['html', xml],
  ['xml', xml],
  ['yaml', yaml],
  ['yml', yaml],
]
for (const [name, lang] of languages) hljs.registerLanguage(name, lang)

const md = new MarkdownIt({
  // 与 md-editor 的既有行为保持一致：它的 sanitize 默认是恒等函数，等于不过滤原始 HTML。
  // 本次替换不改变安全边界；若要收紧，应单独评估（文档可能来自分享/导入）。
  html: true,
  linkify: true,
  highlight(code, lang) {
    const language = lang && hljs.getLanguage(lang) ? lang : ''
    if (!language) return ''
    try {
      return hljs.highlight(code, { language, ignoreIllegals: true }).value
    } catch {
      return ''
    }
  },
})

/** 渲染 Markdown 为 HTML。调用方负责用 v-html 挂载（并保证内容可信度与原来一致）。 */
export function renderMarkdown(text: string): string {
  return md.render(text)
}
