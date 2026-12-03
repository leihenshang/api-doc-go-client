// 大文档保护：Markdown 预览会把整篇文档摊成 DOM（每行/每个列表项一个节点），
// 几 MB 的文档能生成几万个节点、吃掉上百 MB。超过 512 KB 就不渲染，只给提示。
import { patchSettings } from '../helpers/api'
import { expect, test } from '../helpers/app'
import { openCollection, treeRow } from '../helpers/ui'

test('[E27] 超大文档跳过预览渲染，只提示并可手动开启', async ({ page, app }) => {
  await app.newCollection('basic')

  // ≈1 MB 正文：明显超过 512 KB 阈值
  const unit = '## 小节\n\n一段用于撑大文档的正文，包含 **粗体** 与 `code`。\n\n'
  const content = unit.repeat(Math.ceil((1024 * 1024) / unit.length))
  const doc = await app.ipc<{ uid: string; name: string; path: string; icon: string }>(
    'CreateDoc',
    'big-doc',
    '',
  )
  await app.ipc('SaveDoc', { ...doc, content })

  // 默认就是只读预览，这里显式保证（设置里可能被别的用例改成分屏）
  await patchSettings(app, { mdEditorMode: 'readonly' })
  await openCollection(page, app)

  const before = await page.evaluate(() => document.querySelectorAll('*').length)
  await treeRow(page, 'big-doc').click()

  await expect(page.getByTestId('doc.tooLarge')).toBeVisible()
  // 没有渲染正文：document 里不该出现正文片段
  await expect(page.locator('body')).not.toContainText('一段用于撑大文档的正文')

  const after = await page.evaluate(() => document.querySelectorAll('*').length)
  // 真渲染时这篇文档会产生几万个节点；跳过渲染只增加界面骨架
  expect(after - before).toBeLessThan(1500)

  // 对照：手动开启渲染后，这篇 1 MB 文档实测约 10 万节点（跳过渲染时接近 0）。
  // 这就是省下来的内存来源 —— 每节点 1～2 KB，单文档即上百 MB。
  await page.getByTestId('doc.renderAnyway').click()
  await expect(page.locator('body')).toContainText('一段用于撑大文档的正文')
  const rendered = await page.evaluate(() => document.querySelectorAll('*').length)
  expect(rendered).toBeGreaterThan(after * 10)
})
