<script setup lang="ts">
// Markdown 只读预览的「大文档保护」包装。
//
// 为什么需要：预览会把整篇文档摊成 DOM（每行/每个列表项各一个节点）。实测一篇 1 MB
// 的文档会生成约 10 万个节点，按每节点 1～2 KB 计就是上百 MB —— 多标签后能吃到几百 MB。
// 超过阈值就不渲染，只给提示；用户点「仍要渲染预览」才真正渲染（切到别的文档自动复位）。
//
// 三处共用（文档页签 / 接口说明 / 分享浏览），阈值与文案只在这里定义一份。
import { MAX_MD_RENDER_BYTES } from '@/lib/textFormat'
import { MdPreview } from 'md-editor-v3'
import { computed, ref, watch } from 'vue'
import { useI18n } from 'vue-i18n'

const props = defineProps<{
  content: string
  language?: string
  theme?: 'light' | 'dark'
  previewTheme?: string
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
  <md-preview v-else v-bind="$attrs" :model-value="content" :language="language" :theme="theme"
    :preview-theme="previewTheme" :no-highlight="tooLarge" class="md-preview" />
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
