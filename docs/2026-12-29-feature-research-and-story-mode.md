# 功能调研与讲故事模式设计（2026-12-29）

范围：Android `gz-ai-cat` 0.16.0（`.247:/home/imking/worker/gz-ai-bc-cat/android`）、iOS 1.1.5 build 7（`bc-ai-cat-ios`）、服务器 `gz-ai-bc-server`（`.247`）。竞品：开源 LiveBot、聚流伴播（banbooai.com）、小麦播播、抖灵、赛博小雅、全能智播、PixPix、小云雀、AGL、芯智通智播助手。

> 状态注记：iOS 1.1.5 CI 已通过（run 52079957454，IPA artifact 已下载），但装机验证待手机重新上线（12-29 检测时 USB 枚举存在、usbmux 已掉线）。

---

## 1. 现状盘点（要点）

### 1.1 Android 0.16.0 —— 功能最全的一端
- 采集：MediaProjection + ImageReader，ML Kit 中文 OCR，自适应 OCR 间隔（220–1200ms）+ 像素差跳帧；事件源三选一：OCR / WebSocket / CDP（`PlatformEventSource`）。
- 问答链：去重簇（冷却 30s/簇 60s）→ 回复规则 → 买家直购固定话术 → 商品目录 SKU 价格/库存 → 回答缓存（相似度 0.80、≥2 次、200 条、7 天、平台+epoch 作用域）→ 会话 memo（10 分钟）→ LLM（OpenAI 兼容，6 个预置供应商：Qwen3-4B / OpenAI / DeepSeek / DashScope / GLM / 硅基流动；温度 0.7、max_tokens 64；DashScope 关思考）。
- TTS：6 个预置供应商（系统 / Edge WebSocket / CosyVoice2 / FishSpeech / OpenAI TTS / 自定义），句子级流式合成、预取下一句；`TtsCache`（SHA-1 键、LRU 200 文件 / 50MB）；走隐藏 `STREAM_TTS=9`；播报时音乐 ducking（STREAM_MUSIC → 30%）。
- 闲时场景（idle scenes，讲故事模式最接近的现有机制）：无问题 `idleSceneIntervalSec`（默认 30s）后从 `scenePool`（预取 `scenePoolSize=2`、5 分钟 TTL、指纹门控）取话术，否则 LLM 生成；`SceneSpeechRules` 做长度/安全词/套话/重复校验。默认场景：`cat-cafe`、`garden`。
- 知识库（keywords→text）、商品自动学习、热门/未答问题统计、观众库、复盘亮点、成本统计（token/千字定价）、电源策略、提词器、合规（替换表 + confirmMode off/risky/all + audit.jsonl）、礼物聚合（同用户同礼物 2.5s 静默合并、全局预算 6 次/分钟）。
- 云同步：gzip POST `/api/v1/sync`，600s，`applyRemotePatch` 深合并（数组整体替换），命令：reload_config / apply_settings / reload / clear_session。
- 本地 HTTP `:8765`：OBS 覆盖层、`/api/settings` 读写（覆盖大部分但非全部字段）、confirm approve/reject、audit/cost 清理、recap 亮点。

### 1.2 iOS 1.1.5 —— 精简版，独有麦克风注入
- 采集：ReplayKit 广播扩展 + Vision `.fast`/Metal，裁剪带 + 1.0s 采样，`POST 127.0.0.1:18765/ocr`。
- 问答链：回复规则 → 回答缓存（相似度 0.80、≥2 次、200 条、7 天）→ 单 LLM 供应商（默认 DeepSeek）→ 兜底话术。无知识库、无场景、无商品目录。
- TTS：系统 `AVSpeechSynthesizer`（zh-CN，语速默认 0.52）；iOS 18.2+ `.spokenAudio` 麦克风注入（Android 无此能力）。无 TTS 缓存（本地合成廉价，无需）。
- P0：合规（违禁词改写/确认 + audit.jsonl）、入场欢迎（10 分钟/人冷却）、礼物播报（60s/人礼物冷却、4s 全局间隔）。
- 背景音乐：服务器歌单 + `Documents/music_cache` + 洗牌袋，与 TTS 同会话注入。
- 云同步：与 Android 同协议；远程补丁是**白名单式**（camelCase/snake_case 别名、逐字段钳制），可改 LLM/裁剪/冷却/缓存/合规/规则/礼物/音乐，**不可改** `cloudSyncEnabled`/`cloudServerURL`/`cloudSyncToken`/`cloudSyncIntervalSec`（刻意保留本机）。
- UI：单一 Form，10 个分区；`answerCacheSimilarity`、规则 `priority` 不可编辑。

