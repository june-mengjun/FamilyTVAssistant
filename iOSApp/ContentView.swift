import SwiftUI
import FamilyTVCore
import UIKit

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @State private var pressActive = false
    @State private var confirmManagement = false
    @State private var showManagement = false

    var body: some View {
        ZStack {
            Color(red: 0.035, green: 0.11, blue: 0.18)
                .ignoresSafeArea()

            GeometryReader { geometry in
            let diameter = min(300.0, max(120.0, geometry.size.width - 48))
            ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 20) {
                    if shouldShowPrompt {
                        Text(model.prompt)
                            .font(.system(size: 30, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .minimumScaleFactor(0.72)
                            .padding(.horizontal, 24)

                        if !model.transcript.isEmpty {
                            Text("“\(model.transcript)”")
                                .font(.system(size: 21, weight: .medium, design: .rounded))
                                .foregroundStyle(Color.white.opacity(0.74))
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 30)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(minHeight: max(130, geometry.size.height / 2 - diameter / 2 - 20), alignment: .bottom)

                ZStack {
                    Circle()
                        .fill(model.isListening ? Color(red: 0.95, green: 0.32, blue: 0.24) : Color(red: 0.10, green: 0.58, blue: 0.95))
                        .shadow(color: .black.opacity(0.3), radius: 22, y: 12)

                    VStack(spacing: 12) {
                        Image(systemName: model.isListening ? "waveform" : "mic.fill")
                            .font(.system(size: 48, weight: .semibold))
                        Text(model.isListening ? "松开播放" : "按住说话")
                            .font(.system(size: min(50, diameter * 0.167), weight: .bold, design: .rounded))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white)
                }
                .frame(width: diameter, height: diameter)
                .offset(y: -12)
                .scaleEffect(pressActive ? 0.96 : 1)
                .contentShape(Circle())
                .accessibilityLabel("按住说出想看的节目")
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            guard !pressActive else { return }
                            pressActive = true
                            model.beginListening()
                        }
                        .onEnded { _ in
                            pressActive = false
                            model.endListening()
                        }
                )
                .disabled(model.isBusy)

            }
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity)
            }
            }
        }
        .overlay(alignment: .topTrailing) {
            Button("家人管理") { confirmManagement = true }
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .padding(12)
                .disabled(!model.canManage)
        }
        .alert("进入家人管理？", isPresented: $confirmManagement) {
            Button("取消", role: .cancel) { }
            Button("进入管理") { showManagement = true }
        } message: {
            Text("由家人设置电视、查看记录。日常看节目不需要进入这里。")
        }
        .sheet(isPresented: $showManagement) {
            FamilyManagementView().environmentObject(model)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
    }

    private var shouldShowPrompt: Bool {
        !model.transcript.isEmpty || (model.prompt != "按住说话" && model.prompt != "请说想看的节目")
    }
}

