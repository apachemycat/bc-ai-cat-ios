# BC AI 直播助聊 · iPhone 版

在 **没有 Mac** 的环境下开发的极简原生 iPhone 直播助聊：

- **ReplayKit 广播扩展**采集屏幕画面（**不采集音频**）
- 扩展用 **Vision** 端侧中文 OCR，只把识别出的文字 POST 给本机主 App（`127.0.0.1:18765`）
- **主 App** 内完成问题过滤/去重 → OpenAI 兼容 LLM → `AVSpeechSynthesizer` 中文播报；同时用 `UIBackgroundModes: audio` 播放不可闻的静音循环保持后台存活
- 主 App 和扩展之间走 loopback HTTP，**不需要 App Group 或任何特殊 entitlement**
- 支持连接 `gz-ai-bc-server`：定时上报运行状态、接收服务端配置与远程指令（默认 10 分钟，可配置 60–3600 秒）
- 公开仓库 + **GitHub Actions macOS runner** 云编译，本机不需要 Mac；CI 同时产出未签名 IPA artifact

## 已知边界（先看）

1. **必须从控制中心手动开始广播**：长按「屏幕录制」→ 选择「直播助聊」，再回到抖音。系统不允许 App 自动启动广播。
2. **不能在抖音上画悬浮窗，也不能自动点击抖音**；界面提示不是重点，回答通过语音播报，App 里保留最近回答列表。
3. **TTS 默认只在本机扬声器/耳机播放**，和抖音播放声音共存（`mixWithOthers`）。v1.1.2 起会探测 iOS 18.2+ 的麦克风注入（`AVAudioSession.MicrophoneInjectionMode.spokenAudio` / 「通话中添加音频」），自动申请权限并开启注入；顶部「TTS输入麦克风」显示 `支持` 表示系统当前暴露了注入通道，`已开启（等待直播/通话）` 表示已就绪但当前没有兼容的通话/直播会话。直播 App 是否暴露该通道需真机实测，不保证生效。
4. **广播扩展内存上限约 50 MB**：扩展只做裁剪 + 降采样 + Vision OCR + 本机 POST，不跑 LLM，不处理音频。
5. **配置必须在主 App 里保存**：扩展启动时通过 `GET http://127.0.0.1:18765/config` 读取裁剪区域和识别间隔，每 5 秒刷新；主 App 没运行时扩展用默认裁剪区。
6. **保持存活是灰色手段**：静音音频循环用于自用/TestFlight 内测可行，不适合上架 App Store；若系统回收扩展或主 App，直播结束后重新开始待命即可。
7. 识别区域默认是抖音竖屏评论区（`top=0.52, bottom=0.95, left=0.0, right=0.92`）；不同直播间布局不同，可在 App 里滑杆调整，先看「OCR」一行确认抓到的是评论区。

## 仓库结构

```
BCAICat/              主 App：设置、后台待命、本机服务、问题过滤、LLM、TTS 播报
  LocalServer.swift   127.0.0.1:18765 的极简 HTTP 服务（/config /ocr /ping）
  QAService.swift     后台队列：问题过滤 + LLM，一次只处理一个请求
  QuestionPipeline.swift / LlmClient.swift
  SpeechService.swift 静音保活循环 + AVSpeechSynthesizer
  CloudSyncService.swift  gz-ai-bc-server 定时同步：状态上报 + 配置拉取 + 远程指令回执
BroadcastExtension/   ReplayKit 广播扩展：采帧、裁剪、Vision OCR、POST 到本机
Shared/               两个 target 共用的 AppConfig / OcrPayload 等模型
project.yml           XcodeGen 工程描述（不提交 .xcodeproj）
.github/workflows/    公开仓库免费 macOS runner 编译、打包未签名 IPA；可选签名 + TestFlight
```

## 构建（本地 Linux + GitHub Actions）

本机（Linux）只需要能写代码和推 GitHub，**不需要安装 Xcode**：

```bash
git add . && git commit -m "..." && git push
gh run watch   # 或 gh run list / gh run view --log
```

CI 的 `build-simulator` job 在 `macos-15` 上安装 XcodeGen、生成工程、编译模拟器目标、检查扩展已嵌入，然后归档真机 SDK 无签名构建并上传 `BCAICat-unsigned-ipa` artifact（`BCAICat-unsigned.ipa`）。这一步不需要任何密钥，公开仓库的 macOS runner 免费。

本地如果想检查工程描述：`xcodegen generate` 只能在 macOS 上运行，Linux 上直接 push 等 CI 即可。

## 签名与安装到 iPhone

### 推荐：付费 Apple Developer 账号 + TestFlight