### 1.3 服务器 gz-ai-bc-server（8789）
- `POST /api/v1/sync` 批量状态/配置/命令/ack；配置分全局 + 每设备覆盖（`configs` 表，`config_hash` sha256[:32] + 单调 `version`）；命令队列（pending/sent/done/failed，sent 超 120s 重发）；音乐 CRUD；`status_history` 每设备保留 200 条。
- 看板 `static/index.html`：全局配置表单 + 原始 JSON、每设备详情（状态 KV、quick 命令、apply-settings 文本框、每设备配置编辑）、命令历史、背景音乐面板、WebSocket `/ws` 实时推送。
- 远程配置的"抽取"现状：**配置是自由 JSON**，靠各端各自的 patch 逻辑决定能改什么；看板按平台 kind（host/android/ios）提供表单 schema，但 schema 与各端实现手工同步、无单一事实来源。

---

## 2. 竞品对比

| 能力 | LiveBot（开源） | 聚流伴播/小麦播播/抖灵等 | 本项目 Android | 本项目 iOS |
|---|---|---|---|---|
| 进场欢迎（含高等级分级） | ✅ 分级 | ✅ | ✅（welcomeMode） | ✅（单级） |
| 礼物/点赞感谢 | ✅ | ✅ | ✅ 礼物聚合 | ✅ 礼物 |
| 点赞感谢 | ✅ | — | ❓ | ❌ |
| AI 问答（多轮记忆） | ✅ 8 种性格 | ✅ | ❌ 无多轮记忆 | ❌ |
| 性格/人设预设 | ✅ 8 种 | — | ❌ | ❌ |
| 试播/预览模式 | ✅ 调试模式 | — | ❌ | ❌ |
| 直播结束自动暂停 | ✅ | — | ❌ | ❌ |
| 知识库 | — | — | ✅ | ❌ |
| 闲时场景话术 | — | — | ✅ | ❌ |
| 商品 SKU 价格库存 | — | — | ✅ | ❌ |
| 多 LLM/TTS 供应商 | ✅ OpenAI 兼容 | ✅ | ✅ 6+6 | ❌ 1+1 |
| 远程管理（多机） | 每主播独立配置 | ✅ 机构版 | ✅ 云同步+看板 | ✅ 云同步+看板 |
| 直播复盘 | ❌ | ✅ 小麦播播 | ✅ 亮点/统计 | ❌ |
| 数字人形象 | ❌（纯文本/语音） | ✅ 多数 | ❌ | ❌ |
| 讲故事/长内容模式 | ❌ | ❌ | ❌（仅短场景） | ❌ |

竞品共性启示：① "性格"与多轮记忆是用户感知最强的 AI 能力；② 预览模式降低上线风险；③ 机构版的卖点是多机远程统一管理——本项目服务器已具备骨架，缺的是配置 schema 统一与更多可远程字段。

---

## 3. 可新增功能（按性价比排序）

**P1（补齐两端差距，复用已有机制）**
1. **iOS 移植知识库 + 多 LLM/TTS 供应商**：Android 已验证，iOS 现在只有单供应商；知识库直接进 `QAService` 规则→缓存→知识库→LLM 链。
2. **多轮对话记忆（按用户）**：OCR 行已有 `nick：content` 解析；维护 `recentByUser`（最近 3–5 轮、TTL 10 分钟），LLM 请求带上下文。竞品已验证需求。
3. **点赞感谢 + 高等级欢迎分级**：iOS GiftAnnouncer 补点赞/等级分级欢迎；Android 补点赞（若缺）。
4. **预览/试播模式**：`previewMode` 开关——生成但不播报，UI 列出待播内容供确认；与合规 confirm 队列复用。

**P2（运营价值）**
5. **讲故事模式**（见第 4 节）——本轮重点。
6. **直播起止检测**：OCR 识别"直播已结束/开播"信号或首帧静默超时，自动暂停/恢复播报（LiveBot 已有）。
7. **定时话术/倒计时**：到点播报（如"还有 5 分钟下播""新品上链接"），与场景池同构。
8. **商品轮播讲解**：Android 商品目录已有 → 定时轮播讲解 SKU；iOS 待商品目录。
9. **性格预设**：system prompt 模板库（友好/热情/幽默/高情商/简洁…），远程可下发。
10. **直播复盘导出**：Android 已有统计 → 导出日报（问答数、命中率、热门问题、未答清单）；iOS 补统计上报。

**P3（差异化/平台级）**
11. 数字人形象（需视频合成管线，成本高，暂不建议）。
12. 观众投票选题（弹幕识别"讲 X 故事"→ 切换主题）；故事接龙/连载（跨场次续讲）。
13. A/B 提示词与自动调优（服务器聚合各设备命中率）。

