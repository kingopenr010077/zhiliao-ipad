import Foundation

/// 与安卓 NotepadSync 协议对齐的记事本信令板。
/// 记事本只交换 offer/answer/bye 的 DT1 连接码，不传聊天内容。
/// 读：POST submit_pw=<密码>&checkpw=yes，从 HTML 的 <textarea class='content'> 取内容
/// 写：POST t=<内容>，HTTP 200 即成功
@MainActor
final class NotepadSync: ObservableObject {
    @Published var boardURL: String = "https://notepad.cool/museai"
    @Published var password: String = ""

    private let session = URLSession.shared
    private let boardTTL: Int64 = 10 * 60 * 1000

    struct BoardLine {
        var from: String
        var to: String
        var ts: Int64
        var kind: String   // offer / answer / bye
        var payload: String
    }

    var isConfigured: Bool { !boardURL.isEmpty && !password.isEmpty }

    func configure(url: String, password: String) {
        if !url.isEmpty { self.boardURL = url }
        self.password = password
    }

    // MARK: - 读写板

    func readBoard() async -> [BoardLine]? {
        guard isConfigured, let url = URL(string: boardURL) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("DirectTalk/1.0 (iPad)", forHTTPHeaderField: "User-Agent")
        let body = "submit_pw=" + pctEncode(password) + "&checkpw=yes"
        req.httpBody = body.data(using: .utf8)
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let html = String(data: data, encoding: .utf8),
              let content = extractTextarea(html) else { return nil }
        return parseBoard(content)
    }

    func writeBoardLine(_ line: BoardLine) async -> Bool {
        guard let current = await readBoard() else { return false }
        var merged = mergeLines(current, line)
        let content = merged.map { formatLine($0) }.joined(separator: "\n")
        return await writeNote(content)
    }

    private func writeNote(_ content: String) async -> Bool {
        guard isConfigured, let url = URL(string: boardURL) else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("DirectTalk/1.0 (iPad)", forHTTPHeaderField: "User-Agent")
        req.httpBody = ("t=" + pctEncode(content)).data(using: .utf8)
        guard let (_, resp) = try? await session.data(for: req) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }

    // MARK: - 解析（纯逻辑，与安卓一致）

    func parseBoard(_ content: String, now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> [BoardLine] {
        var out: [BoardLine] = []
        for raw in content.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            let parts = line.split(separator: " ").map(String.init)
            guard parts.count == 7, parts[0] == "from", parts[2] == "to",
                  let ts = Int64(parts[4]), ["offer", "answer", "bye"].contains(parts[5]),
                  !parts[1].isEmpty, !parts[3].isEmpty, !parts[6].isEmpty else { continue }
            if now - ts > boardTTL { continue }  // 过期行丢弃
            out.append(BoardLine(from: parts[1], to: parts[3], ts: ts, kind: parts[5], payload: parts[6]))
        }
        return out
    }

    func formatLine(_ l: BoardLine) -> String {
        "from \(l.from) to \(l.to) \(l.ts) \(l.kind) \(l.payload)"
    }

    private func mergeLines(_ current: [BoardLine], _ new: BoardLine) -> [BoardLine] {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let kept = current.filter { line in
            now - line.ts <= boardTTL &&
            !(line.from == new.from && line.kind == new.kind && line.to == new.to)
        }
        return kept + [new]
    }

    /// 取对方发来的最新 offer（板内顺序优先，后出现更新）
    func latestOffer(lines: [BoardLine], myId: String) -> BoardLine? {
        lines.enumerated().reversed().first { l in
            l.element.kind == "offer" && l.element.from != myId &&
            (l.element.to == myId || l.element.to == "*")
        }?.element
    }

    func latestAnswer(lines: [BoardLine], myId: String) -> BoardLine? {
        lines.enumerated().reversed().first { l in
            l.element.kind == "answer" && l.element.to == myId && l.element.from != myId
        }?.element
    }

    // MARK: - HTML textarea 提取 + 实体解码

    func extractTextarea(_ html: String) -> String? {
        guard let start = html.range(of: "<textarea"),
              let gt = html.range(of: ">", range: start.upperBound..<html.endIndex),
              let end = html.range(of: "</textarea>", range: gt.upperBound..<html.endIndex) else { return nil }
        return htmlDecode(String(html[gt.upperBound..<end.lowerBound]))
    }

    func htmlDecode(_ s: String) -> String {
        if !s.contains("&") { return s }
        return s
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    private func pctEncode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s
    }
}
