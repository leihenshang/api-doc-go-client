// 大响应保护：JSON 树是内存的主要放大源，超过阈值不再解析。
// 实测 JSON.parse 出来的对象树约为文本的 2.8 倍（见 JsonTree 的 MAX_PARSE_BYTES），
// 多标签叠加后单个几十 MB 的响应会让整机内存涨到几百 MB。
import { expect, test } from '../helpers/app'
import { patchRequest } from '../helpers/api'
import type { AppFixture } from '../helpers/app'
import type { Page } from '@playwright/test'
import { openCollection, openRequest, send } from '../helpers/ui'

const PING_UID = '33333333-3333-4333-8333-333333333333' // basic 种子里的 ping 请求

async function sendUrl(page: Page, app: AppFixture, url: string): Promise<void> {
  await patchRequest(app, PING_UID, { url })
  await page.getByTestId('req.url').fill(url) // 发送用的是编辑器里的草稿，UI 与磁盘要一致
  await page.getByTestId('req.url').blur()
  await send(page)
}

test.describe('大响应保护：JSON 树按体积跳过', () => {
  test('[E26] 超过 2MB 不建树，并提示切原始视图；小响应不受影响', async ({ page, app }) => {
    await app.newCollection('basic')
    await openCollection(page, app)
    await openRequest(page, 'ping')


    // 每行约 32 字节，90000 行 ≈ 2.9MB：超过前端 2MB 的建树阈值，
    // 但还没到 Go 侧 4MB 的截断上限（被截断也能触发阈值，只是断言会失真）
    await sendUrl(page, app, '{{host}}/json/big?rows=90000')
    await expect(page.getByTestId('resp.status')).toContainText('200')
    // 先确认体积真的过了阈值，否则这条用例等于没测（状态栏显示 KB 换算后的体积）
    await expect(page.getByTestId('resp.meta')).toHaveText(/3\.\d MB/)
    // 显式切到美化视图：不同会话的默认视图可能不同，这里只验证阈值行为
    await page.getByTestId('resp.pretty').click()
    await expect(page.getByTestId('json.tooLarge')).toBeVisible()
    // 一行都不渲染 —— 省内存的关键就在这里（解析与遍历都跳过了）
    await expect(page.locator('[data-testid="resp.json"] .jr')).toHaveCount(0)

    // 阈值不能误伤常用响应：几十 KB 的 JSON 仍然正常出树
    await sendUrl(page, app, '{{host}}/json/big?rows=50')
    await expect(page.getByTestId('resp.status')).toContainText('200')
    await expect(page.getByTestId('json.tooLarge')).toHaveCount(0)
    await expect(page.locator('[data-testid="resp.json"] .jr').first()).toBeVisible()
  })
})
