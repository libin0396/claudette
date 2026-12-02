import Foundation

typealias Frame = [String: Any]
let maxFrameBytes = 2 * 1024 * 1024

enum DesktopError: LocalizedError {
    case input(String)
    var errorDescription: String? {
        switch self { case .input(let value): return value }
    }
}

enum Launch {
    static let mutations: Set<String> = ["Bash", "Write", "Edit", "NotebookEdit"]
    static let tools = "Read,Glob,Grep,Bash,Edit,Write,NotebookEdit,ToolSearch"

    static func args(doctor: Bool) throws -> [String] {
        if doctor { return ["+doctor"] }
        let ask = ["permissions": ["ask": mutations.sorted().map { "mcp__cc__" + $0 }]]
        let data = try JSONSerialization.data(withJSONObject: ask, options: [.sortedKeys])
        return ["-p", "--input-format=stream-json", "--output-format=stream-json", "--verbose",
                "--permission-prompt-tool=stdio", "--permission-mode=default", "--setting-sources=",
                "--strict-mcp-config", "--tools=" + tools,
                "--settings=" + String(decoding: data, as: UTF8.self)]
    }

    static func environment(host: String, source: [String: String]) throws -> [String: String] {
        let expression = #"^(?:[A-Za-z0-9_.][A-Za-z0-9_.-]*@)?[A-Za-z0-9][A-Za-z0-9_.-]{0,252}$"#
        guard !host.contains(where: { $0.isWhitespace }),
              host.range(of: expression, options: .regularExpression) != nil else {
            throw DesktopError.input("请输入 SSH 主机名、IPv4 或 SSH 别名；端口请在 SSH 配置里指定。")
        }
        let keep: Set<String> = ["HOME", "USER", "LOGNAME", "SHELL", "SSH_AUTH_SOCK", "TMPDIR", "PATH"]
        var env = source.filter { keep.contains($0.key) }
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:" + (env["PATH"] ?? "")
        env["CLAUDETTE_HOST"] = host
        env["CLAUDETTE_PREFIX"] = "+"
        env["CLAUDETTE_FORWARD_CLAUDE_ENV"] = "false"
        env["CLAUDETTE_FORWARD_ENV"] = ","
        env["CLAUDETTE_LOG"] = "/dev/null"
        env["CLAUDETTE_BROWSER"] = "none"
        env["CLAUDETTE_SSH"] = "/usr/bin/ssh -oBatchMode=yes -oStrictHostKeyChecking=yes -oConnectTimeout=10 -oForwardAgent=no"
        env["LANG"] = "en_US.UTF-8"
        return env
    }

    static func project(_ url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> URL {
        let path = url.resolvingSymlinksInPath().standardizedFileURL
        let homePath = home.resolvingSymlinksInPath().standardizedFileURL
        var isDirectory: ObjCBool = false
        guard path.path != "/", path.path != homePath.path,
              FileManager.default.fileExists(atPath: path.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw DesktopError.input("请选择具体的本机项目文件夹，不要选择主目录或磁盘。")
        }
        return path
    }
}

struct LineReader {
    private var rest = Data()

    mutating func feed(_ chunk: Data) throws -> [Data] {
        rest.append(chunk)
        var cursor = rest.startIndex
        var lines: [Data] = []
        while cursor < rest.endIndex, let end = rest[cursor...].firstIndex(of: 10) {
            guard end - cursor <= maxFrameBytes else { throw DesktopError.input("客户端单行输出超过限制。") }
            lines.append(Data(rest[cursor..<end]))
            cursor = end + 1
        }
        if cursor > rest.startIndex { rest.removeSubrange(rest.startIndex..<cursor) }
        guard rest.count <= maxFrameBytes else { throw DesktopError.input("客户端单行输出超过限制。") }
        return lines
    }

    mutating func finish() -> Data {
        let remaining = rest
        rest.removeAll()
        return remaining
    }
}

struct Approval: Identifiable {
    let id: String
    let tool: String
    let detail: String
}

enum SessionEffect {
    case send(Frame)
    case state(String)
    case approval(Approval)
    case clear(String)
    case assistant(String)
    case notice(String)
    case fatal(String)
}

struct SessionProtocol {
    private(set) var ready = false
    private(set) var busy = false
    private(set) var closed = false
    private var pending: [String: Frame] = [:]
    private var seen: Set<String> = []