---

## 4. 远程可管理配置抽取

### 4.1 现状与缺口
- Android `applyRemotePatch` 深合并：**几乎任意 Settings 字段都可远程改**（含 LLM key、TTS 供应商），但看板表单只覆盖一部分。
- Android `:8765 /api/settings` 写接口缺：`dedupCooldownSec`、`answerRateSec`、`cache*`、`scenePoolSize`、`sceneSafety*`、`gift*`、`welcomeMode`、`ttsVoice`、`asr*`、`productAutoLearn`、`scenes`。
- iOS 白名单 patch：缺 `answerCacheSimilarity` 之外的次要项（其实已含），缺知识库/场景/商品（无对应字段）；且 `cloudSyncIntervalSec` 等刻意不可改——应保留此原则（身份/连接类只在本机改）。
- 服务器看板表单按 kind 手工维护，与端侧实现无校验，字段漂移风险高。

### 4.2 建议
1. **单一配置 Schema**：在服务器仓库放 `config_schema.json`（字段名/类型/范围/默认值/可远程标志/适用 kind），看板表单与各端 patch 校验共用；iOS 白名单由 schema 生成（或至少 CI 校验对齐）。
2. **分级权限**：`identity`（deviceId/连接/token，永不远程）< `behavior`（冷却/语速/开关，远程可改）< `content`（知识库/规则/违禁词/故事主题，远程可改但需 reload 提示）< `secrets`（API key，远程可改但看板不回显明文——Android GET 已不回显 key，iOS 看板需同样处理）。
3. **补齐 `:8765` 写字段** 与 iOS patch 字段到与 schema 一致；新增字段一律走 schema。
4. **批量下发 + 回滚**：服务器保留配置版本历史（`configs` 已有 version），看板加"回滚到版本"；命令 `apply_settings` 附带 `expectedVersion` 防覆盖误操作。
5. **故事模式字段全部远程可改**（见 4.3），且主题/风格走 `content` 级：下发后设备在下一故事边界生效（不打断正在讲的故事）。

---

## 5. 讲故事模式设计

### 5.1 目标与形态
主题驱动、整段生成、分段播报：LLM 一次生成一个完整故事（结构化为若干段，每段 2–4 句），App 按段播报，段间停顿几十秒；故事讲完自动生成下一个同主题故事。闲时优先（无观众问题时才讲），问答/礼物永远优先。

### 5.2 生成协议
一次 LLM 调用生成整篇（比逐段生成更连贯、便于缓存；成本由缓存+预取摊薄）：
- 输入：`storyPromptTemplate`（默认含：主题、风格、目标段数/每段句数、受众年龄、口语化、禁编造价格/功效、禁违禁词、输出 JSON）。
- 输出 JSON：`{"title": "...", "segments": ["段1（2-4句）", "段2", ...]}`。解析失败 → 降级：按句号切分纯文本；仍失败 → 兜底话术，不进入缓存。
- 校验：段数/句数范围、总字数上限（防 TTS 滥用）、合规扫描（整篇先过一次，命中按 confirmMode 处理：改写整篇或整篇挂起确认）。

### 5.3 播放调度（StoryPlayer，独立于 QAService）
状态机：`idle → generating → segment → gap → segment → … → story_done → cooldown → generating`。
- **优先级仲裁**：所有 TTS 出口统一过 `SpeechGate`（或复用现有 speak 入口加来源标记）：问答 > 礼物/入场 > 故事段。故事段只在 TTS 空闲且（`storyIdleOnly` 时）无未答问题时启动；问答插入时当前段播完后顺延 gap，不打断句子（Android 已有句子级流式，iOS `AVSpeechSynthesizer` 逐句 speak 即可）。
- **段间停顿** `storyGapSec`（默认 40s，10–120）：gap 内可被问答打断，gap 计时从"上段播完且 TTS 空闲"起算。
- **故事边界**：讲完最后一个段 → 等 `storyCooldownSec`（默认 20s）→ 从缓存取未播过的故事，没有则生成；`storyMaxPerHour`（默认 0=不限）做成本刹车。
- **启停**：`storyModeEnabled`；UI 开关 + 服务器命令 `start_story`/`stop_story`/`next_story`/`set_story_theme`；`clear_session`/`reload` 时停在段边界（不打断当前句）。

