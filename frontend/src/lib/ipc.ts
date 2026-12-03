// 与 Go 侧通信的唯一入口：POST /api/App/<Method>（body 为参数数组）。
//   - 桌面壳（mygo）：自定义 scheme mygo://localhost 下的同源 fetch；
//   - 浏览器开发：vite 代理到 cmd/devserver。
// 两种形态走同一套 App 方法与同一套 HTTP 桥，前端不感知壳的差异。
import { i18n } from '@/i18n'
import type {
  AuthzDecision,
  CollectionInfo,
  CollectionSummary,
  CollectionDefaults,
  ConflictDetail,
  UpdateInfo,
  ConflictItem,
  CookieInfo,
  DocEntry,
  Env,
  EnvVar,
  ExportOptions,
  ExportSelection,
  FieldMapping,
  ShareApi,
  ShareBundle,
  GrpcDefault,
  GrpcFieldInfo,
  GrpcProtoFile,
  GrpcSchema,
  HistoryEntry,
  ImportSummary,
  IndexNode,
  McpAuditPage,
  McpAuditQuery,
  MCPGrant,
  MCPStatus,
  MockStatus,
  RequestDoc,
  ResolveResult,
  ResponseDoc,
  ResponseExample,
  RunCollectionOptions,
  RunReport,
  SendResult,
  ServerProject,
  Settings,
  SyncBindInfo,
  SyncBindReq,
  SyncReport,
  SyncStatus,
  TrashEntry,
  TrashPreview,
} from '@/types'

/**
 * 是否运行在桌面壳内：窗口控制与窗口背景等能力仅桌面端可用。
 *
 * 判据（按可靠性排序）：
 *  1. 壳在启动 URL 上打的 `?shell=desktop` —— 由 Go 侧的 WindowOptions.URL 拼好，
 *     不依赖任何注入时机；
 *  2. mygo 注入的 bridge（`window.__mygo`）；
 *  3. `location.protocol === 'mygo:'`（Linux 生产环境的兜底）。
 *
 * 为什么不能只看协议：Windows 上 mygo 的自定义 scheme 走
 * `http://<scheme>.localhost/`（internal/windows/webview.go），协议永远是 http:，
 * 只比协议会把桌面窗口判成浏览器态 —— 于是窗口控制按钮整组不渲染、
 * 也不画 32px 窗口留白。
 *
 * 为什么只求值一次：windowCtl 的每个动作都会调它，若每次重算，URL 参数一旦被
 * 路由或重写丢掉，最小化 / 最大化就会静默失效。
 */
const desktopShell: boolean = (() => {
  const w = window as unknown as { __mygo?: unknown }
  if (w.__mygo !== undefined) return true
  if (new URLSearchParams(location.search).get('shell') === 'desktop') return true
  return location.protocol === 'mygo:'
})()

export function hasDesktopShell(): boolean {
  return desktopShell
}

/**
 * 运行平台（同步判断，保证首帧就用对样式）：windows / darwin / linux / other。
 *
 * 用 UA 而不是 `runtime.Environment()`：后者是异步 IPC，等它返回时首帧已经画完，
 * 会先闪一下别平台的窗口留白。桌面壳里的 UA 由系统 WebView 给出
 * （Windows 是 WebView2，串里必有 "Windows"），区分三端足够可靠。
 */
export function runtimePlatform(): 'windows' | 'darwin' | 'linux' | 'other' {
  const ua = navigator.userAgent
  if (ua.includes('Windows')) return 'windows'
  if (ua.includes('Macintosh') || ua.includes('Mac OS X')) return 'darwin'
  if (ua.includes('Linux') || ua.includes('X11')) return 'linux'
  return 'other'
}

/** 事件桥（GET /api/events）：按事件名分发，多条 handler 共用一条连接。
 * 桌面壳与 devserver 都由 Go 侧提供这条流，所以两种形态走同一条路径。 */
let eventSource: EventSource | null = null
const eventHandlers = new Map<string, Set<(payload: unknown) => void>>()