    static func initialize() -> Frame {
        ["type": "control_request", "request_id": "desktop-init",
         "request": ["subtype": "initialize", "sdkMcpServers": [String]()]]
    }

    mutating func prompt(_ text: String) -> [SessionEffect]? {
        guard ready, !busy, !closed, !text.isEmpty, text.utf8.count <= 48_000 else { return nil }
        busy = true
        return [.state("Claude 正在处理"), .send([
            "type": "user", "session_id": "", "parent_tool_use_id": NSNull(),
            "message": ["role": "user", "content": [["type": "text", "text": text]]]
        ])]
    }

    mutating func decide(_ id: String, allow: Bool) -> [SessionEffect]? {
        guard !closed, let input = pending.removeValue(forKey: id) else { return nil }
        let answer: Frame = allow ? ["behavior": "allow", "updatedInput": input] : Self.deny
        return [.clear(id), .state(pending.isEmpty ? "Claude 正在处理" : "等待你审批"),
                .send(Self.response(id, answer: answer))]
    }

    mutating func close() -> [SessionEffect] {
        closed = true
        ready = false
        busy = false
        return clearPending()
    }

    private mutating func clearPending() -> [SessionEffect] {
        let clears = pending.keys.sorted().map { SessionEffect.clear($0) }
        pending.removeAll()
        return clears
    }

    private static let deny: Frame = ["behavior": "deny", "message": "User did not approve this desktop operation."]

    private static func response(_ id: String, answer: Frame? = nil) -> Frame {
        var value: Frame = ["request_id": id]
        if let answer {
            value["subtype"] = "success"
            value["response"] = answer
        } else {
            value["subtype"] = "error"
            value["error"] = "Unsupported desktop control request"
        }
        return ["type": "control_response", "response": value]
    }

    mutating func receive(_ frame: Frame) -> [SessionEffect] {
        guard !closed else { return [] }
        switch frame["type"] as? String {
        case "control_response":
            guard !ready, let response = frame["response"] as? Frame,
                  response["request_id"] as? String == "desktop-init" else { return [] }
            guard response["subtype"] as? String == "success" else {
                return [.fatal("远端会话初始化失败：" + String(describing: response["error"] ?? "未知错误"))]
            }
            ready = true
            return [.state("已连接，可以发消息")]
        case "control_cancel_request":
            guard let id = frame["request_id"] as? String, pending.removeValue(forKey: id) != nil else { return [] }
            return [.clear(id), .state(pending.isEmpty ? "Claude 正在处理" : "等待你审批")]
        case "control_request":
            guard let id = frame["request_id"] as? String, !id.isEmpty, id.utf8.count <= 128,
                  seen.insert(id).inserted else { return [] }
            guard seen.count <= 4096 else { return [.fatal("会话的控制请求过多，请重新连接。")] }
            let request = frame["request"] as? Frame ?? [:]
            guard request["subtype"] as? String == "can_use_tool" else { return [.send(Self.response(id))] }
            guard ready, busy, pending.count < 8, let tool = request["tool_name"] as? String,
                  Launch.mutations.contains(tool), let input = request["input"] as? Frame,
                  let bytes = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys, .prettyPrinted]),
                  bytes.count <= 20_000 else { return [.send(Self.response(id, answer: Self.deny))] }
            pending[id] = input
            let detail = String(decoding: bytes, as: UTF8.self).unicodeScalars.map { scalar in
                CharacterSet.controlCharacters.contains(scalar) && scalar != "\n" && scalar != "\t"
                    ? String(format: "\\u%04X", scalar.value) : String(scalar)
            }.joined()
            return [.approval(Approval(id: id, tool: tool, detail: detail)), .state("等待你审批")]
        case "assistant":
            let message = frame["message"] as? Frame
            let content = message?["content"] as? [Frame] ?? []
            return content.compactMap {
                guard $0["type"] as? String == "text", let text = $0["text"] as? String else { return nil }
                return .assistant(text)
            }
        case "result":
            busy = false
            let subtype = frame["subtype"] as? String ?? ""
            var effects = clearPending()
            if frame["is_error"] as? Bool == true || subtype.hasPrefix("error") {
                effects.append(.notice(String(describing: frame["errors"] ?? frame["result"] ?? subtype)))
            }
            effects.append(.state(ready ? "已连接，可以发消息" : "等待初始化"))
            return effects
        default: return []
        }
    }
}
