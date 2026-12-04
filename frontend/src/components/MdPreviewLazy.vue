<script setup lang="ts">
// Markdown 只读预览：大文档保护 + 渲染。
//
// 两个约束都来自实测（见 .doc 内存诊断报告）：
// 1) 预览会把整篇文档摊成 DOM（1 MB 约 10 万节点、400 KB 约 2.4 万节点），
//    超过阈值只显示占位提示，用户点「仍要渲染预览」才真正渲染；
// 2) 渲染必须用 markdown-it + v-html —— md-editor 的 MdPreview 在卸载后仍持有
//    整棵 DOM，每份文档残留 24 MB 起且强 GC 不回收（§4.9 的 A/B 结论）。
//
// 三处共用：文档页签（DocEditor）、接口说明（RequestDocsPane）、分享浏览（ShareBrowser）。
import { renderMarkdown } from '@/lib/mdRender'
import { MAX_MD_RENDER_BYTES } from '@/lib/textFormat'
import { computed, onBeforeUnmount, ref, watch } from 'vue'
import { useI18n } from 'vue-i18n'

const props = defineProps<{
  content: string
  /** 占位提示的 testid（默认 md.tooLarge） */
  testid?: string
  /** 「仍要渲染预览」按钮的 testid（默认 md.renderAnyway） */
  renderTestid?: string
}>()

const { t } = useI18n()

const tooLarge = computed(() => props.content.length > MAX_MD_RENDER_BYTES)
const tooLargeMB = computed(() => (props.content.length / 1048576).toFixed(1))

const forceRender = ref(false)
// 换了文档就复位：上一个文档点过「仍要渲染」不应影响下一个
watch(
  () => props.content,
  () => {
    forceRender.value = false
  },
)
const canRender = computed(() => !tooLarge.value || forceRender.value)

// 每次内容变化重新渲染；不做缓存（缓存会重现"看过就留一份"的内存问题）
const renderedHtml = computed(() => (canRender.value ? renderMarkdown(props.content) : ''))

// 图片点击放大：md-editor 的只读预览自带这个能力，换成自建渲染后要自己补。
// 只存当前放大的 src，关闭/卸载即清空，不持有 DOM。
const zoomSrc = ref('')

function onContentClick(e: MouseEvent): void {
  const el = e.target as HTMLElement | null
  if (el?.tagName === 'IMG') zoomSrc.value = (el as HTMLImageElement).src
}

onBeforeUnmount(() => {
  zoomSrc.value = ''
})
</script>

<template>
  <!-- 多根组件：attrs（class 等）不会自动继承，两个分支都显式绑定，保证父级的
       .md-preview 样式与 flex 布局照旧生效 -->
  <div v-if="!canRender" v-bind="$attrs" class="md-lazy" :data-testid="testid ?? 'md.tooLarge'">
    <p class="md-lazy-t">{{ t('docs.tooLargePreview', { mb: tooLargeMB }) }}</p>
    <button class="md-lazy-b" type="button" :data-testid="renderTestid ?? 'md.renderAnyway'"
      @click="forceRender = true">
      {{ t('docs.renderAnyway') }}
    </button>
  </div>
  <!-- md-preview 是父组件样式挂钩；md-raw 承载本组件的 Markdown 排版与高亮配色，
       刻意不复用 md-editor 的内部 class（那些样式分散且不在公开 API 内） -->
  <div v-else v-bind="$attrs" class="md-preview md-raw" v-html="renderedHtml" @click="onContentClick" />
  <Teleport to="body">
    <div v-if="zoomSrc" class="md-zoom" @click="zoomSrc = ''">
      <img :src="zoomSrc" alt="" />
    </div>
  </Teleport>
</template>

<style scoped>
/* 占位：保留与预览区一致的留白，避免整块空白像加载失败 */
.md-lazy {
  padding: 24px 16px;
  display: flex;
  flex-direction: column;
  align-items: flex-start;
  gap: 12px;
}

.md-lazy-t {
  margin: 0;
  color: var(--app-muted);
  font-size: 13px;
  line-height: 1.6;
}

.md-lazy-b {
  padding: 4px 12px;
  border: 1px solid var(--app-border);
  border-radius: 6px;
  background: none;
  color: var(--app-text-2);
  font-size: 12px;
  cursor: pointer;
}

.md-lazy-b:hover {
  background: var(--app-row-hover);
  color: var(--app-accent);
}
</style>

