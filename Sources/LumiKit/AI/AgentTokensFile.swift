import Foundation

/// `~/.config/lumi/agent-tokens.yaml` — the `lpk_` tokens `lumi mcp`
/// reads (tui-client `cmd_mcp.go`: `tokens: [{server, token}]`, one per
/// server, mode 0600 or `lumi mcp` refuses it). The app writes it only
/// when the person asks ("Gravar para o lumi mcp"), replacing the entry of
/// the same server and keeping the others.
public enum AgentTokensFile {
    public struct Entry: Sendable, Equatable {
        public var server: String
        public var token: String
        public init(server: String, token: String) {
            self.server = server
            self.token = token
        }
    }

    public enum FileError: Error, Equatable, Sendable {
        /// Not an `lpk_` token (sessions never go in this file).
        case notAgentToken
        /// The existing file has content this writer does not understand;
        /// it is left untouched.
        case unrecognized(line: Int)
        case io(String)

        public var message: String {
            switch self {
            case .notAgentToken: return "Só tokens de agente (lpk_) vão neste arquivo."
            case .unrecognized(let line): return "agent-tokens.yaml tem um formato que o app não reconhece (linha \(line)); edite-o à mão."
            case .io(let m): return "Não foi possível gravar agent-tokens.yaml: \(m)"
            }
        }
    }

    public static var defaultURL: URL {
        ConfigPaths.directory.appendingPathComponent("agent-tokens.yaml", isDirectory: false)
    }

    /// The TUI's `serverKey`: trimmed, no trailing slash, lower-case
    /// scheme and host.
    public static func serverKey(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespaces)
        while s.hasSuffix("/") { s.removeLast() }
        guard var c = URLComponents(string: s), let host = c.host, !host.isEmpty else { return s }
        c.scheme = c.scheme?.lowercased()
        c.host = host.lowercased()
        return c.string ?? s
    }

    /// Parse the block-style document `lumi mcp` reads.
    public static func parse(_ text: String) throws(FileError) -> [Entry] {
        var out: [Entry] = []
        var inTokens = false
        var cur: Entry?
        func flush() { if let c = cur { out.append(c) }; cur = nil }
        for (i, rawLine) in text.components(separatedBy: "\n").enumerated() {
            let line = rawLine.replacingOccurrences(of: "\r", with: "")
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            if !line.hasPrefix(" ") && !line.hasPrefix("-") {
                guard trimmed == "tokens:" || trimmed == "tokens: []" else { throw .unrecognized(line: i + 1) }
                inTokens = true
                continue
            }
            guard inTokens else { throw .unrecognized(line: i + 1) }
            var body = trimmed
            if body.hasPrefix("- ") {
                flush()
                cur = Entry(server: "", token: "")
                body = String(body.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }
            guard cur != nil, let colon = body.firstIndex(of: ":") else { throw .unrecognized(line: i + 1) }
            let key = body[..<colon].trimmingCharacters(in: .whitespaces)
            let value = unquote(body[body.index(after: colon)...].trimmingCharacters(in: .whitespaces))
            switch key {
            case "server": cur?.server = value
            case "token": cur?.token = value
            default: throw .unrecognized(line: i + 1)
            }
        }
        flush()
        return out
    }

    public static func render(_ entries: [Entry]) -> String {
        var s = "# Tokens de agente (lpk_) do `lumi mcp`, um por servidor.\n"
        s += "# Gravado pelo app lumi (Ajustes → IA e agentes). Modo 0600: não compartilhe.\n"
        s += "tokens:\n"
        for e in entries {
            s += "  - server: \(quote(e.server))\n"
            s += "    token: \(quote(e.token))\n"
        }
        return s
    }

    /// Insert or replace the token of `server`, then write the file with
    /// mode 0600 (atomically: a 0600 temp file renamed over the old one).
    public static func upsert(server: String, token: String, at url: URL = defaultURL) throws(FileError) {
        guard token.hasPrefix("lpk_"), !token.contains(where: { $0.isWhitespace || $0 == "\"" }) else { throw .notAgentToken }
        let fm = FileManager.default
        var entries: [Entry] = []
        if fm.fileExists(atPath: url.path) {
            let text: String
            do { text = try String(contentsOf: url, encoding: .utf8) } catch { throw .io(error.localizedDescription) }
            entries = try parse(text)
        }
        let key = serverKey(server)
        entries.removeAll { serverKey($0.server) == key }
        entries.append(Entry(server: key, token: token))
        let dir = url.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let tmp = dir.appendingPathComponent(".agent-tokens.\(UUID().uuidString).tmp")
            guard fm.createFile(atPath: tmp.path, contents: Data(render(entries).utf8),
                                attributes: [.posixPermissions: 0o600]) else {
                throw FileError.io("não foi possível criar o arquivo temporário")
            }
            if rename(tmp.path, url.path) != 0 {
                try? fm.removeItem(at: tmp)
                throw FileError.io(String(cString: strerror(errno)))
            }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch let e as FileError {
            throw e
        } catch {
            throw .io(error.localizedDescription)
        }
    }

    private static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static func unquote(_ s: String) -> String {
        if s.count >= 2, s.hasPrefix("\""), s.hasSuffix("\"") {
            return String(s.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
        }
        if s.count >= 2, s.hasPrefix("'"), s.hasSuffix("'") {
            return String(s.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
        return s
    }
}