function ensureEventSource(): void {
  if (eventSource) return
  eventSource = new EventSource('/api/events')
  eventSource.onmessage = (ev) => {
    try {
      const { name, payload } = JSON.parse(ev.data) as { name: string; payload: unknown }
      eventHandlers.get(name)?.forEach((h) => h(payload))
    } catch {
      // 忽略坏帧
    }
  }
}

export function onAppEvent(name: string, handler: (payload: unknown) => void): void {
  ensureEventSource()
  if (!eventHandlers.has(name)) eventHandlers.set(name, new Set())
  eventHandlers.get(name)?.add(handler)
}

/** 自绘标题栏的窗口控制（无边框模式下替代系统装饰）。浏览器态没有窗口，全部 no-op。 */
export const windowCtl = {
  minimise: (): void => {
    if (hasDesktopShell()) void call<null>('WindowMinimise')
  },
  toggleMaximise: (): void => {
    if (hasDesktopShell()) void call<null>('WindowToggleMaximise')
  },
  // 先放行关闭守卫（见 Go 侧 ShouldClose）再 Quit，避免程序化退出被 Alt+F4 拦截逻辑挡住
  quit: async (): Promise<void> => {
    if (!hasDesktopShell()) return
    await call<null>('SetQuitAllowed', true)
    await call<null>('Quit')
  },
  // 任务栏驻留开启时的「关闭」：隐藏窗口（数据仍在，托盘菜单可再唤出）
  hideToTray: (): void => {
    if (hasDesktopShell()) void call<null>('HideToTray')
  },
  isMaximised: async (): Promise<boolean> => {
    if (!hasDesktopShell()) return false
    return (await call<boolean>('WindowIsMaximised')) === true
  },
}

async function call<T>(method: string, ...args: unknown[]): Promise<T> {
  // 反射桥要求：POST + application/json（跨站简单请求打不进来）。
  // 若 devserver 用 -token 启动（绑非回环地址时必填），令牌从 localStorage 读并随请求带上。
  const headers: Record<string, string> = { 'Content-Type': 'application/json' }
  const devToken = localStorage.getItem('dev.token')
  if (devToken) headers['X-Dev-Token'] = devToken
  const res = await fetch(`/api/App/${method}`, {
    method: 'POST',
    headers,
    body: JSON.stringify(args),
  })
  const text = await res.text()
  // 壳的 scheme handler 未接线时（例如直接打开 dist 里的 index.html），这里给出可定位的报错
  // 而不是把 HTML 当 JSON 解析后抛一个看不懂的异常。
  if (!res.ok || !text.trim().startsWith('{')) {
    throw new Error(i18n.global.t('ipc.callFailed', { method, status: res.status }))
  }
  const payload = JSON.parse(text) as { ok: boolean; data?: T; error?: string }
  if (!payload.ok) {
    throw new Error(payload.error ?? i18n.global.t('ipc.callFailedGeneric'))
  }
  return payload.data as T
}

// Go 侧 nil 切片会序列化为 null（params/headers/body.form/envs/tree），
// 在 IPC 边界统一归一化，组件层可直接按 types.ts 的必填数组契约使用。
function normalizeRequest(r: RequestDoc): RequestDoc {
  return {
    ...r,
    params: r.params ?? [],
    headers: r.headers ?? [],
    auth: r.auth ?? { type: 'none' },
    body: {
      type: r.body?.type ?? 'none',
      raw: r.body?.raw ?? '',
      // data（Bruno 结构化 JSON 体）必须原样保留：之前在这里被剥掉，
      // 导致导入 Bruno 后再保存/同步时 body.data 丢失（T5）。
      data: r.body?.data ?? '',
      form: r.body?.form ?? [],
      // descs（JSON 体字段备注，share Body.Descs）同样必须在边界保留：
      // 之前被重建剥掉，重载后表格视图备注与生成文档的请求体表丢备注。
      descs: r.body?.descs,
      // fields（请求体字段表格，share Body.Fields）是表格的唯一真源：
      // 边界重建漏掉它，重载后用户手写的整张表凭空消失。
      fields: r.body?.fields ?? [],
    },
    // grpc 段的 imports/metadata 同样是可省略字段（Go 侧 omitempty）：归一成数组，界面免判空
    grpc: r.grpc
      ? { ...r.grpc, imports: r.grpc.imports ?? [], metadata: r.grpc.metadata ?? [] }
      : null,
  }
}

