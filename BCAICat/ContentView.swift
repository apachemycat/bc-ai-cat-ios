import SwiftUI
import UIKit

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationStack {
            Form {
                Section("运行状态") {
                    HStack {
                        Text("后台待命")
                        Spacer()
                        Text(model.listening ? "运行中" : "未启动")
                            .foregroundColor(model.listening ? .green : .secondary)
                    }
                    HStack {
                        Text("屏幕广播扩展")
                        Spacer()
                        Text(model.extensionActive() ? "广播中" : "未广播")
                            .foregroundColor(model.extensionActive() ? .green : .secondary)
                    }
                    HStack {
                        Text("TTS输入麦克风")
                        Spacer()
                        Text(micInjectionText)
                            .foregroundColor(micInjectionColor)
                    }
                    Text(micInjectionDetail)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Button("重新检测 TTS 注入") { model.refreshMicInjection() }
                    Button(model.listening ? "停止待命" : "开始后台待命并播放回答") {
                        model.toggleListening()
                    }
                    .buttonStyle(.borderedProminent)
                    Button("测试播报") { model.testSpeak() }
                    if model.isSpeaking {
                        Text("正在播报…").font(.caption).foregroundColor(.green)
                    }
                    if !model.status.lastOCR.isEmpty {
                        Text("OCR: \(model.status.lastOCR)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(4)
                    }
                    if !model.status.lastQuestion.isEmpty {
                        Text("问题: \(model.status.lastQuestion)").font(.caption)
                    }
                    if !model.status.lastAnswer.isEmpty {
                        Text("回答: \(model.status.lastAnswer)").font(.caption)
                    }
                    if !model.status.lastError.isEmpty {
                        Text("错误: \(model.status.lastError)").font(.caption).foregroundColor(.red)
                    }
                }

                Section("云端同步 / 多机协作") {
                    Toggle("启用定时同步", isOn: $model.config.cloudSyncEnabled)
                    TextField("服务地址（如 http://192.168.1.10:8789）", text: $model.config.cloudServerURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    SecureField("API Token（可选）", text: $model.config.cloudSyncToken)
                    TextField("设备名称", text: $model.config.deviceName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Stepper("同步间隔 \(model.config.cloudSyncIntervalSec) 秒",
                            value: $model.config.cloudSyncIntervalSec,
                            in: 60...3600, step: 60)
                    HStack {
                        Text("设备 ID")
                        Spacer()
                        Text(model.config.deviceId)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    HStack(spacing: 10) {
                        Button("保存云端设置") { model.saveConfig() }
                        Button("立即同步") { model.cloudSyncNow() }
                            .disabled(!model.config.cloudSyncEnabled ||
                                model.config.cloudServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    Text(cloudStatusParts.joined(separator: " · "))
                        .font(.caption)
                        .foregroundColor(cloudStatusColor)
                    Text("每轮只发一个 POST：上报状态 + 拉取配置（hash 相同不返回配置体）+ 领取并回执远程指令；默认 10 分钟，失败指数退避，不保持长连接。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Section("直播平台") {
                    Picker("平台", selection: $model.config.platform) {
                        Text("抖音").tag("douyin")
                        Text("快手").tag("kuaishou")
                        Text("小红书").tag("xiaohongshu")
                    }
                    .pickerStyle(.segmented)
                }

                Section("LLM 设置") {
                    TextField("Base URL", text: $model.config.llmBaseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("模型", text: $model.config.llmModel)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("API Key", text: $model.config.llmAPIKey)
                    TextField("系统提示词", text: $model.config.systemPrompt, axis: .vertical)
                        .lineLimit(2...5)
                    Button("保存设置") { model.saveConfig() }
                    if !model.savedNotice.isEmpty {
                        Text(model.savedNotice).font(.caption).foregroundColor(.green)
                    }
                    Text("配置只保存在本机 App 的 UserDefaults 里，不会提交到仓库。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Section("识别区域（屏幕比例，左上为 0）") {
                    sliderRow("上边界", value: $model.config.cropTop, range: 0.0...0.9)
                    sliderRow("下边界", value: $model.config.cropBottom, range: 0.1...1.0)
                    sliderRow("左边界", value: $model.config.cropLeft, range: 0.0...0.9)
                    sliderRow("右边界", value: $model.config.cropRight, range: 0.1...1.0)
                    HStack {
                        Text("识别间隔")
                        Slider(value: $model.config.ocrInterval, in: 0.6...3.0, step: 0.2)
                        Text(String(format: "%.1fs", model.config.ocrInterval))
                            .monospacedDigit()
                            .frame(width: 44)
                    }
                    HStack {
                        Text("冷却")
                        Slider(value: $model.config.cooldownSeconds, in: 5...120, step: 5)
                        Text("\(Int(model.config.cooldownSeconds))s")
                            .monospacedDigit()
                            .frame(width: 44)
                    }
                }

                Section("播报") {
                    Toggle("播报回答", isOn: $model.config.ttsEnabled)
                    HStack {
                        Text("语速")
                        Slider(value: $model.config.ttsRate, in: 0.3...0.7)
                        Text(String(format: "%.2f", model.config.ttsRate))
                            .monospacedDigit()
                            .frame(width: 44)
                    }
                    Button("停止播报") { model.speechStop() }
                    Toggle("背景音乐", isOn: Binding(
                        get: { model.config.musicEnabled },
                        set: { model.setMusicEnabled($0) }))
                    HStack {
                        Text("音乐音量")
                        Slider(value: Binding(
                            get: { model.config.musicVolume },
                            set: { model.setMusicVolume($0) }), in: 0...1)
                        Text(String(format: "%.2f", model.config.musicVolume))
                            .monospacedDigit()
                            .frame(width: 44)
                    }
                    if !model.musicNowPlaying.isEmpty {
                        Text("正在播放：\(model.musicNowPlaying)（本地缓存 \(model.musicCachedCount) 首）")
                            .foregroundColor(.secondary)
                    } else if model.config.musicEnabled {
                        Text("正在从云端拉取歌单…（本地缓存 \(model.musicCachedCount) 首）")
                            .foregroundColor(.secondary)
                    }
                }

                Section("讲故事模式") {
                    Toggle("启用讲故事", isOn: Binding(
                        get: { model.config.storyModeEnabled },
                        set: { model.setStoryEnabled($0) }))
                    Text("需「开始后台待命」且 App 在前台；无观众提问时按段播报故事，问答/礼物永远优先。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    TextField("主题（如 睡前小故事）", text: $model.config.storyTheme)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Picker("风格", selection: $model.config.storyStyle) {
                        Text("睡前故事").tag("bedtime")
                        Text("历史故事").tag("history")
                        Text("幽默故事").tag("joke")
                        Text("科普故事").tag("science")
                        Text("励志故事").tag("inspire")
                        Text("自定义").tag("custom")
                    }
                    Picker("受众", selection: $model.config.storyAudienceAge) {
                        Text("儿童（3–8岁）").tag("child")
                        Text("成年人").tag("adult")
                        Text("大众").tag("all")
                    }
                    Stepper("每篇段数 \(model.config.storySegments)", value: $model.config.storySegments, in: 4...12)
                    Stepper("每段句数 \(model.config.storySegmentSentences)", value: $model.config.storySegmentSentences, in: 2...4)
                    Stepper("段间停顿 \(model.config.storyGapSec) 秒", value: $model.config.storyGapSec, in: 10...120, step: 5)
                    Stepper("篇间停顿 \(model.config.storyCooldownSec) 秒", value: $model.config.storyCooldownSec, in: 0...120, step: 5)
                    Toggle("仅无问题时讲", isOn: $model.config.storyIdleOnly)
                    Stepper("闲时阈值 \(model.config.storyIdleThresholdSec) 秒", value: $model.config.storyIdleThresholdSec, in: 5...120, step: 5)
                    Toggle("预取下一篇", isOn: $model.config.storyPrefetchNext)
                    Stepper("每小时上限 \(model.config.storyMaxPerHour) 篇（0=不限）", value: $model.config.storyMaxPerHour, in: 0...20)
                    TextField("提示词模板（留空用内置，支持 {theme} {style} {segments} {sentences} {audience}）",
                              text: $model.config.storyPromptTemplate, axis: .vertical)
                        .lineLimit(2...5)
                    HStack(spacing: 10) {
                        Button("下一篇故事") { model.nextStory() }
                        Button("保存设置") { model.saveConfig() }
                    }
                    if model.story.phase != .idle || !model.story.currentTitle.isEmpty {
                        Text("正在讲：\(model.story.currentTitle.isEmpty ? "（生成中…）" : model.story.currentTitle) 第 \(model.story.segmentIndex) / \(model.story.segmentTotal) 段 · 本地缓存 \(model.story.cacheCount) 篇 · 已讲 \(model.story.playedCount) 篇")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    if !model.story.lastError.isEmpty {
                        Text("故事: \(model.story.lastError)").font(.caption).foregroundColor(.red)
                    }
                }

                Section("问答与合规") {
                    Toggle("回答缓存", isOn: $model.config.answerCacheEnabled)
                    Text("相似问题命中缓存直接播报，不调用 LLM（需至少出现 2 次）")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    ForEach($model.config.replyRules) { $rule in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                TextField("关键词（逗号分隔）", text: Binding(
                                    get: { rule.keywords.joined(separator: ", ") },
                                    set: { rule.keywords = $0.components(separatedBy: CharacterSet(charactersIn: ",，;； "))
                                        .map { $0.trimmingCharacters(in: .whitespaces) }
                                        .filter { !$0.isEmpty } }))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                Toggle("", isOn: $rule.enabled)
                                    .labelsHidden()
                            }
                            TextField("回答", text: $rule.answer, axis: .vertical)
                                .lineLimit(1...2)
                            Button("删除规则") {
                                model.config.replyRules.removeAll { $0.id == rule.id }
                            }
                            .font(.caption)
                            .foregroundColor(.red)
                        }
                    }
                    Button("添加规则") {
                        model.config.replyRules.append(ReplyRule(keywords: [], answer: "", priority: model.config.replyRules.count * 10))
                    }
                    .font(.caption)
                    Toggle("合规拦截", isOn: $model.config.complianceEnabled)
                    TextField("违禁词（逗号分隔）", text: Binding(
                        get: { model.config.bannedWords.joined(separator: ", ") },
                        set: { model.config.bannedWords = $0.components(separatedBy: CharacterSet(charactersIn: ",，;；\n"))
                            .map { $0.trimmingCharacters(in: .whitespaces) }
                            .filter { !$0.isEmpty } }))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    Picker("命中处理", selection: $model.config.confirmMode) {
                        Text("自动改写").tag("off")
                        Text("风险词确认").tag("risky")
                        Text("全部确认").tag("all")
                    }
                    Toggle("礼物播报", isOn: $model.config.giftAnnounceEnabled)
                }

                if !model.pendingConfirmations.isEmpty {
                    Section("待确认播报") {
                        ForEach(model.pendingConfirmations) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("问: \(item.question)").font(.caption).foregroundColor(.secondary)
                                Text(item.answer).font(.subheadline)
                                HStack {
                                    Button("通过播报") { model.approveConfirmation(id: item.id) }
                                        .buttonStyle(.borderedProminent)
                                    Button("拒绝") { model.rejectConfirmation(id: item.id) }
                                }
                            }
                        }
                    }
                }

                Section("最近回答") {
                    if model.recentAnswers.isEmpty {
                        Text("暂无").foregroundColor(.secondary)
                    } else {
                        ForEach(model.recentAnswers.reversed()) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("问: \(item.question)")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                Text("答: \(item.answer)")
                                    .font(.subheadline)
                            }
                        }
                        Button("清空列表") { model.clearRecent() }
                    }
                }

                Section("使用步骤") {
                    Text("1. 填写 LLM 设置并点「保存设置」。\n2. 测试 TTS 进麦克风：到 设置 → 辅助功能 → 音频与视觉 → 通话中添加音频 打开总开关，回到 App 会自动申请权限并开启注入。\n3. 点「开始后台待命」，然后切到抖音开直播；开播后回到 App 看顶部「TTS输入麦克风」是否显示「支持」。\n4. 从控制中心长按录屏按钮 → 选择「直播助聊」开始广播（不需要麦克风）。\n5. 保持顶部红色录屏指示条，助手会识别评论区并用语音播报回答。\n6. 结束后从控制中心停止广播，回到 App 点「停止待命」。")
                        .font(.footnote)
                    Text("注意：iOS 不允许 App 覆盖在抖音上。TTS 默认只在本机扬声器/耳机播放；iOS 18.2+ 会尝试通过系统「通话中添加音频」把 TTS 注入麦克风，是否对直播 App 生效以真机实测为准。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("直播助聊")
            .onAppear { model.bootstrap() }
        }
    }

    private var micInjectionText: String {
        let status = model.micInjection
        switch status.permission {
        case .unsupportedOS:
            return "不支持（需 iOS 18.2+）"
        case .serviceDisabled:
            return "未开启（系统开关关闭）"
        case .denied:
            return "未授权（已拒绝）"
        case .undetermined:
            return "等待授权"
        case .granted:
            if !status.injectionEnabled {
                return status.lastError.isEmpty ? "未开启" : "开启失败"
            }
            if status.channelAvailable { return "支持" }
            if status.everChannelAvailable { return "支持（曾检测到通道）" }
            return "已开启（等待直播/通话）"
        }
    }

    private var micInjectionColor: Color {
        let status = model.micInjection
        if status.isSupported { return .green }
        switch status.permission {
        case .granted:
            return status.injectionEnabled ? .orange : .red
        case .undetermined:
            return .orange
        case .serviceDisabled, .denied, .unsupportedOS:
            return .secondary
        }
    }

    private var micInjectionDetail: String {
        let status = model.micInjection
        switch status.permission {
        case .unsupportedOS:
            return "当前系统 \(UIDevice.current.systemVersion)，需要 iOS 18.2 或更高版本。"
        case .serviceDisabled:
            return "请到 设置 → 辅助功能 → 音频与视觉 → 通话中添加音频 打开开关。"
        case .denied:
            return "请到 设置 → 直播助聊 → 允许添加音频到通话，然后回到 App 重新检测。"
        case .undetermined:
            return "首次使用会自动弹出授权，请点允许。"
        case .granted:
            var parts: [String] = [
                "权限已授权",
                status.injectionEnabled ? "注入已开启" : "注入未开启"
            ]
            if status.channelAvailable {
                parts.append("通道可用")
            } else if status.everChannelAvailable && status.channelAvailableAt > 0 {
                parts.append("曾检测到通道可用 " + formatTime(status.channelAvailableAt))
            } else {
                parts.append("通道未检测到")
            }
            if !status.lastError.isEmpty { parts.append(status.lastError) }
            if !status.lastEvent.isEmpty { parts.append(status.lastEvent) }
            if status.updatedAt > 0 { parts.append("更新 " + formatTime(status.updatedAt)) }
            return parts.joined(separator: " · ")
        }
    }

    private var cloudStatusParts: [String] {
        let cs = model.cloudSync
        var parts: [String] = []
        if cs.lastAt > 0 {
            parts.append((cs.lastOk ? "最近同步成功 " : "最近同步失败 ") + formatTime(cs.lastAt))
            if !cs.message.isEmpty && cs.message != "ok" {
                parts.append(cs.message)
            }
            if cs.configVersion > 0 {
                parts.append("配置 v\(cs.configVersion)" + (cs.configChanged ? "（已更新）" : ""))
            }
            if cs.commands > 0 {
                parts.append("指令 \(cs.commands) 条")
            }
            if cs.requestBytes > 0 || cs.responseBytes > 0 {
                parts.append("流量 \(cs.requestBytes)B↑/\(cs.responseBytes)B↓")
            }
        } else {
            parts.append(model.config.cloudSyncEnabled ? "等待首次同步" : "未启用")
        }
        if cs.effectiveIntervalSec > 0 {
            parts.append("间隔 \(cs.effectiveIntervalSec) 秒")
        }
        if model.config.cloudSyncEnabled && cs.nextAt > 0 {
            parts.append("下次 " + formatTime(cs.nextAt))
        }
        if cs.pendingAcks > 0 {
            parts.append("待回执 \(cs.pendingAcks)")
        }
        return parts
    }

    private var cloudStatusColor: Color {
        let cs = model.cloudSync
        return cs.lastAt > 0 && !cs.lastOk ? Color.red : Color.secondary
    }

    private func formatTime(_ ts: TimeInterval) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: Date(timeIntervalSince1970: ts))
    }

    private func sliderRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        HStack {
            Text(title)
            Slider(value: value, in: range)
            Text(String(format: "%.2f", value.wrappedValue))
                .monospacedDigit()
                .frame(width: 44)
        }
    }
}
