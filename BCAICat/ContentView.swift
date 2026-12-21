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