private struct FamilyManagementView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var saveMessage = ""
    @State private var sharedReport: String?
    @State private var showShare = false
    @State private var showAddContent = false

    var body: some View {
        NavigationView {
            Form {
                Section {
                    Text("家人设置区")
                        .font(.title2.bold())
                    Text("这里不会自动投屏。请在父母家连接同一 Wi-Fi 后，再检查电视。")
                }
                Section(header: Text("电视连接")) {
                    Toggle("云视听直链播放（实验）", isOn: Binding(get: { model.nativePlayback }, set: { model.setNativePlayback($0) }))
                        .disabled(!model.canManage)
                    if model.nativePlayback {
                        Text("仅限可信家庭网络。使用电视自带网络入口启动云视听，无需开启 ADB；不要将电视控制端口映射到公网。切换此开关不会立即改变电视画面。")
                            .font(.callout)
                    }
                    TextField("电视 IP 地址", text: $address)
                        .keyboardType(.decimalPad)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("电视局域网 IP 地址")
                    Text("当前地址：\(model.televisionIP)\n接收端：\(model.receiverDescription)\n地址变化后请在这里更新；不会自动返回有线电视。")
                        .font(.callout)
                    Text("修改地址不会停止旧电视上正在播放的内容。请先确认目标电视。")
                        .font(.callout)
                    Button("保存电视地址") {
                        saveMessage = model.saveTelevisionAddress(address)
                    }
                    .disabled(!model.canManage)
                    if !saveMessage.isEmpty { Text(saveMessage) }
                    Button(model.isCheckingTelevision ? "正在检查…" : "检查已保存地址（不播放）") {
                        Task { await model.checkTelevision() }
                    }
                    .disabled(!model.canManage)
                    Text(model.connectionCheck)
                        .accessibilityIdentifier("connectionCheckResult")
                }
                Section(header: Text("节目管理")) {
                    Button("添加 B 站节目") { showAddContent = true }
                        .font(.title3.bold())
                    ForEach(FamilyLibrary.initial) { item in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(item.title).font(.title3.bold())
                            Text("内置节目 · 可语音点播 · 尚需现场联调")
                                .foregroundStyle(.green)
                            Text("常用叫法：\(item.aliases.joined(separator: "、"))")
                                .font(.callout)
                        }
                    }
                    ForEach(model.managedContent) { item in
                        NavigationLink {
                            ManagedContentDetailView(itemID: item.id)
                                .environmentObject(model)
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(item.title).font(.title3.bold())
                                Text(item.status == .ready ? "已启用语音点播" : "待测试 · 不会响应语音点播")
                                    .foregroundStyle(item.status == .ready ? .green : .orange)
                                Text("常用叫法：\(item.aliases.joined(separator: "、"))")
                                    .font(.callout)
                                Text("点此编辑、现场测试或删除")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Text("新节目会先保存为待测试；未在父母家确认画面和声音前，不会加入语音点播库。")
                        .font(.callout)
                }
                Section(header: Text("诊断记录")) {
                    Text("保留最近 200 条记录，关闭 App 后仍保留。不记录录音、语音原文、账号或视频地址。分享内容含局域网 IP，请只发给可信的人。")
                        .font(.callout)
                    NavigationLink("查看记录（\(model.diagnostics.count) 条）") {
                        ScrollView {
                            Text(model.diagnostics.isEmpty ? "暂无记录" : model.diagnostics.reversed().joined(separator: "\n\n"))
                                .font(.system(size: 15, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding()
                        }
                        .navigationTitle("最近记录在上方")
                    }
                    Button("分享诊断报告") {
                        sharedReport = model.diagnosticReport
                        showShare = true
                    }
                    if !model.diagnosticStorageError.isEmpty {
                        Text(model.diagnosticStorageError).foregroundStyle(.red)
                    }
                }
                Section(header: Text("设置后怎样测试")) {
                    Text("1. 手机和电视连接同一个家庭网络，保存电视地址后做连接检查。")
                    Text("2. 添加一个节目，在电视上测试播放，确认节目和声音正确后再加入语音片单。")
                    Text("3. 回到 App 首页，按住说出节目名。手机锁屏后，确认电视还能继续播放。")
                    Text("4. 电视关机再开后，再试一次语音点播，确认这台电视能自动打开接收应用。")
                }
            }
            .font(.system(size: 19))
            .navigationTitle("家人管理")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear { address = model.televisionIP }
            .sheet(isPresented: $showShare) {
                DiagnosticShareView(report: sharedReport ?? "暂无记录")
            }
            .sheet(isPresented: $showAddContent) {
                AddContentView().environmentObject(model)
            }
        }
        .navigationViewStyle(.stack)
    }
}

private struct ManagedContentDetailView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let itemID: UUID
    @State private var title = ""
    @State private var aliases = ""
    @State private var message = ""
    @State private var confirmTest = false
    @State private var confirmApproval = false
    @State private var confirmDelete = false

    private var item: ContentItem? { model.managedContent.first { $0.id == itemID } }

    var body: some View {
        Form {
            if let item {
                Section(header: Text("节目状态")) {
                    Text(item.status == .ready ? "已启用语音点播" : "待测试，不会响应语音点播")
                        .foregroundStyle(item.status == .ready ? .green : .orange)
                    Text("视频编号已保存；若要更换视频链接，请删除后重新添加。")
                        .font(.callout)
                }
                Section(header: Text("名称和叫法")) {
                    TextField("节目名称", text: $title)
                    TextField("常用叫法，用逗号隔开", text: $aliases)
                    Button("保存修改") {
                        message = model.updateContent(id: itemID, title: title, aliasesText: aliases)
                    }
                    .disabled(!model.canManage)
                    Text("修改名称或叫法后会恢复为待测试，需重新现场确认。")
                        .font(.callout)
                }
                Section(header: Text("父母家现场测试")) {
                    Text("请先连接父母家的 Wi-Fi、核对电视地址并通过连接检查。测试会通过所选播放方式改变电视正在播放的内容；看完后用遥控器回有线电视。")
                        .font(.callout)
                    Button(model.isTestingContent ? "正在测试…" : "在电视上测试播放") {
                        confirmTest = true
                    }
                    .disabled(!model.canManage || item.status == .ready)
                    Text(model.contentTestMessage)
                    if model.canApproveContent(id: itemID) {
                        Button("我已亲眼确认画面和声音正常") { confirmApproval = true }
                            .foregroundStyle(.green)
                    }
                }
                Section {
                    Button("删除这个节目", role: .destructive) { confirmDelete = true }
                        .disabled(!model.canManage)
                }
                if !message.isEmpty { Section { Text(message) } }
            } else {
                Text("这个节目已删除。")
            }
        }
        .font(.system(size: 19))
        .navigationTitle(item?.title ?? "节目")
        .onAppear {
            guard let item else { return }
            title = item.title
            aliases = item.aliases.filter { $0 != item.title }.joined(separator: "，")
        }
        .alert("开始现场播放测试？", isPresented: $confirmTest) {
            Button("取消", role: .cancel) { }
            Button("开始测试") { Task { await model.testContent(id: itemID) } }
        } message: {
            Text("这会在已保存地址的电视上播放该节目，并覆盖电视当前播放内容。")
        }
        .alert("确认启用语音点播？", isPresented: $confirmApproval) {
            Button("取消", role: .cancel) { }
            Button("确认启用") { message = model.approveContent(id: itemID) }
        } message: {
            Text("只有您刚刚亲眼看到电视画面、听到声音均正常时才能确认。")
        }
        .alert("删除《\(item?.title ?? "这个节目")》？", isPresented: $confirmDelete) {
            Button("取消", role: .cancel) { }
            Button("删除", role: .destructive) {
                model.deleteContent(id: itemID)
                dismiss()
            }
        } message: {
            Text("删除后需要重新粘贴 B 站链接才能恢复。")
        }
    }
}

private struct AddContentView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var link = ""
    @State private var aliases = ""
    @State private var result = ""

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("节目资料")) {
                    TextField("节目名称", text: $title)
                    TextField("粘贴 B 站视频链接", text: $link)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("常用叫法，用逗号隔开（可不填）", text: $aliases)
                    Text("支持 https://b23.tv/… 和 bilibili.com/video/…；链接只保存在本机，不会直接开放给老人点播。")
                        .font(.callout)
                }
                Section {
                    Button(model.isImportingContent ? "正在读取视频…" : "保存为待测试节目") {
                        Task {
                            result = await model.addContent(title: title, aliasesText: aliases, link: link)
                        }
                    }
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty || link.trimmingCharacters(in: .whitespaces).isEmpty || model.isImportingContent)
                    if !result.isEmpty { Text(result) }
                }
            }
            .font(.system(size: 19))
            .navigationTitle("添加节目")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
    }
}

private struct DiagnosticShareView: UIViewControllerRepresentable {
    let report: String

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [report], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) { }
}
