import Foundation
@testable import LumiKit

/// Where the shared `spec/vectors/books-servers` live (same lookup as the
/// other vector suites).
enum BooksServersVectors {
    static func url(_ name: String) -> URL? {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        var dirs = [repo.appendingPathComponent("spec"), repo.deletingLastPathComponent().appendingPathComponent("spec")]
        if let dir = ProcessInfo.processInfo.environment["LUMI_SPEC_DIR"] {
            dirs.insert(URL(fileURLWithPath: dir), at: 0)
        }
        for d in dirs {
            let u = d.appendingPathComponent("vectors/books-servers/" + name)
            if FileManager.default.fileExists(atPath: u.path) { return u }
        }
        return nil
    }

    static func json(_ name: String) -> [String: Any]? {
        guard let u = url(name), let data = try? Data(contentsOf: u) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

func makeTempDir(_ tag: String = "link") -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-\(tag)-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

func writeFile(_ root: URL, _ rel: String, _ data: Data) {
    let u = root.appendingPathComponent(rel)
    try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? data.write(to: u)
}

func writeFile(_ root: URL, _ rel: String, _ text: String) { writeFile(root, rel, Data(text.utf8)) }

/// In-memory stand-in for the server's import route and the attachment
/// routes: created/exists/conflict statuses, `on_conflict` policies,
/// per-key idempotency and dry runs.
actor FakeImportServer: LinkAPI {
    struct Note: Equatable { var id: String; var path: String; var raw: String }

    var notes: [String: Note] = [:]   // by id
    var keys: [String: String] = [:]  // key -> note id
    var files: [String: String] = [:] // path -> sha256
    var batches: [[String]] = []
    var calls: [String] = []
    var vaultName = ""
    var maxMB = 25
    /// Answer of this (1-based, non-dry) batch is lost after applying it.
    var loseBatch = 0
    var realBatches = 0
    /// Statuses to fail the next imports with.
    var failures: [LinkAPIError] = []
    var requests: [LinkImportRequest] = []

    func seed(path: String, raw: String) {
        let id = Self.idOf(path: path, raw: raw)
        notes[id] = Note(id: id, path: path, raw: raw)
    }

    func setLose(_ n: Int) { loseBatch = n }
    func setFailures(_ f: [LinkAPIError]) { failures = f }
    func setMaxMB(_ n: Int) { maxMB = n }

    static func idOf(path: String, raw: String) -> String {
        LinkScan.noteID(path: path, content: raw)
    }

    func importBatch(vaultID: String, _ request: LinkImportRequest) async throws(LinkAPIError) -> LinkImportResponse {
        calls.append("import" + (request.dryRun ? "?dry" : ""))
        requests.append(request)
        if !failures.isEmpty { throw failures.removeFirst() }
        var results: [LinkImportResult] = []
        var landed: [String] = []
        for n in request.notes {
            let id = Self.idOf(path: n.path, raw: n.content)
            if !request.dryRun, let prior = keys[n.key], notes[prior] != nil {
                results.append(LinkImportResult(key: n.key, noteID: prior, path: n.path, status: "exists", epoch: "ep-\(prior)"))
                continue
            }
            if let hit = notes[id] {
                if hit.raw == n.content && hit.path == n.path {
                    results.append(LinkImportResult(key: n.key, noteID: id, path: n.path, status: "exists", epoch: "ep-\(id)"))
                } else {
                    switch request.onConflict {
                    case "skip":
                        results.append(LinkImportResult(key: n.key, status: "conflict", conflict: LinkConflict(kind: "id", otherNoteID: id, otherPath: hit.path)))
                    case "overwrite":
                        if !request.dryRun { notes[id] = Note(id: id, path: hit.path, raw: n.content); keys[n.key] = id; landed.append(n.path) }
                        results.append(LinkImportResult(key: n.key, noteID: id, path: hit.path, status: "updated", epoch: "ep-\(id)", resolution: "overwrite"))
                    default:
                        let copy = n.path.replacingOccurrences(of: ".md", with: " (importado).md")
                        let cid = id + "-2"
                        if !request.dryRun { notes[cid] = Note(id: cid, path: copy, raw: n.content); keys[n.key] = cid; landed.append(copy) }
                        results.append(LinkImportResult(key: n.key, noteID: cid, path: copy, status: "created", epoch: "ep-\(cid)", resolution: "keep_both"))
                    }
                }
                continue
            }
            if !request.dryRun { notes[id] = Note(id: id, path: n.path, raw: n.content); keys[n.key] = id; landed.append(n.path) }
            results.append(LinkImportResult(key: n.key, noteID: id, path: n.path, status: "created", epoch: request.dryRun ? nil : "ep-\(id)"))
        }
        if !request.dryRun {
            batches.append(landed)
            realBatches += 1
            if loseBatch == realBatches { throw .network("connection reset") }
        }
        return LinkImportResponse(dryRun: request.dryRun, vaultHead: 1, results: results)
    }

    func createVault(name: String) async throws(LinkAPIError) -> LinkRemoteVault {
        calls.append("createVault")
        vaultName = name
        return LinkRemoteVault(id: "8c5a1d9f-2e3b-4c4d-9e5f-6a7b8c9d0e1f", name: name)
    }

    func listFiles(vaultID: String) async throws(LinkAPIError) -> [LinkRemoteFile] {
        calls.append("listFiles")
        return files.map { LinkRemoteFile(path: $0.key, sha256: $0.value) }
    }

    func uploadFile(vaultID: String, path: String, data: Data, createOnly: Bool) async throws(LinkAPIError) {
        calls.append("upload")
        if createOnly, files[path] != nil { throw .fileExists }
        files[path] = LinkScan.sha256Hex(data)
    }

    func maxFileMB() async -> Int {
        calls.append("info")
        return maxMB
    }

    var settingsPatches: [String] = []
    var settingsFailure: LinkAPIError?
    func setSettingsFailure(_ e: LinkAPIError?) { settingsFailure = e }

    func patchSettings(vaultID: String, body: Data) async throws(LinkAPIError) {
        calls.append("settings")
        if let e = settingsFailure { throw e }
        settingsPatches.append(String(decoding: body, as: UTF8.self))
    }

    var noteCount: Int { notes.count }
    var batchSizes: [Int] { batches.map(\.count).filter { $0 > 0 } }
    var callLog: [String] { calls }
    var sentRequests: [LinkImportRequest] { requests }
}
