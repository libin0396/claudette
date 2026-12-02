import AppKit
import Darwin
import SwiftUI

struct ChatItem: Identifiable {
    let id = UUID()
    let role: String
    let text: String
    var approval: Approval? = nil
}

@MainActor
final class DesktopModel: ObservableObject {
    @Published var host = ""
    @Published var draft = ""
    @Published private(set) var project: URL? = nil
    @Published private(set) var items: [ChatItem] = []
    @Published private(set) var status = "未连接"
    @Published private(set) var active = false
    @Published private(set) var canSend = false
    private var child: ChildProcess?
    private var generation: UUID?
    private var session = SessionProtocol()
    private var doctor = false
    private var stopping = false

    func selectProject() {
        guard !active else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选用此项目"
        if panel.runModal() == .OK, let url = panel.url {
            do { project = try Launch.project(url) }
            catch { add("提示", error.localizedDescription) }
        }
    }

    func start(doctor: Bool) {
        guard !active, let project else { return }
        let host = self.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = UUID()
        do {
            guard let resources = Bundle.main.resourceURL else {
                throw DesktopError.input("应用资源目录不存在。")
            }
            let executable = resources.appendingPathComponent("engine/claudette-darwin-arm64")
            guard FileManager.default.isExecutableFile(atPath: executable.path) else {
                throw DesktopError.input("应用缺少内置 Claudette。请使用完整的应用包。")
            }
            let directory = try Launch.project(project)
            let started = try ChildProcess(executable: executable, project: directory, host: host,
                                           doctor: doctor) { [weak self] event in
                DispatchQueue.main.async { self?.receive(event, for: id) }
            }
            child = started
            generation = id
            self.doctor = doctor
            stopping = false
            session = SessionProtocol()
            active = true
            status = doctor ? "正在检查连接" : "正在连接远端"
            if !doctor { started.send(SessionProtocol.initialize()) }
            DispatchQueue.main.asyncAfter(deadline: .now() + (doctor ? 45 : 90)) { [weak self] in
                guard let self, self.generation == id, !self.stopping,
                      self.doctor || !self.session.ready else { return }
                self.add("提示", "等待远端超时。请检查 SSH 主机、密钥、网络和远端 Claude Code。")
                self.stop()
            }
        } catch {
            status = "未能启动"
            add("提示", error.localizedDescription)
        }
        updateComposer()
    }

    func submit() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.utf8.count > 48_000 {
            add("提示", "单条消息太长，请拆分后发送。")
            return
        }
        guard !stopping, let effects = session.prompt(text) else { return }
        draft = ""
        add("你", text)
        apply(effects)
    }

    func decide(_ id: String, allow: Bool) {
        guard !stopping, let effects = session.decide(id, allow: allow) else { return }
        apply(effects)
        add("提示", allow ? "已发送单次授权。" : "已拒绝。")
    }

    func stop() {
        guard let child, let generation, !stopping else { return }
        stopping = true
        status = "正在断开"
        apply(session.close())
        child.terminate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self, weak child] in
            guard self?.generation == generation, let child, child.running else { return }
            _ = Darwin.kill(child.pid, SIGKILL)
        }
    }

    private func receive(_ event: ChildEvent, for id: UUID) {
        guard id == generation else { return }
        switch event {
        case .failed(let value):
            add("提示", value)
            stop()
        case .exit(let code):
            apply(session.close())
            let stopped = stopping
            child = nil
            active = false
            stopping = false
            generation = nil
            status = stopped ? "已断开" : (code == 0 ? (doctor ? "连接检查通过" : "会话结束") : "客户端退出（\(code)）")
        case .lines(let lines, let diagnostic):
            for bytes in lines where !bytes.isEmpty {
                if diagnostic || doctor {
                    add("提示", String(decoding: bytes, as: UTF8.self))
                } else if !stopping {
                    guard let data = try? JSONSerialization.jsonObject(with: bytes), let frame = data as? Frame else {
                        add("提示", "客户端返回了无法识别的会话数据。")
                        stop()
                        break
                    }
                    apply(session.receive(frame))
                }
            }
        }
        updateComposer()
    }

    private func apply(_ effects: [SessionEffect]) {
        for effect in effects {
            switch effect {
            case .send(let value): if !stopping { child?.send(value) }
            case .state(let value): if !stopping { status = value }
            case .assistant(let value): add("Claude", value)
            case .notice(let value): add("提示", value)
            case .fatal(let value): add("提示", value); stop()
            case .approval(let value):
                items.append(ChatItem(role: "本机操作", text: value.tool, approval: value))
            case .clear(let id):
                if let index = items.firstIndex(where: { $0.approval?.id == id }) {
                    items[index].approval = nil
                    items[index] = ChatItem(role: "本机操作", text: items[index].text + " · 审批已结束")
                }
            }
        }
        updateComposer()
    }

    private func add(_ role: String, _ text: String) {
        let clipped = String(text.prefix(24_000))
        items.append(ChatItem(role: role, text: clipped))
        if items.count > 300, let index = items.firstIndex(where: { $0.approval == nil }) {
            items.remove(at: index)
        }
    }

    private func updateComposer() {
        canSend = active && !doctor && !stopping && session.ready && !session.busy
    }
}