function normalizeInfo(info: CollectionInfo): CollectionInfo {
  return {
    ...info,
    tree: info.tree ?? [],
    envs: (info.envs ?? []).map((e) => ({ ...e, vars: e.vars ?? [] })),
  }
}

/** 多根概要：树的形状与 CollectionInfo 一致，这里逐项归一化（null 树会让渲染层炸）。 */
function normalizeSummaries(list: CollectionSummary[] | null): CollectionSummary[] {
  return (list ?? []).map((s) => ({ ...s, info: normalizeInfo(s.info) }))
}

function normalizeSend(res: SendResult): SendResult {
  return { ...res, headers: res.headers ?? [], warnings: res.warnings ?? [] }
}

function normalizeResolve(res: ResolveResult): ResolveResult {
  return { ...res, missing: res.missing ?? [], values: res.values ?? {} }
}

function normalizeExample(ex: ResponseExample): ResponseExample {
  return {
    ...ex,
    request: {
      ...ex.request,
      headers: ex.request?.headers ?? [],
      body: {
        type: ex.request?.body?.type ?? 'none',
        raw: ex.request?.body?.raw ?? '',
        data: ex.request?.body?.data ?? '',
        form: ex.request?.body?.form ?? [],
        // 历史快照的请求体也会被重建：这里同样必须保留 fields，否则回看历史时表格为空。
        fields: ex.request?.body?.fields ?? [],
      },
    },
    response: { ...ex.response, headers: ex.response?.headers ?? [] },
  }
}

