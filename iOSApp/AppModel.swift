import AVFoundation
import Combine
import FamilyTVCore
import Foundation

@MainActor
final class AppModel: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published var prompt = "按住说话"
    @Published var transcript = ""
    @Published var isListening = false
    @Published var isBusy = false

    private let speech = SpeechRecognizer()
    private let matcher = IntentMatcher()
    private let resolver = BilibiliResolver()
    private let nativeVerification = NativeTVApplicationVerification()
    // Inert placeholder; every network entry point requires a configured private IP.
    private var television = DLNAController(televisionIP: "127.0.0.1")
    @Published private(set) var televisionIP = ""
    @Published private(set) var nativePlayback = (UserDefaults.standard.object(forKey: "family.nativePlayback") as? Bool) ?? true
    var receiverDescription: String { nativePlayback ? "云视听直链播放（实验），免 ADB 启动，端口 4004 / 9958" : "乐播投屏，端口 49152" }
    func setNativePlayback(_ enabled: Bool) {
        guard canManage else { return }
        nativePlayback = enabled
        UserDefaults.standard.set(enabled, forKey: "family.nativePlayback")
        testedForApproval.removeAll()
        connectionCheck = "播放方式已更改，请重新检查连接。"
    }
    @Published private(set) var isCheckingTelevision = false
    @Published private(set) var connectionCheck = "尚未检查；请在电视所在 Wi-Fi 下操作。"
    @Published private(set) var diagnosticStorageError = ""
    @Published private(set) var managedContent: [ContentItem] = []
    @Published private(set) var isImportingContent = false
    @Published private(set) var isTestingContent = false
    @Published private(set) var contentTestMessage = ""
    private var speaker = AVSpeechSynthesizer()
    private var recognitionID: UUID?
    private var finalText: String?
    private var released = false
    private var recognitionTimeout: Task<Void, Never>?
    private var playbackTask: Task<Void, Never>?
    @Published private(set) var diagnostics: [String] = []
    private var spokenPrompts: [ObjectIdentifier: String] = [:]
    private var testedForApproval: Set<UUID> = []

    override init() {
        super.init()
        if let saved = UserDefaults.standard.string(forKey: "family.televisionIP"),
           let valid = TelevisionAddress.normalized(saved) {
            televisionIP = valid
            television = DLNAController(televisionIP: valid)
        }
        if let file = diagnosticFile, let saved = try? String(contentsOf: file, encoding: .utf8) {
            diagnostics = Array(saved.components(separatedBy: "\n").filter { !$0.isEmpty }.suffix(200))
        }
        if let data = UserDefaults.standard.data(forKey: "family.managedContent"),
           let saved = try? JSONDecoder().decode([ContentItem].self, from: data) {
            managedContent = saved
        }
    }

    var canManage: Bool { !isBusy && !isListening && !isCheckingTelevision && !isImportingContent && !isTestingContent }

    var allContent: [ContentItem] { FamilyLibrary.initial + managedContent }

    func addContent(title: String, aliasesText: String, link: String) async -> String {
        guard canManage else { return "请等当前操作结束后再添加。" }
        let enteredTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !enteredTitle.isEmpty else { return "请填写节目名称。" }
        guard BilibiliResolver.acceptedURL(link) != nil else {
            return ImportError.invalidLink.localizedDescription
        }
        var aliases = aliasesText.split(whereSeparator: { ",，、\n".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        aliases.insert(enteredTitle, at: 0)
        aliases = aliases.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        let existingAliases = Set(allContent.flatMap(\.aliases))
        guard aliases.allSatisfy({ !existingAliases.contains($0) }) else {
            return "节目名称或常用叫法与现有节目重复，请换一种说法。"
        }
        isImportingContent = true
        defer { isImportingContent = false }
        do {
            let imported = try await resolver.importVideo(from: link)
            guard !allContent.contains(where: { $0.aid == imported.aid && $0.cid == imported.cid }) else {
                return "这个视频已经添加过了。"
            }
            managedContent.append(ContentItem(title: enteredTitle, aliases: aliases, provider: .bilibili,
                                              aid: imported.aid, cid: imported.cid, status: .draft))
            persistContent()
            record("content", "draft.added")
            return "已保存为待测试节目。现在还不能用语音播放。"
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? "暂时无法读取这个视频，请稍后重试。"
            record("content", "draft.import.failure")
            return message
        }
    }

    func updateContent(id: UUID, title: String, aliasesText: String) -> String {
        guard canManage, let index = managedContent.firstIndex(where: { $0.id == id }) else {
            return "请等当前操作结束后再保存。"
        }
        let enteredTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !enteredTitle.isEmpty else { return "请填写节目名称。" }
        var aliases = aliasesText.split(whereSeparator: { ",，、\n".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        aliases.insert(enteredTitle, at: 0)
        aliases = aliases.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        let otherAliases = Set(allContent.filter { $0.id != id }.flatMap(\.aliases))
        guard aliases.allSatisfy({ !otherAliases.contains($0) }) else {
            return "节目名称或常用叫法与其他节目重复，请换一种说法。"
        }
        let old = managedContent[index]
        managedContent[index] = ContentItem(id: old.id, title: enteredTitle, aliases: aliases,
                                            provider: old.provider, aid: old.aid, cid: old.cid,
                                            status: .draft)
        testedForApproval.remove(id)
        persistContent()
        record("content", "item.updated")
        return "修改已保存。修改后需要重新做现场测试。"
    }

    func deleteContent(id: UUID) {
        guard canManage, managedContent.contains(where: { $0.id == id }) else { return }
        managedContent.removeAll { $0.id == id }
        testedForApproval.remove(id)
        persistContent()
        record("content", "item.deleted")
    }

    func testContent(id: UUID) async {
        guard canManage, let item = managedContent.first(where: { $0.id == id }), item.status != .ready else { return }
        isTestingContent = true
        contentTestMessage = "正在准备测试节目…"
        let attempt = String(UUID().uuidString.prefix(8))
        record(attempt, "content.test.resolve.start")
        defer { isTestingContent = false }
        do {
            contentTestMessage = "正在连接电视并启动测试播放…"
            record(attempt, "content.test.television.start")
            try await sendPlayback(item, testing: true, attempt: attempt)
            testedForApproval.insert(id)
            contentTestMessage = "电视已接受播放请求。请亲眼确认画面和声音；正常后再点确认按钮。"
            record(attempt, "content.test.request.success")
        } catch {
            testedForApproval.remove(id)
            let detail = error as NSError
            contentTestMessage = "测试未成功（\(detail.code)）。节目仍是待测试状态。"
            record(attempt, "content.test.failure domain=\(detail.domain) code=\(detail.code)")
        }
    }

    func canApproveContent(id: UUID) -> Bool { testedForApproval.contains(id) }

    func approveContent(id: UUID) -> String {
        guard canManage, testedForApproval.contains(id),
              let index = managedContent.firstIndex(where: { $0.id == id }) else {
            return "请先在父母家完成本次现场播放测试。"
        }
        let old = managedContent[index]
        managedContent[index] = ContentItem(id: old.id, title: old.title, aliases: old.aliases,
                                            provider: old.provider, aid: old.aid, cid: old.cid,
                                            status: .ready)
        testedForApproval.remove(id)
        persistContent()
        contentTestMessage = "已启用《\(old.title)》的语音点播。"
        record("content", "item.approved.ready")
        return contentTestMessage
    }

    private func persistContent() {
        guard let data = try? JSONEncoder().encode(managedContent) else {
            diagnosticStorageError = "节目更改暂未保存，请不要关闭 App，并稍后重试。"
            return
        }
        UserDefaults.standard.set(data, forKey: "family.managedContent")
    }

    private var diagnosticFile: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("playback-diagnostics.log")
    }

    var diagnosticReport: String {
        "家庭电视语音投屏诊断\n导出时间：\(Date().formatted())\n播放方式：\(receiverDescription)\n仅记录阶段、时间和错误码，不记录录音、说话原文、账号或视频地址。\n\n" + diagnostics.joined(separator: "\n")
    }

    func saveTelevisionAddress(_ input: String) -> String {
        guard canManage else { return "请等当前操作结束后再保存。" }
        guard let address = TelevisionAddress.normalized(input) else {
            return "请输入局域网 IPv4 地址，例如 10.23.45.67；不要填写网址或端口。"
        }
        guard address != televisionIP else { return "已保存：\(address)" }
        nativeVerification.reset()
        televisionIP = address
        television = DLNAController(televisionIP: address)
        UserDefaults.standard.set(address, forKey: "family.televisionIP")
        connectionCheck = "地址已保存，尚未检查。"
        record("settings", "television.address.updated")
        return "已保存：\(address)"
    }

    func checkTelevision() async {
        guard canManage else { return }
        guard TelevisionAddress.normalized(televisionIP) != nil else {
            connectionCheck = "请先填写并保存电视的局域网地址。"
            return
        }
        isCheckingTelevision = true
        connectionCheck = "正在读取电视状态，不会改变播放…"
        let attempt = String(UUID().uuidString.prefix(8))
        record(attempt, "check.start")
        defer { isCheckingTelevision = false }
        do {
            // A fresh controller verifies the saved address, not a cached endpoint.
            var checkIP = televisionIP
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--tv-read-only-check"),
               let override = ProcessInfo.processInfo.environment["FAMILY_TV_DIAGNOSTIC_IP"],
               let valid = TelevisionAddress.normalized(override) {
                checkIP = valid
            }
            #endif
            if nativePlayback {
                let verification = checkIP == televisionIP ? nativeVerification : nil
                try await NativeTVController(televisionIP: checkIP, verification: verification).check()
                connectionCheck = "电视启动服务可连接，已找到云视听；无需开启 ADB。检查不会改变当前播放，实际点播仍需验证。"
                record(attempt, "check.native.success")
            } else {
                let info = try await DLNAController(televisionIP: checkIP).transportInfo()
                connectionCheck = "接收端已响应，播放状态：\(info.state)。这不代表节目播放已验证。"
                record(attempt, "check.success state=\(info.state)")
            }
        } catch {
            let detail = error as NSError
            connectionCheck = "未能读取电视状态：\(error.localizedDescription)（\(detail.code)）。"
            record(attempt, "check.failure domain=\(detail.domain) code=\(detail.code)")
        }
        #if DEBUG
        print("TV_READ_ONLY_CHECK: \(connectionCheck)")
        #endif
    }

    private func record(_ attempt: String, _ event: String) {
        diagnostics.append("\(Date().timeIntervalSince1970) [\(attempt)] \(event)")
        diagnostics = Array(diagnostics.suffix(200))
        guard let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try diagnostics.joined(separator: "\n").write(to: directory.appendingPathComponent("playback-diagnostics.log"), atomically: true, encoding: .utf8)
            diagnosticStorageError = ""
        } catch {
            diagnosticStorageError = "日志暂未保存到磁盘，仍可分享当前记录。"
            print("Playback diagnostics write failed: \((error as NSError).code)")
        }
    }

    func prepare() async {
        await speech.requestPermissions()
    }

    func beginListening() {
        guard canManage else { return }
        transcript = ""
        prompt = "请说想看的节目"
        isListening = true
        resetSpeaker()
        let id = UUID()
        recognitionID = id
        record(String(id.uuidString.prefix(8)), "recognition.start")
        finalText = nil
        released = false

        do {
            try speech.start { [weak self] text, isFinal in
                Task { @MainActor in
                    guard let self, self.recognitionID == id else { return }
                    self.transcript = text
                    if isFinal {
                        self.finalText = text
                        if self.released { await self.completeRecognition(id) }
                    }
                }
            }
        } catch {
            record(String(id.uuidString.prefix(8)), "recognition.failure")
            isListening = false
            recognitionID = nil
            speech.cancel()
            fail("没有听清，请再说一次")
        }
    }

    func endListening() {
        guard isListening else { return }
        isListening = false
        isBusy = true
        released = true
        prompt = "正在识别"
        speech.finish()
        guard let id = recognitionID else { isBusy = false; return }
        recognitionTimeout = Task { [weak self] in
            guard let self else { return }
            if self.finalText != nil {
                self.recognitionTimeout = nil
                await self.completeRecognition(id)
                return
            }
            do { try await Task.sleep(nanoseconds: 4_000_000_000) }
            catch { return }
            guard self.recognitionID == id else { return }
            self.recognitionID = nil
            self.record(String(id.uuidString.prefix(8)), "recognition.timeout")
            self.speech.cancel()
            self.isBusy = false
            self.fail("识别超时，请再说一次")
        }
    }

    private func completeRecognition(_ id: UUID) async {
        guard recognitionID == id, let text = finalText else { return }
        record(String(id.uuidString.prefix(8)), "recognition.final")
        recognitionID = nil
        recognitionTimeout?.cancel()
        recognitionTimeout = nil
        speech.cancel()
        isListening = false
        isBusy = true
        await handle(text)
    }


    private func handle(_ text: String) async {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            isBusy = false
            fail("没有听清，请再说一次")
            return
        }

        switch matcher.match(text, in: allContent) {
        case let .matched(item):
            record("match", "ready.matched")
            playbackTask = Task { await play(item) }
        case .notFound:
            record("match", "notFound")
            isBusy = false
            fail("现在还没有这个节目")
        case .ambiguous:
            record("match", "ambiguous")
            isBusy = false
            fail("暂时不能播放")
        }
    }

    private func play(_ item: ContentItem) async {
        guard !Task.isCancelled else { return }
        let attempt = String(UUID().uuidString.prefix(8))
        let started = Date()
        var stage = "resolve"
        isBusy = true
        prompt = "正在准备节目"
        record(attempt, "resolve.start")
        defer { isBusy = false }

        do {
            try Task.checkCancellation()
            stage = "television"
            prompt = "正在连接电视"
            speak("正在连接电视")
            record(attempt, "television.start")
            try await sendPlayback(item, testing: false, attempt: attempt)
            try Task.checkCancellation()
            record(attempt, "play.success elapsed=\(Date().timeIntervalSince(started))")
            if nativePlayback {
                speak("已请求播放\(item.title)", displaying: "已请求播放《\(item.title)》，请看电视")
            } else {
                speak("正在播放\(item.title)", displaying: "正在播放《\(item.title)》")
            }
        } catch {
            let detail = error as NSError
            record(attempt, "\(stage).failure domain=\(detail.domain) code=\(detail.code) cancelled=\(Task.isCancelled) elapsed=\(Date().timeIntervalSince(started))")
            guard !Task.isCancelled else { return }
            if stage == "resolve" {
                fail("节目暂时无法获取")
            } else {
                // Keep the connection cue visible until its queued outcome is
                // spoken, even when the network rejects the request immediately.
                speak("暂时无法连接或控制电视", displaying: "暂时无法连接或控制电视")
            }
        }
    }

    private func sendPlayback(_ item: ContentItem, testing: Bool, attempt: String) async throws {
        guard TelevisionAddress.normalized(televisionIP) != nil else {
            throw NativeTVError.connection
        }
        if nativePlayback {
            record(attempt, "native.launch.start")
            let controller = NativeTVController(televisionIP: televisionIP, verification: nativeVerification)
            try await controller.play(item, testing: testing) { [weak self] event in
                Task { @MainActor in self?.record(attempt, event) }
            }
            record(attempt, "native.launch.accepted")
        } else {
            let url = try await (testing ? resolver.resolveForTesting(item) : resolver.resolve(item))
            try Task.checkCancellation()
            try await television.play(url: url, title: item.title) { [weak self] event in
                Task { @MainActor in self?.record(attempt, event) }
            }
        }
    }

    private func fail(_ message: String) {
        prompt = message
        speak(message)
    }

    private func resetSpeaker() {
        spokenPrompts.removeAll()
        speaker.stopSpeaking(at: .immediate)
        // Do not reuse a cancelled queue across record/playback transitions.
        speaker = AVSpeechSynthesizer()
        speaker.usesApplicationAudioSession = true
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let speakerID = ObjectIdentifier(synthesizer)
        let utteranceID = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard speakerID == ObjectIdentifier(self.speaker) else { return }
            if let text = self.spokenPrompts.removeValue(forKey: utteranceID) {
                self.prompt = text
            }
        }
    }

    private func speak(_ value: String, immediately: Bool = false, displaying text: String? = nil) {
        // Only a new explicit user action interrupts an old reply. Ordinary
        // outcomes queue behind it so a fast network failure cannot cut it off.
        if immediately { resetSpeaker() }
        speaker.usesApplicationAudioSession = true
        speaker.delegate = self
        // Recognition uses a record-only session. Deactivation alone does not
        // restore playback, so explicitly configure it for every spoken reply.
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try session.setActive(true)
        } catch {
            prompt = "\(value)\n语音提示暂不可用"
            return
        }
        let utterance = AVSpeechUtterance(string: value)
        utterance.volume = 1
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        utterance.rate = 0.42
        utterance.preUtteranceDelay = immediately ? 0 : 0.8
        utterance.postUtteranceDelay = 0.2
        if let text { spokenPrompts[ObjectIdentifier(utterance)] = text }
        speaker.speak(utterance)
    }
}