### 5.4 缓存（分层，核心是"合理缓存"）
| 层 | 内容 | 键/淘汰 | 作用 |
|---|---|---|---|
| L1 本地故事库 | 完整故事 JSON（标题+分段+生成参数） | `Documents/story_cache.json`（iOS）/`filesDir/story_cache.json`（Android）；TTL `storyCacheTtlDays`（默认 7）、容量 `storyCacheMax`（默认 20 篇）；已播故事 `playedIds` 保留 `storyDedupHours`（默认 24h）不重播 | 断网/限流时照播；主题未变时零 LLM 调用 |
| L2 预取 | 下一个故事在当前故事播放期间后台生成（低优先级、电池节省模式跳过） | `generation` 代次守卫，失效丢弃 | 故事边界零等待 |
| L3 TTS 段缓存 | Android 复用 `TtsCache`（段文本 SHA-1 命中）；iOS 本地合成无需缓存 | 与现有 TTS 缓存一致 | 重播/重讲零合成开销 |
| L4 服务器故事库（Phase 2） | 按规范化主题存故事 JSON；同主题多设备共享，设备拉取优先于本地生成；看板可上传人工故事 | `stories` 表（theme/style/content_json/created_at/plays） | 多机摊薄 LLM 成本；人工故事兜底 |

生成触发条件（任一满足才调 LLM）：L1 无未播故事 且 L2 预取未命中。主题变更 → 清空 L1 未播队列（已播记录保留），下一边界按新主题生成。

### 5.5 配置（全部远程可改，走 schema）
```
storyModeEnabled: bool = false
storyTheme: string = ""               // 主题，如「睡前小故事」
storyThemes: [string] = []            // 多主题轮换（空则用 storyTheme）
storyStyle: "bedtime|history|joke|science|inspire|custom" = "bedtime"
storySegments: int = 8 (4–12)         // 每篇段数
storySegmentSentences: int = 3 (2–4)  // 每段句数
storyGapSec: int = 40 (10–120)        // 段间停顿
storyCooldownSec: int = 20 (0–120)    // 篇间停顿
storyIdleOnly: bool = true            // 仅无问题时讲
storyIdleThresholdSec: int = 20 (5–120)
storyPrefetchNext: bool = true
storyCacheMax: int = 20 (1–100)
storyCacheTtlDays: int = 7 (1–30)
storyDedupHours: int = 24 (1–168)
storyMaxPerHour: int = 0 (0=不限)
storyPromptTemplate: string = ""      // 空=内置模板
storyAudienceAge: "child|adult|all" = "all"
```
主题/风格变更在下一故事边界生效；其余参数即时生效。状态上报新增 `story{enabled, theme, current_title, segment_index, cache_count, stories_played}`，看板设备详情显示并提供启停/换主题/下一篇按钮。

### 5.6 与现有系统的集成点
- **合规**：整篇生成后先过 `ComplianceManager.check`（整篇级，命中走现有 confirm 队列）；每段播报前再过一次（段级兜底）。Android 同理（`ComplianceManager.process`）。
- **LLM 失败**：生成失败不播兜底故事，记 `lastError`，按指数退避重试（复用同步退避思路）；缓存有货时优先用缓存。
- **音乐**：故事段播报时 Android 音乐自动 ducking（已有）；iOS 同会话混音。
- **统计/成本**：Android `CostTracker` 记 `scene_calls`→新增 `story_calls`；iOS `pushRuntime` 计数器加故事段数。看板设备详情展示。
- **iOS 后台限制**：故事计时器在主 App（`DispatchSourceTimer`），App 挂起/锁屏即暂停——与现有 600s 同步同约束；Android 前台服务不受影响。UI 明确标注"需 App 前台"。

### 5.7 分期
- **Phase 1（两端）**：StoryPlayer + 生成协议 + L1/L2/L3 缓存 + 配置（本地 UI + 远程 patch）+ 状态上报 + 命令。Android 先行（场景池代码可复用：预取、指纹门控、安全校验），iOS 次之。
- **Phase 2（服务器）**：L4 故事库 + 看板故事管理（上传人工故事、主题库、播放统计）+ 配置 schema 统一（第 4 节）。
- **Phase 3**：多主题轮换策略（按时段/观众投票）、跨场次续讲（`storyResume`：记住未讲完的故事 id 与段索引）、故事反馈（点赞率 → 主题热度）。

### 5.8 风险与约束
- 整篇 JSON 生成偶发格式漂移 → 严格解析 + 句号切分降级 + 不缓存坏故事。
- 长篇故事 LLM 成本：单篇 ~1.5–2.5k output tokens；靠 L1/L2/L4 缓存与 `storyMaxPerHour` 控制；默认 `storyIdleOnly=true` 避免与问答抢资源。
- 儿童受众：`storyAudienceAge=child` 时内置模板强制无恐怖/暴力词，并走合规高风险词表。
- iOS 锁屏暂停是平台限制，不做后台音频"假讲"（会与注入会话冲突）。