1. 在 iPhone 上用 **Apple Developer App** 或网页注册 Apple Developer Program（个人主体最快）。
2. 在 [App Store Connect](https://appstoreconnect.apple.com) → 用户和访问 → 集成 → **App Store Connect API** 创建密钥（角色 Admin），下载 `.p8`，记下 Key ID、Issuer ID；在开发者后台记下 Team ID。
3. 在 GitHub 仓库 Settings → Secrets and variables → Actions 添加 Secrets：
   - `APPLE_API_KEY_P8`：`.p8` 文件的 base64（`base64 -w0 AuthKey_XXX.p8`）
   - `APPLE_API_KEY_ID`
   - `APPLE_API_ISSUER_ID`
   - `APPLE_TEAM_ID`
4. 在 Variables 添加 `ENABLE_SIGNING=true`；如果要 CI 自动上传 TestFlight，再加 `ENABLE_TESTFLIGHT_UPLOAD=true`。
5. 项目不使用 App Group，自动签名通常会自动创建 `com.bcaicat.assistant` 与 `com.bcaicat.assistant.broadcast` 的 App ID 和 profile。若 CI 报 Bundle ID 不存在，只需在开发者后台 Identifiers 手动创建这两个 App ID（不需要额外 capability），再重跑。
6. `workflow_dispatch` 运行 `build-signed`，导出 `BCAICat-ipa` artifact；在 App Store Connect → TestFlight 添加自己为内部测试员，iPhone 装 TestFlight 安装即可（内部测试无需上架审核）。
7. 也可以用脚本一次性配置并触发：`scripts/configure_signing.sh /path/to/AuthKey_XXXX.p8 <KEY_ID> <ISSUER_ID> <TEAM_ID> yes`。

> 签名和自动配置可能因 Xcode 版本/账号状态不同而需要微调；如果 CI 报错，把日志贴回来继续改。

### 备选：未签名 IPA + 侧载工具

CI 里的 `BCAICat-unsigned-ipa` artifact 是未签名 IPA。可以用 SideStore / AltStore 等工具配合免费 Apple ID 在设备上签名安装（7 天过期需重签，最多 3 个 App；需要自行准备侧载环境和设备连接）。注意免费签名能否覆盖广播扩展/最终能否运行未实测。

## 使用步骤

1. 打开 App，填 LLM Base URL / 模型 / API Key（支持 DeepSeek、通义千问、OpenAI 兼容接口；局域网 llama.cpp 也可以，手机需能访问电脑 IP）。点「保存设置」，可先点「测试播报」。
2. 测试 TTS 进麦克风：iPhone 需 iOS 18.2+，先到 设置 → 辅助功能 → 音频与视觉 → 通话中添加音频 打开总开关；回到 App 后会自动弹出授权并开启注入，顶部「TTS输入麦克风」显示状态（`支持` / `已开启（等待直播/通话）` / 原因）。
3. 点「开始后台待命并播放回答」，允许后台音频（App 会播一个不可闻的静音循环保持存活），然后切到抖音开直播。
4. 从控制中心长按录屏按钮 → 选择「直播助聊」→ 开始广播（不请求麦克风权限）。
5. 保持顶部红色录屏条。扩展每约 1 秒抓一帧，裁剪评论区 → OCR → POST 给主 App → 检测到观众提问 → 调 LLM → 语音播报。
6. 结束后从控制中心停止广播，回到 App 点「停止待命」。

## 排查

| 现象 | 排查 |
|---|---|
| App 里「扩展状态」一直未广播 | 确认从控制中心长按录屏选择了「直播助聊」；广播扩展崩溃时也会显示未广播，看 iPhone 设置 → 隐私与安全性 → 分析与改进 → 分析数据里 `BroadcastExtension` 开头的崩溃日志 |
| 扩展广播几秒后自己停了 | 多半是 50 MB 内存超限（jetsam）。调大「识别间隔」或缩小识别区域后重试 |
| OCR 为空或抓错区域 | 切回 App 看「OCR」显示的内容，调整上/下/左/右边界与识别间隔并保存 |
| 有 OCR 没有回答 | 看「错误」一行：API Key/模型/Base URL 错误、问题被过滤、或问题没被判定为提问 |
| 有回答但没声音 | 确认「开始后台待命」在运行、媒体音量未静音、可在 App 里点「测试播报」；锁屏/控制中心静音会静音 TTS |
| 主 App 切到抖音后被挂起、不播报 | 确认已点「开始后台待命」并听到静音保持；iOS 低电量模式/长时间后台可能仍会挂起，回 App 重新点一次 |

## 云端同步（gz-ai-bc-server）

App 内「云端同步 / 多机协作」可直接连接 `gz-ai-bc-server`（默认 `http://<电脑局域网IP>:8789`）：

- 填写服务地址、API Token（服务端未设置 Token 时留空）和设备名称，打开「启用定时同步」后点「保存云端设置」。
- 默认每 10 分钟发一个 `POST /api/v1/sync`（间隔 60–3600 秒；服务端可用 `sync_interval_sec` 覆盖）：同时上报状态快照、拉取配置（配置 hash 相同则不下发配置体）、领取远程指令并回执上次指令结果。
- 未保持长连接、未额外申请后台保活；失败按 1/2/4… 分钟指数退避，上限为同步间隔；命令执行后 3 秒快速跟进一次回执。
- 服务端配置格式 `{"settings":{...},"reload":true,"sync_interval_sec":600}`。iOS 支持 `AppConfig` 字段名及对应蛇形别名：
  `llmBaseURL/llm_base_url`, `llmModel/llm_model`, `llmAPIKey/llm_api_key`, `systemPrompt/system_prompt`,
  `cropTop/crop_bottom/cropLeft/cropRight`（及 `crop_*`）、`cooldownSeconds/cooldown_seconds`,
  `maxTokens/max_tokens`, `temperature`, `ttsRate/tts_rate`, `ocrInterval/ocr_interval`,
  `ttsEnabled/tts_enabled`, `platform`, `deviceName/device_name`。
- 远程指令支持 `reload_config`、`apply_settings`、`reload`、`clear_session`，执行结果会在下一次同步回执给服务端看板。

## 与本机原版的关系

本仓库是 iPhone 独立运行的 MVP，不依赖 PC；问题过滤/去重规则从 `bc-ai-cat` 的 Android/Linux 版本精简移植而来，但未包含商品库、答案缓存、ASR、知识库等能力。