<style>
/* 代码高亮配色：highlight.js 输出的是 .hljs-* 类，md-editor 的样式里没有配色，
   这里按明暗各给一套，并限制在 .md-raw 容器内（不影响编辑态预览）。 */
/* Markdown 排版：不复用 md-editor 的内部样式（table/pre/blockquote 的样式并不在它公开的
   style.css / preview.css 里），自己维护一套，随主题变量走。 */
.md-raw {
  font-size: 14px;
  line-height: 1.7;
  color: var(--app-text);
  word-wrap: break-word;
  overflow-wrap: anywhere;
}

.md-raw > :first-child {
  margin-top: 0;
}

.md-raw > :last-child {
  margin-bottom: 0;
}

.md-raw h1,
.md-raw h2,
.md-raw h3,
.md-raw h4,
.md-raw h5,
.md-raw h6 {
  margin: 1.2em 0 0.6em;
  font-weight: 600;
  line-height: 1.3;
}

.md-raw h1 {
  font-size: 1.8em;
  padding-bottom: 0.3em;
  border-bottom: 1px solid var(--app-border);
}

.md-raw h2 {
  font-size: 1.45em;
  padding-bottom: 0.25em;
  border-bottom: 1px solid var(--app-border);
}

.md-raw h3 {
  font-size: 1.2em;
}

.md-raw p {
  margin: 0.7em 0;
}

.md-raw a {
  color: var(--app-accent);
  text-decoration: none;
}

.md-raw a:hover {
  text-decoration: underline;
}

.md-raw ul,
.md-raw ol {
  margin: 0.6em 0;
  padding-left: 1.6em;
}

.md-raw li {
  margin: 0.25em 0;
}

.md-raw blockquote {
  margin: 0.8em 0;
  padding: 0.2em 1em;
  border-left: 3px solid var(--app-border-strong);
  background: var(--app-code-bg);
  color: var(--app-muted);
}

.md-raw table {
  display: block;
  max-width: 100%;
  overflow: auto;
  margin: 0.8em 0;
  border-collapse: collapse;
}

.md-raw th,
.md-raw td {
  padding: 6px 12px;
  border: 1px solid var(--app-border);
}

.md-raw th {
  background: var(--app-code-bg);
  font-weight: 600;
}

.md-raw code {
  padding: 0.15em 0.35em;
  font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 0.92em;
  background: var(--app-code-bg);
  border-radius: 4px;
}

.md-raw pre {
  margin: 0.8em 0;
  padding: 10px 14px;
  overflow: auto;
  background: var(--app-code-bg);
  border: 1px solid var(--app-border);
  border-radius: 6px;
}

.md-raw pre code {
  padding: 0;
  background: none;
  font-size: 0.92em;
}

.md-raw hr {
  margin: 1.2em 0;
  border: none;
  border-top: 1px solid var(--app-border);
}

.md-raw img {
  max-width: 100%;
}

/* 图片放大层：点击遮罩关闭；不改变任何布局 */
.md-zoom {
  position: fixed;
  inset: 0;
  z-index: 3000;
  display: flex;
  align-items: center;
  justify-content: center;
  padding: 32px;
  background: rgba(0, 0, 0, 0.72);
  cursor: zoom-out;
}

.md-zoom img {
  max-width: 92vw;
  max-height: 92vh;
  box-shadow: 0 8px 32px rgba(0, 0, 0, 0.4);
}

/* 高亮配色 */
.md-raw {
  --hljs-kw: #0b6b3a;
  --hljs-str: #b45309;
  --hljs-num: #9333ea;
  --hljs-cmt: #6b7280;
  --hljs-fn: #1d4ed8;
}

:root[data-theme='dark'] .md-raw {
  --hljs-kw: #56d364;
  --hljs-str: #e3b341;
  --hljs-num: #d2a8ff;
  --hljs-cmt: #8b949e;
  --hljs-fn: #79c0ff;
}

.md-raw .hljs-keyword,
.md-raw .hljs-built_in,
.md-raw .hljs-type {
  color: var(--hljs-kw);
}

.md-raw .hljs-string,
.md-raw .hljs-attr,
.md-raw .hljs-regexp {
  color: var(--hljs-str);
}

.md-raw .hljs-number,
.md-raw .hljs-literal {
  color: var(--hljs-num);
}

.md-raw .hljs-comment {
  color: var(--hljs-cmt);
  font-style: italic;
}

.md-raw .hljs-title,
.md-raw .hljs-function .hljs-title {
  color: var(--hljs-fn);
}
</style>