export const api = {
  /** 是否开发版构建（dev 标签）：标题栏 dev 气泡与 -dev 窗口标题用。 */
  isDev: () => call<boolean>('IsDev'),
  pickDirectory: () => call<string>('PickDirectory'),
  pickFile: () => call<string>('PickFile'),
  /** 打开工作目录（多根：追加并置为活动根；同一目录重复打开是幂等的）。 */
  /** 没有打开任何集合时，创建并打开默认集合（配置目录下），返回集合信息 */
  ensureDefaultCollection: () => call<CollectionInfo>('EnsureDefaultCollection'),
  /** 用户确认后初始化「有内容但无 opencollection.yml」的目录，随后直接打开 */
  initCollection: (dir: string) => call<CollectionInfo>('InitCollection', dir),
  openCollection: (dir: string) => call<CollectionInfo>('OpenCollection', dir).then(normalizeInfo),
  /** 在 oldDir 的父目录里按 uid 找改名 / 移动后的同一集合（空串 = 没找到）。 */
  findCollectionDir: (oldDir: string, uid: string) => call<string>('FindCollectionDir', oldDir, uid),
  /** 全部已打开的工作目录（按打开顺序），用于侧栏单树多根。 */
  listCollections: () => call<CollectionSummary[] | null>('ListCollections').then(normalizeSummaries),
  /** 当前活动根的标识（空串 = 未打开任何目录）。 */
  activeCollection: () => call<string>('ActiveCollection'),
  /** 切换活动根（集合级动作都作用于活动根）。 */
  setActiveCollection: (root: string) => call<null>('SetActiveCollection', root),
  /** 关闭一个工作目录（其它根不受影响）。 */
  closeCollection: (root: string) => call<null>('CloseCollection', root),
  /** 拖动集合调整侧栏根行顺序（roots 传 ListCollections 的 root，按目标顺序）。 */
  reorderCollections: (roots: string[]) => call<null>('ReorderCollections', roots),
  /** 在系统文件管理器中打开该工作目录。 */
  revealInFolder: (root: string) => call<null>('RevealInFolder', root),
  /** 重载指定工作目录（外部改动 / git 操作后）；不传 = 活动根。 */
  reloadCollectionOf: (root = '') => call<CollectionInfo>('ReloadCollectionOf', root).then(normalizeInfo),
  reload: () => call<CollectionInfo>('ReloadCollection').then(normalizeInfo),
  createRequest: (folder: string, name: string, method: string) =>
    call<RequestDoc>('CreateRequest', folder, name, method).then(normalizeRequest),
  /** 在同一分组内复制请求：显示名自动加「复制N」，返回副本。 */
  cloneRequest: (uid: string) => call<RequestDoc>('CloneRequest', uid).then(normalizeRequest),
  /** 新建流程：把内存草稿落盘成新请求（uid/路径/序号由集合层分配）。 */
  createRequestFromDraft: (folder: string, name: string, doc: RequestDoc) =>
    call<RequestDoc>('CreateRequestFromDraft', folder, name, doc).then(normalizeRequest),
  /** 导入 cURL：把 curl 命令解析成请求草稿（不落盘）。 */
  parseCurl: (text: string) => call<RequestDoc>('ParseCurl', text).then(normalizeRequest),
  /** gRPC：选择 .proto 定义（可多选，带 .proto 过滤；桌面端原生对话框）。 */
  pickGrpcProtos: () => call<string[] | null>('PickGrpcProtoFiles').then((v) => v ?? []),
  /** gRPC：导入 .proto（先编译校验，成功才复制进集合 protos/ 并重新解析；失败不落盘）。 */
  importGrpcProtos: (files: string[], imports: string[]) =>
    call<GrpcSchema>('ImportGrpcProtos', files, imports),
  /** gRPC：集合内已导入的定义清单（免点文件选择器）。 */
  listGrpcProtos: () => call<GrpcProtoFile[] | null>('ListGrpcProtos').then((v) => v ?? []),
  /** gRPC：删除集合内的定义（引用检查由界面负责）。 */
  removeGrpcProto: (rel: string) => call<null>('RemoveGrpcProto', rel),
  /** gRPC：解析请求里已保存的定义（打开请求 / 更新定义后调用，命中缓存）。 */
  loadGrpcSchema: (protoRel: string, imports: string[]) =>
    call<GrpcSchema>('LoadGrpcSchema', protoRel, imports),
  /** gRPC：入参消息的字段提示（Message 分段；G5.4）。 */
  grpcMessageFields: (protoRel: string, imports: string[], service: string, method: string) =>
    call<GrpcFieldInfo[] | null>('GrpcMessageFields', protoRel, imports, service, method).then((v) => v ?? []),
  /** gRPC：按定义校验请求消息（Message 分段的内联提示；G5.3）。空串 = 通过。 */
  grpcValidateMessage: (protoRel: string, imports: string[], service: string, method: string, message: string) =>
    call<string>('GrpcValidateMessage', protoRel, imports, service, method, message),
  /** gRPC：按定义生成请求消息样例（protojson 文本；G5.2）。 */
  grpcSampleMessage: (protoRel: string, imports: string[], service: string, method: string) =>
    call<string>('GrpcSampleMessage', protoRel, imports, service, method),
  /** gRPC：集合级默认定义（P8；未配置返回 null）。 */
  getGrpcDefault: () => call<GrpcDefault | null>('GetGrpcDefault'),
  /** gRPC：写集合级默认定义（proto 为空 = 清除）。 */
  setGrpcDefault: (proto: string, imports: string[]) => call<null>('SetGrpcDefault', proto, imports),
  /** 集合级公共请求头/认证（清单 defaults 段）；未配置时返回空结构。 */
  getCollectionDefaults: () => call<CollectionDefaults>('GetCollectionDefaults'),
  /** 保存集合级公共请求头/认证（全空 = 清除 defaults 段）。 */
  setCollectionDefaults: (d: CollectionDefaults) => call<null>('SetCollectionDefaults', d),
  /** 字段字典：当前集合的条目（项目级，随集合同步）。 */
  listFieldMappings: () => call<FieldMapping[] | null>('ListFieldMappings').then((v) => v ?? []),
  /** 字段字典：新增或更新一条（uid 为空 = 新建），返回落盘后的条目。 */
  saveFieldMapping: (fm: FieldMapping) => call<FieldMapping | null>('SaveFieldMapping', fm),
  /** 字段字典：删除一条。 */
  deleteFieldMapping: (uid: string) => call<null>('DeleteFieldMapping', uid),
  createFolder: (parent: string, name: string) => call<null>('CreateFolder', parent, name),
  renameFolder: (uid: string, name: string) => call<null>('RenameFolder', uid, name),
  deleteFolder: (uid: string) => call<null>('DeleteFolder', uid),
  /** 递归删除分组：整棵进 .trash（前端须先勾选「删除所有子项」）。 */
  deleteFolderTree: (uid: string) => call<null>('DeleteFolderTree', uid),
  readRequest: (uid: string) => call<RequestDoc>('ReadRequest', uid).then(normalizeRequest),
  saveRequest: (r: RequestDoc) => call<null>('SaveRequest', r),
  renameRequest: (uid: string, name: string) => call<null>('RenameRequest', uid, name),
  moveRequest: (uid: string, destFolder: string) => call<null>('MoveRequest', uid, destFolder),
  moveFolder: (uid: string, destParent: string) => call<null>('MoveFolder', uid, destParent),
  /**
   * 拖动排序：把节点放到目标分组的指定位置（beforeUID 空 = 同类型末尾）。
   * 与 moveRequest/moveDoc/moveFolder 的区别：同时改上级并按落点重排同层 seq。
   */
  arrangeNode: (uid: string, destFolder: string, beforeUID: string) =>
    call<null>('ArrangeNode', uid, destFolder, beforeUID),
  /** 跨工作目录移动请求：目标侧重建（新 uid/路径），源文件进源集合 .trash；返回新 uid。 */
  moveRequestToCollection: (srcRoot: string, uid: string, destRoot: string, destFolder: string) =>
    call<string>('MoveRequestToCollection', srcRoot, uid, destRoot, destFolder),
  /**
   * 跨工作目录移动分组（连同其下子分组与请求）：目标侧整棵重建，源分组进源集合 .trash。
   * 返回**被搬走的源请求 uid**（界面据此清掉源根里已失效的标签）。
   */
  moveFolderToCollection: (srcRoot: string, uid: string, destRoot: string, destParent: string) =>
    call<string[]>('MoveFolderToCollection', srcRoot, uid, destRoot, destParent),
  deleteRequest: (uid: string) => call<null>('DeleteRequest', uid),
  saveEnv: (env: Env) => call<null>('SaveEnv', env),
  /** 检查更新：查 GitHub 最新 Release，与当前版本比较 */
  checkUpdate: (current: string) => call<UpdateInfo>('CheckUpdate', current),
  /** 下载安装包到 ~/Downloads，返回本地路径 */
  downloadUpdate: (assetUrl: string, name: string) => call<string>('DownloadUpdate', assetUrl, name),
  /** 交给系统安装器打开 deb（需要用户确认提权） */
  installUpdate: (path: string) => call<null>('InstallUpdate', path),
  /** 只读打开分享链接（免登录）：拉取项目/分组/接口/文档快照，不落盘 */
  fetchShare: (shareUrl: string) => call<ShareBundle>('FetchShare', shareUrl),
  /** 用分享里的接口发一次请求（不写本地历史） */
  sendSharedRequest: (a: ShareApi, envName: string) =>
    call<SendResult>('SendSharedRequest', a, envName).then(normalizeSend),
  /** 全局变量（服务端 scope=3 的只读镜像，落在集合根 globals.yml） */
  listGlobals: () => call<EnvVar[]>('ListGlobals'),
  /** 给环境改名：两个文件（主文件 + secrets）一起搬，旧文件进 .trash */
  renameEnv: (oldName: string, newName: string) => call<null>('RenameEnv', oldName, newName, ''),
  deleteEnv: (name: string) => call<null>('DeleteEnv', name),
  send: (r: RequestDoc, envName: string) => call<SendResult>('SendRequest', r, envName).then(normalizeSend),
  cancelSend: (uid: string) => call<null>('CancelSend', uid),
  saveResponseBody: (defaultName: string, binary: boolean, body: string) =>
    call<string>('SaveResponseBody', defaultName, binary, body),
  listResponseExamples: (reqUid: string) =>
    call<ResponseExample[] | null>('ListResponseExamples', reqUid).then((v) => (v ?? []).map(normalizeExample)),
  saveResponseExample: (r: RequestDoc, name: string, res: SendResult) =>
    call<ResponseExample>('SaveResponseExample', r, name, res).then(normalizeExample),
  deleteResponseExample: (reqUid: string, exampleUid: string) =>
    call<null>('DeleteResponseExample', reqUid, exampleUid),
  // 响应字段 UI → 请求模型 RespDoc（落盘并随同步往返）
  updateResponseDoc: (uid: string, doc: ResponseDoc) =>
    // 快照字段必须一并下发（item 18）：曾因只重建 type/params/sample 而丢 status/headers；
    // contentType 同理（否则编辑字段/数据时会把「响应类型」重置回 json）。
    call<null>('UpdateResponseDoc', {
      uid,
      type: doc.type,
      params: doc.params,
      sample: doc.sample,
      contentType: doc.contentType,
      status: doc.status,
      headers: doc.headers,
    }),
  resolveText: (text: string, envName: string) =>
    call<ResolveResult>('ResolveText', text, envName).then(normalizeResolve),
  getSettings: () => call<Settings>('GetSettings'),
  saveSettings: (s: Settings) => call<null>('SaveSettings', s),
  /** MCP 默认端口（后端按构建标签下发，前端不写死） */
  mcpPortDefault: () => call<number>('MCPPortDefault'),
  mcpStatus: () => call<MCPStatus>('MCPStatusText'),
  applyMCPSettings: () => call<MCPStatus>('ApplyMCPSettings'),
  regenerateMCPToken: () => call<MCPStatus>('RegenerateMCPToken'),
  /** T2：对风险工具授权弹窗给出决策 */
  answerMCPAuthz: (id: string, decision: AuthzDecision) =>
    call<null>('AnswerMCPAuthz', id, decision),
  /** T2：「始终允许」授权清单管理 */
  listMCPGrants: () => call<MCPGrant[] | null>('ListMCPGrants').then((v) => v ?? []),
  removeMCPGrant: (tool: string, project: string) =>
    call<null>('RemoveMCPGrant', tool, project),
  clearMCPGrants: () => call<null>('ClearMCPGrants'),
  /** T3：MCP 调用审计查询/导出/清空 */
  listMCPAudit: (q: McpAuditQuery) => call<McpAuditPage>('ListMCPAudit', q),
  exportMCPAudit: (dest = '') => call<string>('ExportMCPAudit', dest),
  clearMCPAudit: () => call<null>('ClearMCPAudit'),
  listHistory: (limit: number) => call<HistoryEntry[] | null>('ListHistory', limit).then((v) => v ?? []),
  clearHistory: () => call<null>('ClearHistory'),
  /** 回收站列表（item 20；root 空 = 活动工作区）。 */
  listTrash: (root = '') => call<TrashEntry[] | null>('ListTrashFor', root).then((v) => v ?? []),
  /** 预览回收站条目（item 21）：文件给内容（截断），目录给文件清单。 */
  previewTrash: (file: string, root = '') => call<TrashPreview | null>('PreviewTrashFor', root, file),
  /** 彻底删除回收站条目（item 21；不可恢复，调用前必须二次确认）。 */
  deleteFromTrash: (file: string, root = '') => call<null>('DeleteFromTrash', file, root),
  /** 恢复回收站条目：targetRoot 空 = 原工作区原位；否则恢复到指定（已打开）工作区的同一相对路径。 */
  restoreTrash: (file: string, root = '', targetRoot = '') =>
    call<string>('RestoreTrash', file, root, targetRoot),
  listCookies: () => call<CookieInfo[] | null>('ListCookies').then((v) => v ?? []),
  clearCookies: () => call<null>('ClearCookies'),
  deleteCookie: (domain: string, name: string, path: string) =>
    call<null>('DeleteCookie', domain, name, path),
  searchIndex: (q: string, limit = 200) => call<IndexNode[] | null>('SearchIndex', q, limit).then((v) => v ?? []),
  // 按工作目录检索索引（root 为空 = 活动根）；多根侧栏/面板逐根取 URL·方法·路径命中集
  searchIndexFor: (root: string, q: string, limit = 200) =>
    call<IndexNode[] | null>('SearchIndexFor', root, q, limit).then((v) => v ?? []),
  /** 预留（无 UI 入口）：对应 Go 门面 RebuildIndex，索引现由文件监听/保存自动维护；保留桥接以便手动重建排障。 */
  rebuildIndex: () => call<null>('RebuildIndex'),
  generateCode: (lang: string, envName: string, r: RequestDoc) =>
    call<string>('GenerateCode', lang, envName, r),
  importCollection: (parent: string, format: string, text: string) =>
    call<ImportSummary>('ImportCollection', parent, format, text),
  importBrunoDir: (srcDir: string) => call<ImportSummary>('ImportBrunoDir', srcDir),
  exportDoc: (format: string, defaultName: string) => call<string>('ExportDoc', format, defaultName),
  /** 按范围导出（markdown / html）：只导出选中的目录 / 请求 / 文档。 */
  exportDocSelected: (format: string, defaultName: string, sel: ExportSelection) =>
    call<string>('ExportDocSelected', format, defaultName, sel),
  /** 按选项导出（HTML 可把本地/网络图片内联成单文件）。 */
  exportDocWithOptions: (format: string, defaultName: string, opts: ExportOptions) =>
    call<string>('ExportDocWithOptions', format, defaultName, opts),
  /** 只生成 HTML 内容、不落盘：供「打印为 PDF」在 iframe 里渲染后调系统打印。 */
  buildDocHTML: (opts: ExportOptions) => call<string>('BuildDocHTML', opts),
  /** RM-02：运行当前集合（读取磁盘文件），返回逐请求报告。 */
  runCollection: (opts: RunCollectionOptions) => call<RunReport>('RunCollection', opts),
  /** 导出最近一次运行报告（junit / json / text）。 */
  exportRunReport: (format: string, defaultName: string) => call<string>('ExportRunReport', format, defaultName),
  startMock: (port: number) => call<MockStatus>('StartMock', port),
  stopMock: () => call<null>('StopMock'),
  mockStatus: () => call<MockStatus>('MockStatus'),
  // 预留（无 UI 入口）：活动根版同步门面。多根改造后 UI 一律走下面的 *For 变体（显式传根），
  // 这几个「隐式活动根」入口保留以维持与 Go 门面的契约对齐，暂无调用方。
  getSyncBind: () => call<SyncBindInfo>('GetSyncBind'),
  setSyncBind: (serverUrl: string, projectId: number, mode: string, token: string) =>
    call<SyncBindInfo>('SetSyncBind', serverUrl, projectId, mode, token),
  unbindSync: () => call<null>('UnbindSync'),
  runSync: (token: string) => call<SyncReport>('RunSync', token),
  // 按根（工作目录）版本：侧栏根行刷新/非活动根的冲突页用，不切换活动根
  getSyncBindFor: (root: string) => call<SyncBindInfo>('GetSyncBindFor', root),
  // 项目发现：用当前地址 + 令牌列服务端可见项目（避免手填数字 ID 出错）
  listServerProjects: (serverUrl: string, token: string) =>
    call<ServerProject[] | null>('ListServerProjects', serverUrl, token).then((v) => v ?? []),
  setSyncBindFor: (req: SyncBindReq) => call<SyncBindInfo>('SetSyncBindFor', req),
  unbindSyncFor: (root: string) => call<null>('UnbindSyncFor', root),
  runSyncForRoot: (root: string) => call<SyncReport>('RunSyncForRoot', root),
  // 同步口令（secret 变量加解密）：只查询「是否已设置」，永不回传口令本身
  getSyncPassphraseSet: () => call<boolean>('GetSyncPassphraseSet'),
  setSyncPassphrase: (pass: string) => call<null>('SetSyncPassphrase', pass),
  listConflictsFor: (root: string) =>
    call<ConflictItem[] | null>('ListConflictsFor', root).then((v) => v ?? []),
  getConflictDetailFor: (root: string, file: string) =>
    call<ConflictDetail>('ConflictDetailFor', root, file),
  resolveConflictFor: (root: string, file: string, choice: string) =>
    call<null>('ResolveConflictFor', root, file, choice),
  // 预留（无 UI 入口）：活动根版冲突门面。UI 走上面的 *For 变体（侧栏冲突页按根展示）。
  listConflicts: () => call<ConflictItem[] | null>('ListConflicts').then((v) => v ?? []),
  getConflictDetail: (file: string) => call<ConflictDetail>('ConflictDetail', file),
  resolveConflict: (file: string, choice: string) => call<null>('ResolveConflict', file, choice),
  // 文档条目（B19）门面：树叶子 + 独立页签（与请求同构）。folder 为空 = docs/ 默认位。
  listDocs: () => call<DocEntry[] | null>('ListDocs').then((v) => v ?? []),
  readDoc: (uid: string) => call<DocEntry>('ReadDoc', uid),
  createDoc: (name: string, folder = '') => call<DocEntry>('CreateDoc', name, folder),
  saveDoc: (d: DocEntry) => call<null>('SaveDoc', d),
  /** B19：带期望哈希保存（磁盘 hash 不一致返回 [conflict] 前缀错误） */
  saveDocExpectHash: (d: DocEntry, expectHash: string) => call<null>('SaveDocExpectHash', d, expectHash),
  /** 文档图片：base64（可带 data URL 前缀）→ /doc-assets/<sha256>（Markdown 编辑器上传用） */
  saveDocImage: (dataBase64: string) => call<string>('SaveDocImage', dataBase64),
  /** B19：文档文件当前磁盘 hash（文档不进索引，单独取；空串 = 取不到） */
  docFileHash: (uid: string) => call<string | null>('DocFileHash', uid),
  /** 在同一分组内复制文档：显示名自动加「副本N」。 */
  cloneDoc: (uid: string) => call<DocEntry>('CloneDoc', uid),
  /** 递归复制分组（含子分组 / 请求 / 文档）；返回副本的显示名。 */
  cloneFolder: (uid: string) => call<string>('CloneFolder', uid),
  deleteDoc: (uid: string) => call<null>('DeleteDoc', uid),
  moveDoc: (uid: string, destFolder: string) => call<null>('MoveDoc', uid, destFolder),
  renameDoc: (uid: string, name: string) => call<null>('RenameDoc', uid, name),
  getSyncStatus: () => call<SyncStatus>('GetSyncStatus'),
  startAutoSync: (intervalSec: number) => call<null>('StartAutoSync', intervalSec),
  /** 预留（无 UI 入口）：对应 Go 门面 StopAutoSync；切根/关根时后端已内部停表，前端未单设「停止自动同步」按钮。 */
  stopAutoSync: () => call<null>('StopAutoSync'),
}