@MainActor
struct DesktopView: View {
    @ObservedObject var model: DesktopModel
    @State private var confirm = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            conversation
            Divider()
            composer
        }
        .frame(minWidth: 610, minHeight: 525)
        .confirmationDialog("开始新会话？", isPresented: $confirm, titleVisibility: .visible) {
            Button("开始会话") { model.start(doctor: false) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("远端可以读取选中的项目。获准的命令以你的 Mac 用户权限运行，可能访问项目外资源。请只使用你信任的主机和项目。")
        }
        .onDisappear { model.stop() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Claudette").font(.title2.bold())
                Spacer()
                Text(model.status).font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                TextField("SSH 主机或别名", text: $model.host)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 210).disabled(model.active)
                Button("选择项目…") { model.selectProject() }.disabled(model.active)
                Text(model.project?.lastPathComponent ?? "未选择项目")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    .help(model.project?.path ?? "")
                Spacer()
                if model.active {
                    Button("断开") { model.stop() }
                } else {
                    Button("检查连接") { model.start(doctor: true) }.disabled(!canConnect)
                    Button("开始会话") { confirm = true }.buttonStyle(.borderedProminent).disabled(!canConnect)
                }
            }
        }
        .padding(16)
    }

    private var canConnect: Bool {
        model.project != nil && !model.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if model.items.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("开始一个本机项目会话").font(.headline)
                            Text("选择项目，连接你的 SSH 主机。对话在这里，工具操作在 Mac 上。")
                                .font(.callout).foregroundStyle(.secondary)
                        }.padding(.vertical, 20)
                    }
                    ForEach(model.items) { item in
                        HStack {
                            if item.role == "你" { Spacer(minLength: 45) }
                            message(item)
                            if item.role != "你" { Spacer(minLength: 35) }
                        }.id(item.id)
                    }
                    Color.clear.frame(height: 1).id("chat-bottom")
                }
                .padding(18)
            }
            .onChange(of: model.items.last?.id) { _ in
                proxy.scrollTo("chat-bottom", anchor: .bottom)
            }
        }
    }

    private func message(_ item: ChatItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.role).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(item.text).textSelection(.enabled)
            if let approval = item.approval {
                ScrollView([.vertical, .horizontal]) {
                    Text(approval.detail).font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled).padding(8)
                }.frame(minHeight: 74, maxHeight: 210)
                HStack {
                    Button("拒绝", role: .destructive) { model.decide(approval.id, allow: false) }
                    Button("仅允许这一次") { model.decide(approval.id, allow: true) }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: item.approval == nil ? 610 : .infinity, alignment: .leading)
        .background(item.role == "你" ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 12))
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 12) {
            TextEditor(text: $model.draft)
                .font(.body).frame(height: 61).padding(5)
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.secondary.opacity(0.3)))
                .disabled(!model.canSend)
                .accessibilityLabel("消息")
            Button("发送") { model.submit() }
                .keyboardShortcut(.return, modifiers: [.command])
                .buttonStyle(.borderedProminent)
                .disabled(!model.canSend || model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }.padding(16)
    }
}

@main @MainActor
struct ClaudetteDesktop: App {
    @StateObject private var model = DesktopModel()

    init() {
        _ = Darwin.signal(SIGPIPE, SIG_IGN)
    }

    var body: some Scene {
        Window("Claudette", id: "main") {
            DesktopView(model: model)
        }
        .defaultSize(width: 850, height: 660)
    }
}
