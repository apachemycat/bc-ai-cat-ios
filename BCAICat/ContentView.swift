import SwiftUI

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
                    Text("1. 填写 LLM 设置并点「保存设置」。\n2. 点「开始后台待命」，然后切到抖音开直播。\n3. 从控制中心长按录屏按钮 → 选择「直播助聊」开始广播（不需要麦克风）。\n4. 保持顶部红色录屏指示条，助手会识别评论区并用语音播报回答。\n5. 结束后从控制中心停止广播，回到 App 点「停止待命」。")
                        .font(.footnote)
                    Text("注意：iOS 不允许 App 覆盖在抖音上，也不能把 TTS 混进直播流；回答只在本机扬声器/耳机播放。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("直播助聊")
            .onAppear { model.bootstrap() }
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
