import SwiftUI
import AppKit
import CoreAudio
import AudioToolbox
import IOKit
import IOKit.ps

/// Pause whatever is playing: the system "now playing" app (YouTube in a browser, Podcasts…)
/// via the private MediaRemote framework, plus Spotify/Music explicitly via AppleScript.
func pauseAllMedia() {
    if let h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW),
       let sym = dlsym(h, "MRMediaRemoteSendCommand") {
        typealias Send = @convention(c) (UInt32, CFDictionary?) -> Bool
        _ = unsafeBitCast(sym, to: Send.self)(1, nil)   // 1 = kMRPause (pause, never toggles)
    }
    for (bundle, name) in [("com.spotify.client", "Spotify"), ("com.apple.Music", "Music")]
    where !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty {
        NSAppleScript(source: "tell application \"\(name)\" to pause")?.executeAndReturnError(nil)
    }
}

// MARK: - Data

struct Usage: Decodable {
    struct Window: Decodable { let utilization: Double; let resets_at: String? }
    let five_hour: Window?
    let seven_day: Window?
}

func sh(_ path: String, _ args: [String]) -> Data {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: path); p.arguments = args
    p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
    try? p.run()
    let d = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    return d
}

// Formatters are expensive to build (thread-safe, so shared); parseDate runs per log line and on every render.
private let isoFrac: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
private let isoPlain = ISO8601DateFormatter()
func parseDate(_ s: String?) -> Date? {
    guard let s else { return nil }
    return isoFrac.date(from: s) ?? isoPlain.date(from: s)
}

// Undocumented endpoint Claude Code itself uses for /usage. May break without notice.
struct PR: Decodable, Identifiable {
    struct Repo: Decodable { let name: String }
    struct Commits: Decodable {
        struct Node: Decodable {
            struct Commit: Decodable { struct Rollup: Decodable { let state: String }; let statusCheckRollup: Rollup? }
            let commit: Commit
        }
        let nodes: [Node]
    }
    let number: Int, title: String, url: String, repository: Repo
    var commits: Commits? = nil
    var additions: Int? = nil, deletions: Int? = nil
    var id: String { url }
    /// SUCCESS, FAILURE, ERROR, PENDING, EXPECTED, or nil when the repo has no checks
    var ci: String? { commits?.nodes.first?.commit.statusCheckRollup?.state }
    var failing: Bool { ci == "FAILURE" || ci == "ERROR" }
}

let ghPath = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first(where: FileManager.default.isExecutableFile)

/// Approve with the gh login. True only if gh exited cleanly.
func approvePR(_ url: String) -> Bool {
    guard let gh = ghPath else { return false }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: gh); p.arguments = ["pr", "review", url, "--approve"]
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return false }
    p.waitUntilExit()
    return p.terminationStatus == 0
}

/// Opens Terminal with Claude Code running the ponytail review on this PR.
/// A .command file opens in Terminal with no Automation permission and the user's own shell/PATH.
func reviewWithPonytail(_ pr: PR) {
    let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Nook/review")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let q = { (s: String) in "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    let prompt = "/ponytail:ponytail-review \(pr.url) (get the diff with: gh pr diff \(pr.url))"
    let file = dir.appendingPathComponent("review-\(pr.repository.name)-\(pr.number).command")
    try? "#!/bin/zsh\ncd \(q(dir.path))\nexec claude \(q(prompt))\n".write(to: file, atomically: true, encoding: .utf8)
    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    NSWorkspace.shared.open(file)
}

/// Open PRs + CI state of their last commit, via the GitHub CLI's existing login.
/// Empty if gh is missing or logged out.
func fetchPRs(_ filter: String) -> [PR] {
    struct Response: Decodable { struct D: Decodable { struct S: Decodable { let nodes: [PR] }; let search: S }; let data: D }
    guard let gh = ghPath else { return [] }
    let query = "query($q:String!){search(query:$q,type:ISSUE,first:30){nodes{... on PullRequest{number title url additions deletions repository{name} commits(last:1){nodes{commit{statusCheckRollup{state}}}}}}}}"
    let out = sh(gh, ["api", "graphql", "-f", "q=is:pr is:open archived:false \(filter)", "-f", "query=\(query)"])
    return (try? JSONDecoder().decode(Response.self, from: out))?.data.search.nodes ?? []
}

func fetchLimits() -> Usage? {
    let raw = sh("/usr/bin/security", ["find-generic-password", "-s", "Claude Code-credentials", "-w"])
    guard let j = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
          let token = (j["claudeAiOauth"] as? [String: Any])?["accessToken"] as? String else { return nil }
    var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
    let sem = DispatchSemaphore(value: 0)
    var out: Usage?
    URLSession.shared.dataTask(with: req) { d, resp, _ in
        // Only a real 200 with data counts: an error body (e.g. 429) also decodes, as an empty Usage.
        if (resp as? HTTPURLResponse)?.statusCode == 200, let d,
           let u = try? JSONDecoder().decode(Usage.self, from: d), u.five_hour != nil {
            out = u
            UserDefaults.standard.set(d, forKey: "limits")   // survives relaunches
        }
        sem.signal()
    }.resume()
    sem.wait()
    return out
}

/// Serial queue for all background work, so scans never overlap and the cache below needs no lock.
let work = DispatchQueue(label: "nook.work", qos: .utility)

let home = FileManager.default.homeDirectoryForCurrentUser
let tokenSources = [("Claude", ".claude/projects"), ("Codex", ".codex/sessions"), ("Gemini", ".gemini/tmp")]
    .map { ($0.0, home.appendingPathComponent($0.1)) }

struct TokenEntry { let id: String?, ts: Date, n: Int, model: String?, tool: String }
struct TokenStats: Equatable { var today = 0, month = 0, top = "–", byTool: [String: Int] = [:] }

/// What a session log has told us so far. Logs are append-only, so each look reads only the new tail.
struct LogState {
    var offset: UInt64 = 0
    var entries: [TokenEntry] = []
    var cwd: String?            // Codex writes it in its first line
    var open = Set<String>()    // tool calls the agent asked for that haven't run yet: approval pending, or still running
}
private var logs: [URL: LogState] = [:]   // only touched on `work`

/// Lines worth parsing, per agent: a cheap byte search before the JSON parse.
private let logMarks: [String: [Data]] = [
    "Claude": ["\"usage\""],
    "Codex": ["session_meta", "token_usage_record", "call_id", "task_started", "task_complete", "turn_aborted"],
    "Gemini": ["\"id\""],
].mapValues { $0.map { Data($0.utf8) } }
private let claudeKeys = ["input_tokens", "output_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"]

/// One log line: token usage and whether a tool call is waiting. Each agent logs differently.
func parseLog(_ tool: String, _ line: Data, into s: inout LogState) {
    guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
    let ts = parseDate(o["timestamp"] as? String)
    switch tool {
    case "Claude":
        guard let msg = o["message"] as? [String: Any], let u = msg["usage"] as? [String: Any], let ts else { return }
        s.entries.append(.init(id: msg["id"] as? String, ts: ts, n: claudeKeys.reduce(0) { $0 + ((u[$1] as? Int) ?? 0) },
                               model: (msg["model"] as? String).flatMap { $0.hasPrefix("<") ? nil : $0 }, tool: tool))
    case "Codex":   // ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl. Tool calls are logged before approval, outputs after.
        let p = o["payload"] as? [String: Any] ?? [:]
        switch (o["type"] as? String ?? "", p["type"] as? String ?? "") {
        case ("session_meta", _): s.cwd = p["cwd"] as? String
        case ("token_usage_record", _):   // one per response; token_count events repeat, so they're not summed
            if let u = p["usage"] as? [String: Any], let n = u["total_tokens"] as? Int, let ts {
                s.entries.append(.init(id: p["response_id"] as? String, ts: ts, n: n, model: p["model"] as? String, tool: tool))
            }
        case ("response_item", "function_call"), ("response_item", "custom_tool_call"), ("response_item", "local_shell_call"):
            if let id = p["call_id"] as? String { s.open.insert(id) }
        case ("response_item", let t) where t.hasSuffix("_output"): if let id = p["call_id"] as? String { s.open.remove(id) }
        case ("event_msg", "task_started"), ("event_msg", "task_complete"), ("event_msg", "turn_aborted"): s.open = []
        default: break
        }
    case "Gemini":   // ~/.gemini/tmp/<project>/chats/session-*.jsonl. A message is re-appended whole on every update.
        guard let id = o["id"] as? String, let type = o["type"] as? String else { return }
        if type == "gemini", let t = o["tokens"] as? [String: Any], let n = t["total"] as? Int, let ts {
            s.entries.append(.init(id: id, ts: ts, n: n, model: o["model"] as? String, tool: tool))
        }
        // tool calls are written as "scheduled" before approval, then rewritten as success / error / cancelled
        s.open = (o["toolCalls"] as? [[String: Any]] ?? []).contains { $0["status"] as? String == "scheduled" } ? [id] : []
    default: break
    }
}

/// Reads what's new in a log (complete lines only; a half-written one is read next time).
@discardableResult func tail(_ url: URL, _ tool: String, size: UInt64) -> LogState {
    var s = logs[url] ?? LogState()
    if size < s.offset { s = LogState() }   // truncated/rewritten: start over
    if size > s.offset, let h = try? FileHandle(forReadingFrom: url) {
        try? h.seek(toOffset: s.offset)
        let data = (try? h.readToEnd()) ?? Data(); try? h.close()
        if let nl = data.lastIndex(of: 10) {
            s.offset += UInt64(nl - data.startIndex + 1)
            let marks = logMarks[tool] ?? []
            for line in data[..<nl].split(separator: 10) where marks.contains(where: { line.range(of: $0) != nil }) {
                parseLog(tool, Data(line), into: &s)
            }
        }
    }
    logs[url] = s
    return s
}

func fileInfo(_ url: URL) -> (mod: Date, size: UInt64)? {
    guard let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
          let mod = v.contentModificationDate, let size = v.fileSize else { return nil }
    return (mod, UInt64(size))
}

let openCodeDB = home.appendingPathComponent(".local/share/opencode/opencode.db")
/// OpenCode keeps its sessions in SQLite: read-only queries through the system sqlite3.
func openCodeQuery(_ sql: String) -> [[String: Any]] {
    guard FileManager.default.fileExists(atPath: openCodeDB.path) else { return [] }
    let out = sh("/usr/bin/sqlite3", ["-json", "file:\(openCodeDB.path)?mode=ro", sql])
    return (try? JSONSerialization.jsonObject(with: out) as? [[String: Any]]) ?? []
}

/// Tokens over 30 days from every agent that logs them locally: Claude Code, Codex, Gemini CLI and OpenCode.
/// ponytail: Codex rollouts older than 7 days are zstd-compressed (.jsonl.zst) and skipped, so its 30-day total is really ~7 days.
func scanTokens() -> TokenStats {
    let cutoff = Date().addingTimeInterval(-30 * 86400), dayStart = Calendar.current.startOfDay(for: Date())
    var live = Set<URL>(), all: [TokenEntry] = []
    for (tool, root) in tokenSources {
        for case let url as URL in FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) ?? .init()
        where url.pathExtension == "jsonl" && (tool != "Gemini" || url.path.contains("/chats/")) {
            guard let f = fileInfo(url), f.mod > cutoff else { continue }
            live.insert(url)
            all += tail(url, tool, size: f.size).entries
        }
    }
    logs = logs.filter { live.contains($0.key) }   // forget deleted / >30d files
    let ms = Int(cutoff.timeIntervalSince1970 * 1000)
    for r in openCodeQuery("select id, time_created t, json_extract(data,'$.tokens.total') n, json_extract(data,'$.modelID') model from message where time_created > \(ms) and json_extract(data,'$.role') = 'assistant'") {
        guard let n = r["n"] as? Int, let t = r["t"] as? Double else { continue }
        all.append(.init(id: r["id"] as? String, ts: Date(timeIntervalSince1970: t / 1000), n: n, model: r["model"] as? String, tool: "OpenCode"))
    }

    // the same message can be logged more than once (streaming, Gemini rewrites): the last copy wins
    var byID: [String: TokenEntry] = [:], st = TokenStats(), byModel: [String: Int] = [:]
    for e in all where e.ts > cutoff {
        if let id = e.id { byID[e.tool + id] = e } else { count(e) }
    }
    byID.values.forEach(count)
    func count(_ e: TokenEntry) {
        st.month += e.n; st.byTool[e.tool, default: 0] += e.n
        if let m = e.model { byModel[m, default: 0] += e.n }
        if e.ts >= dayStart { st.today += e.n }
    }
    st.top = byModel.max { $0.value < $1.value }?.key ?? "–"
    return st
}

// MARK: - Waiting on you (agents other than Claude Code, which reports it itself)

/// Whether the agent's current turn has a tool call that hasn't run: read from its own session log.
/// Only asked while the agent is quiet, so an open call means a permission prompt (or a tool that is silently waiting).
func turnOpen(_ tool: String, cwd: String?) -> Bool {
    guard let cwd else { return false }
    switch tool {
    case "Codex":   // rollouts are filed by start date: today's and yesterday's folders, plus any already seen
        let root = tokenSources[1].1, f = DateFormatter(); f.dateFormat = "yyyy/MM/dd"
        let dirs = [Date(), Date(timeIntervalSinceNow: -86400)].map { root.appendingPathComponent(f.string(from: $0)) }
        let files = Set(dirs.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
            .filter { $0.pathExtension == "jsonl" } + logs.keys.filter { $0.path.hasPrefix(root.path) })
        return newestLog(files, tool) { $0.cwd == cwd }.map { !$0.open.isEmpty } ?? false
    case "Gemini":   // ~/.gemini/projects.json maps a project folder to its folder under ~/.gemini/tmp
        guard let d = try? Data(contentsOf: home.appendingPathComponent(".gemini/projects.json")),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let projects = j["projects"] as? [String: String],
              let slug = projects.filter({ cwd == $0.key || cwd.hasPrefix($0.key + "/") }).max(by: { $0.key.count < $1.key.count })?.value
        else { return false }
        let chats = tokenSources[2].1.appendingPathComponent(slug).appendingPathComponent("chats")
        let files = ((try? FileManager.default.contentsOfDirectory(at: chats, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "jsonl" }
        return newestLog(files, tool) { _ in true }.map { !$0.open.isEmpty } ?? false
    case "OpenCode": return openCodeOpen(cwd)
    default: return false
    }
}

func newestLog(_ files: some Sequence<URL>, _ tool: String, where ok: (LogState) -> Bool) -> LogState? {
    files.compactMap { u in fileInfo(u).flatMap { f in Optional((f.mod, tail(u, tool, size: f.size))) } }
        .filter { ok($0.1) }.max { $0.0 < $1.0 }?.1
}

/// OpenCode: an assistant message with no completion time is a turn still going. Re-queried only when the database changes.
private var openCodeTurns: (mod: Date, open: [String: Bool]) = (.distantPast, [:])
func openCodeOpen(_ cwd: String) -> Bool {
    let mod = [openCodeDB.path, openCodeDB.path + "-wal"].compactMap { fileInfo(URL(fileURLWithPath: $0))?.mod }.max() ?? .distantPast
    if mod != openCodeTurns.mod {
        let since = Int(Date().addingTimeInterval(-86400).timeIntervalSince1970 * 1000)
        let rows = openCodeQuery("select s.directory d, json_extract(m.data,'$.time.completed') is null o, max(m.time_created) from message m join session s on s.id = m.session_id where m.time_created > \(since) and json_extract(m.data,'$.role') = 'assistant' group by s.directory")
        openCodeTurns = (mod, Dictionary(rows.compactMap { r in (r["d"] as? String).map { ($0, (r["o"] as? Int) == 1) } }, uniquingKeysWith: { $1 }))
    }
    return openCodeTurns.open[cwd] ?? false
}

/// Any agent with a hook can say it's waiting: the hook runs `mkdir -p ~/.nook/waiting && touch ~/.nook/waiting/$PPID`.
/// $PPID is the agent (or a process under it). The mark is cleared once the agent works again.
let waitMarks = home.appendingPathComponent(".nook/waiting")

func parentPID(_ pid: pid_t) -> pid_t? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
    return pid_t(info.pbi_ppid)
}

func childPIDs(_ pid: pid_t) -> [pid_t] {
    var buf = [pid_t](repeating: 0, count: 128)
    let n = proc_listchildpids(pid, &buf, Int32(buf.count * MemoryLayout<pid_t>.size))
    return Array(buf.prefix(max(0, Int(n))))
}

// MARK: - Music (Spotify / Music via AppleScript: MediaRemote reads are blocked for third-party apps since macOS 15.4)

struct Track: Equatable {
    var app: String, playing: Bool, title: String, artist: String, duration: Double, position: Double, artURL: String
}

let players = [("com.spotify.client", "Spotify"), ("com.apple.Music", "Music")]
/// All AppleScript runs here: NSAppleScript must not be used concurrently.
let mediaQueue = DispatchQueue(label: "nook.media", qos: .userInitiated)
private var compiled: [String: NSAppleScript] = [:]   // poll scripts, compiled once (only touched on mediaQueue)

func runScript(_ src: String, cache: Bool = false) -> NSAppleEventDescriptor? {
    guard let s = compiled[src] ?? NSAppleScript(source: src) else { return nil }
    if cache { compiled[src] = s }
    var err: NSDictionary?
    let r = s.executeAndReturnError(&err)
    return err == nil ? r : nil
}

/// A list, not a joined string: numbers coerced to text use the locale's decimal comma.
func readTrack(_ app: String) -> Track? {
    let spotify = app == "Spotify"
    let d = runScript("""
    tell application "\(app)"
      if player state is stopped then return {}
      set t to current track
      return {player state is playing, name of t, artist of t, \(spotify ? "(duration of t) / 1000" : "duration of t"), player position, \(spotify ? "artwork url of t" : "\"\"")}
    end tell
    """, cache: true)
    guard let d, d.numberOfItems == 6 else { return nil }
    let s = { (i: Int) in d.atIndex(i)?.stringValue ?? "" }
    return Track(app: app, playing: d.atIndex(1)?.booleanValue ?? false, title: s(2), artist: s(3),
                 duration: d.atIndex(4)?.doubleValue ?? 0, position: d.atIndex(5)?.doubleValue ?? 0, artURL: s(6))
}

func artwork(_ t: Track) -> NSImage? {
    if t.app == "Spotify" {   // ponytail: synchronous fetch on mediaQueue, once per track change
        return URL(string: t.artURL).flatMap { try? Data(contentsOf: $0) }.flatMap(NSImage.init(data:))
    }
    return runScript("tell application \"Music\" to get data of artwork 1 of current track").flatMap { NSImage(data: $0.data) }
}

/// An image shrunk to n×n pixels (RGBA, row by row from the top).
func pixels(_ img: NSImage, _ n: Int) -> [UInt8]? {
    guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
    var px = [UInt8](repeating: 0, count: n * n * 4)
    guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.interpolationQuality = .medium
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
    return px
}

/// The artwork as an n×n grid of dot colours.
func artGrid(_ img: NSImage, _ n: Int) -> [Color] {
    guard let px = pixels(img, n) else { return [] }
    return (0..<(n * n)).map { Color(red: Double(px[$0 * 4]) / 255, green: Double(px[$0 * 4 + 1]) / 255, blue: Double(px[$0 * 4 + 2]) / 255) }
}

/// Accent for the music dots: the most vivid colour in the artwork, lifted so it reads on black.
/// (The average colour of most covers is a muddy dark brown: invisible dots.)
func accentColor(_ img: NSImage) -> Color {
    let n = 12
    guard let px = pixels(img, n) else { return .white }
    var best: (score: CGFloat, h: CGFloat, s: CGFloat, b: CGFloat) = (-1, 0, 0, 0)
    for i in 0..<(n * n) {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        NSColor(deviceRed: CGFloat(px[i * 4]) / 255, green: CGFloat(px[i * 4 + 1]) / 255, blue: CGFloat(px[i * 4 + 2]) / 255, alpha: 1)
            .getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        if s * b > best.score { best = (s * b, h, s, b) }
    }
    guard best.s > 0.18 else { return .white }   // black-and-white cover: white dots
    return Color(hue: Double(best.h), saturation: Double(max(best.s, 0.55)), brightness: Double(max(best.b, 0.9)))
}

// MARK: - Audio output (CoreAudio)

struct Output: Identifiable, Equatable { let id: AudioDeviceID, name: String }
let sysAudio = AudioObjectID(kAudioObjectSystemObject)

func pa(_ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}
func caGet<T>(_ obj: AudioObjectID, _ addr: AudioObjectPropertyAddress, _ initial: T) -> T? {
    var a = addr, v = initial, size = UInt32(MemoryLayout<T>.size)
    return AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &v) == noErr ? v : nil
}

func audioOutputs() -> [Output] {
    var a = pa(kAudioHardwarePropertyDevices), size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(sysAudio, &a, 0, nil, &size) == noErr else { return [] }
    var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(sysAudio, &a, 0, nil, &size, &ids) == noErr else { return [] }
    return ids.compactMap { id in
        var s = pa(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput), n: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &s, 0, nil, &n) == noErr, n > 0,   // has output streams
              let name = caGet(id, pa(kAudioObjectPropertyName), nil as Unmanaged<CFString>?) ?? nil else { return nil }
        return Output(id: id, name: name.takeRetainedValue() as String)
    }
}
func defaultOutput() -> AudioDeviceID { caGet(sysAudio, pa(kAudioHardwarePropertyDefaultOutputDevice), AudioDeviceID(0)) ?? 0 }
func setDefaultOutput(_ id: AudioDeviceID) {
    var a = pa(kAudioHardwarePropertyDefaultOutputDevice), v = id
    AudioObjectSetPropertyData(sysAudio, &a, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &v)
}
// The same "main volume" the menu bar slider moves (synthesized when a device has only per-channel volume).
private let volAddr = pa(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput)
func getVolume(_ d: AudioDeviceID) -> Float? { caGet(d, volAddr, Float32(0)) }
func setVolume(_ d: AudioDeviceID, _ v: Float) {
    var a = volAddr, v = Float32(v)
    AudioObjectSetPropertyData(d, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
}

// MARK: - System stats

struct SysStats: Equatable {
    var cpu = 0.0, gpu: Double?, memUsed: Int64 = 0, battery: Int?, plugged = false
    var diskFree: Int64 = 0, diskTotal: Int64 = 0, down = 0.0, up = 0.0
    static let memTotal = Int64(ProcessInfo.processInfo.physicalMemory)
}

private let host = mach_host_self()

func cpuTicks() -> (busy: UInt64, total: UInt64) {
    var info = host_cpu_load_info()
    var n = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
    _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &n) } }
    let t = info.cpu_ticks   // user, system, idle, nice
    let busy = UInt64(t.0) + UInt64(t.1) + UInt64(t.3)
    return (busy, busy + UInt64(t.2))
}

/// Same "Memory Used" as Activity Monitor: app memory + wired + compressed.
func memoryUsed() -> Int64 {
    var s = vm_statistics64()
    var n = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
    _ = withUnsafeMutablePointer(to: &s) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics64(host, HOST_VM_INFO64, $0, &n) } }
    let pages = Int64(s.internal_page_count) - Int64(s.purgeable_count) + Int64(s.wire_count) + Int64(s.compressor_page_count)
    return max(0, pages) * Int64(vm_kernel_page_size)
}

/// Apple Silicon and most Intel GPUs publish their load in the IORegistry; no root needed.
func gpuUtilization() -> Double? {
    var it = io_iterator_t()
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS else { return nil }
    defer { IOObjectRelease(it) }
    var best: Double?
    while case let s = IOIteratorNext(it), s != 0 {
        defer { IOObjectRelease(s) }
        if let p = IORegistryEntryCreateCFProperty(s, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
           let u = p["Device Utilization %"] as? Int { best = max(best ?? 0, Double(u) / 100) }
    }
    return best
}

func battery() -> (Int, Bool)? {
    let blob = IOPSCopyPowerSourcesInfo().takeRetainedValue()
    for ps in IOPSCopyPowerSourcesList(blob).takeRetainedValue() as [CFTypeRef] {
        guard let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
              let cap = d[kIOPSCurrentCapacityKey] as? Int else { continue }
        return (cap, d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
    }
    return nil
}

/// Bytes in/out on Wi-Fi + Ethernet (en*), so VPN tunnels aren't counted twice.
/// ponytail: if_data counters are 32-bit and wrap at 4 GB; a wrapped sample is just skipped.
func netBytes() -> (rx: UInt64, tx: UInt64) {
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0, let first = head else { return (0, 0) }
    defer { freeifaddrs(head) }
    var rx: UInt64 = 0, tx: UInt64 = 0
    for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
        guard p.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), String(cString: p.pointee.ifa_name).hasPrefix("en"),
              let d = p.pointee.ifa_data?.assumingMemoryBound(to: if_data.self) else { continue }
        rx += UInt64(d.pointee.ifi_ibytes); tx += UInt64(d.pointee.ifi_obytes)
    }
    return (rx, tx)
}

let downloadsDir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]

func recentDownloads(_ n: Int) -> [URL] {
    let keys: Set<URLResourceKey> = [.addedToDirectoryDateKey, .creationDateKey]
    let items = (try? FileManager.default.contentsOfDirectory(at: downloadsDir, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)) ?? []
    let added = { (u: URL) in (try? u.resourceValues(forKeys: keys)).flatMap { $0.addedToDirectoryDate ?? $0.creationDate } ?? .distantPast }
    return items.map { ($0, added($0)) }.sorted { $0.1 > $1.1 }.prefix(n).map(\.0)
}

/// One detent of the ruler: a tap on Force Touch trackpads plus a quiet tick.
private let tick: NSSound? = { let s = NSSound(named: "Tink"); s?.volume = 0.15; return s }()
func rulerFeedback() {
    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    tick?.stop(); tick?.play()
}

// MARK: - Agents

/// Claude Code keeps one record per running session in ~/.claude/sessions/<pid>.json, with a live status.
/// ponytail: undocumented file; if it changes shape, agents just read 0.
struct AgentSession: Decodable, Identifiable, Equatable {
    enum State: Int { case waiting, working, idle }   // sort order: what needs you first
    let pid: Int32
    var cwd: String?, name: String?, status: String?, waitingFor: String?, statusUpdatedAt: Double?
    var tool: String?   // nil = Claude Code (its records don't say)
    var id: Int32 { pid }
    var state: State { status == "waiting" ? .waiting : status == "busy" || status == "shell" ? .working : .idle }
    var title: String { cwd.map { URL(fileURLWithPath: $0).lastPathComponent } ?? name ?? "Claude" }
    var since: Date? { statusUpdatedAt.map { Date(timeIntervalSince1970: $0 / 1000) } }
    var color: Color { agentColors[tool ?? "Claude"] ?? .white }
    var mode: DotGrid.Mode { state == .working ? .thinking : state == .waiting ? .waiting : .idle }
}

func readSessions() -> [AgentSession] {
    let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/sessions")
    return ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
        .filter { $0.pathExtension == "json" }
        .compactMap { (try? Data(contentsOf: $0)).flatMap { try? JSONDecoder().decode(AgentSession.self, from: $0) } }
        .filter { kill($0.pid, 0) == 0 }   // records of crashed sessions stay behind: keep only live processes
}

/// Other coding agents, matched by process. Name = what the process is called; script = for agents that run
/// inside node/python/bun, a piece of the script path that only that agent has. Exact matches only:
/// a loose search for "copilot" also matches Microsoft Teams.
let otherAgents: [(tool: String, names: Set<String>, script: [String])] = [
    ("Codex", ["codex"], ["@openai/codex", "/bin/codex"]),
    ("Gemini", ["gemini"], ["@google/gemini-cli", "/bin/gemini"]),
    ("Copilot", ["copilot"], ["@github/copilot", "/bin/copilot"]),
    ("Cursor", ["cursor-agent"], ["cursor-agent"]),
    ("OpenCode", ["opencode"], ["opencode-ai", "/bin/opencode"]),
    ("Aider", ["aider"], ["/bin/aider"]),
]
/// Each AI's dot colour.
let agentColors: [String: Color] = [
    "Claude": Color(red: 0.85, green: 0.47, blue: 0.34),   // orange
    "Codex": .white,
    "Gemini": Color(red: 0.32, green: 0.56, blue: 1),
    "Copilot": Color(red: 0.68, green: 0.48, blue: 1),
    "Cursor": Color(red: 0.36, green: 0.86, blue: 0.86),
    "OpenCode": Color(red: 0.98, green: 0.82, blue: 0.3),
    "Aider": Color(red: 0.42, green: 0.86, blue: 0.47),
]
private let interpreters: Set<String> = ["node", "bun", "python", "python3", "Python"]

func procName(_ pid: pid_t) -> String {
    var buf = [CChar](repeating: 0, count: 64)
    proc_name(pid, &buf, UInt32(buf.count))
    return String(cString: buf)
}

/// argv of a process, space-joined (KERN_PROCARGS2: argc, exec path, then the arguments).
func procArgs(_ pid: pid_t) -> String {
    var mib = [CTL_KERN, KERN_PROCARGS2, pid], size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return "" }
    var buf = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0 else { return "" }
    return String(decoding: buf[4..<min(size, 4096)].map { $0 == 0 ? 32 : $0 }, as: UTF8.self)   // argv comes first; skip the environment
}

func procCwd(_ pid: pid_t) -> String? {
    var info = proc_vnodepathinfo()
    let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
    return withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
}

/// CPU time used so far, in seconds (task times are mach ticks on Apple Silicon).
func procCPU(_ pid: pid_t) -> Double? {
    var info = proc_taskinfo()
    let size = Int32(MemoryLayout<proc_taskinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { return nil }
    var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb)
    return Double(info.pti_total_user + info.pti_total_system) * Double(tb.numer) / Double(tb.denom) / 1e9
}

private var lastCPU: [pid_t: (cpu: Double, at: Date)] = [:]   // only touched on `work`
/// pid → (process name, matched agent). A process's name and argv don't change, so each one is checked once;
/// after that a scan is a pid list and a lookup (re-checking argv of every node process cost ~4% CPU).
private var known: [pid_t: (name: String, tool: String?)] = [:]

/// Working = the agent, or a command it started, used more than 1% CPU since the last look: streaming, running tools,
/// drawing its spinner. Needs you = quiet, with a tool call its log says hasn't run yet (Codex, Gemini, OpenCode),
/// or a hook said so (any agent, see `waitMarks`).
/// ponytail: CPU heuristic; a tool that waits silently (e.g. on the network) also reads as "needs you".
func scanOtherAgents() -> [AgentSession] {
    let n = proc_listallpids(nil, 0)
    guard n > 0 else { return [] }
    var pids = [pid_t](repeating: 0, count: Int(n) + 64)
    let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
    let now = Date()
    var found: [AgentSession] = [], seen: [pid_t: (Double, Date)] = [:], stillKnown: [pid_t: (name: String, tool: String?)] = [:]
    for pid in pids.prefix(max(0, count)) where pid > 0 {
        let name = procName(pid)
        let tool: String?
        if let k = known[pid], k.name == name { tool = k.tool } else {   // new pid, or a reused one
            tool = matchAgent(name: name, args: interpreters.contains(name) ? procArgs(pid) : "")
        }
        stillKnown[pid] = (name, tool)
        guard let tool, procCPU(pid) != nil else { continue }
        /// More than 1% CPU since the last look (nothing to compare with the first time a process is seen).
        func used(_ p: pid_t) -> Bool {
            guard let cpu = procCPU(p) else { return false }
            seen[p] = (cpu, now)
            return lastCPU[p].map { (cpu - $0.cpu) / max(0.5, now.timeIntervalSince($0.at)) > 0.01 } ?? false
        }
        let busy = [used(pid)] + childPIDs(pid).map(used)   // no short-circuit: every child's CPU is recorded
        let cwd = procCwd(pid)
        found.append(AgentSession(pid: pid, cwd: cwd, status: busy.contains(true) ? "busy" : turnOpen(tool, cwd: cwd) ? "waiting" : "idle", tool: tool))
    }
    lastCPU = seen; known = stillKnown
    // hook marks: the mark's pid is the agent or runs under it
    for url in (try? FileManager.default.contentsOfDirectory(at: waitMarks, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
        guard let mark = pid_t(url.lastPathComponent), let at = fileInfo(url)?.mod else { continue }
        var p: pid_t? = mark, hops = 0
        while let q = p, q > 1, hops < 6, !found.contains(where: { $0.pid == q }) { p = parentPID(q); hops += 1 }
        guard let i = found.firstIndex(where: { $0.pid == p }) else { try? FileManager.default.removeItem(at: url); continue }   // agent gone
        // working again, well after the mark (it may still draw its prompt right after the hook): the wait is over
        if found[i].status == "busy" && now.timeIntervalSince(at) > 6 { try? FileManager.default.removeItem(at: url) }
        else { found[i].status = "waiting" }
    }
    return found
}

/// Which whitelisted agent a process is: by its name, or, for node/python, by the script in its argv.
func matchAgent(name: String, args: String) -> String? {
    otherAgents.first { $0.names.contains(name) || (!args.isEmpty && $0.script.contains(where: args.contains)) }?.tool
}

func sortAgents(_ a: [AgentSession]) -> [AgentSession] {
    a.sorted { ($0.state.rawValue, -($0.statusUpdatedAt ?? 0)) < ($1.state.rawValue, -($1.statusUpdatedAt ?? 0)) }
}

/// "anthropic/claude-sonnet-4.6" → "sonnet-4.6": the provider and the "claude-" prefix don't fit the card.
func modelName(_ m: String) -> String {
    String(m.split(separator: "/").last ?? "–").replacingOccurrences(of: "claude-", with: "")
}

// MARK: - Model

enum Tab: String, CaseIterable {
    case agents, github, focus, music, system, files
    var icon: String { ["sparkle", "arrow.triangle.pull", "timer", "music.note", "cpu", "arrow.down.circle"][Self.allCases.firstIndex(of: self)!] }
    var title: String { ["Agents", "Pull Requests", "Focus", "Now Playing", "System", "Downloads"][Self.allCases.firstIndex(of: self)!] }
}
enum FocusMode: String, CaseIterable { case timer = "Timer", pomodoro = "Pomodoro", stopwatch = "Stopwatch" }

final class SystemSamples: ObservableObject {
    typealias History = (cpu: [Double], gpu: [Double], mem: [Double], down: [Double])
    @Published var stats = SysStats()
    @Published var hist: History = ([], [], [], [])
}

/// Per-second signal for the clock views (see `Model.pomo`).
final class Tick: ObservableObject {}

/// Re-renders only its content when the clock ticks.
struct Ticking<Content: View>: View {
    @ObservedObject var tick: Tick
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
}

final class Model: ObservableObject {
    @Published var sessions: [AgentSession] = []
    var agents: Int { sessions.count }
    var working: Int { sessions.filter { $0.state == .working }.count }
    var waiting: Int { sessions.filter { $0.state == .waiting }.count }
    var idle: Int { agents - working - waiting }
    /// The square, shared out between the running agents (interleaved), each in its AI's colour and state.
    func agentDots(_ n: Int) -> [DotGrid.Cell] {
        guard !sessions.isEmpty else { return Array(repeating: .init(color: Tone.fg, mode: .off), count: n * n) }
        return (0..<(n * n)).map { sessions[$0 % sessions.count] }.map { .init(color: $0.color, mode: $0.mode) }
    }
    @Published var limits: Usage? = UserDefaults.standard.data(forKey: "limits").flatMap { try? JSONDecoder().decode(Usage.self, from: $0) }
    var lastLimitsFetch = Date.distantPast
    @Published var tokens = TokenStats()
    @Published var toReview: [PR] = []
    @Published var mine: [PR] = []   // authored by me or assigned to me
    @Published var expanded = false { didSet { if expanded != oldValue { refreshVisible() } } }
    @Published var tab = Tab(rawValue: UserDefaults.standard.string(forKey: "tab") ?? "") ?? .agents {
        didSet { UserDefaults.standard.set(tab.rawValue, forKey: "tab"); refreshVisible() }
    }

    // Focus: one countdown shared by Timer and Pomodoro (`cycle`), plus a stopwatch.
    @Published var focusMinutes = UserDefaults.standard.object(forKey: "focusMinutes") as? Int ?? 25 {
        didSet { UserDefaults.standard.set(focusMinutes, forKey: "focusMinutes") }
    }
    @Published var focusMode = FocusMode.timer
    @Published var minutes = 25                // the ruler
    /// The countdown ticks every second. It doesn't publish on the model (that re-rendered and re-laid-out the whole
    /// panel each second); only the views that show the time listen to `clockTick`.
    var pomo = 25 * 60 { didSet { clockTick.objectWillChange.send() } }
    let clockTick = Tick()
    @Published var length = 25 * 60
    @Published var running = false
    @Published var cycle = false               // countdown belongs to Pomodoro
    @Published var onBreak = false
    @Published var round = 0                   // focus sessions finished in this cycle
    @Published var swStart: Date?
    var swBase: TimeInterval = 0
    @Published var done = false { didSet { if !done { alarm?.stop() } } }
    var alarm: NSSound?
    var onDone: (() -> Void)?

    @Published var track: Track?
    @Published var artDots: [Color] = []   // the artwork, resampled to a grid of dots
    @Published var accent = Color.white
    private var artKey = ""
    @Published var outputs: [Output] = []
    @Published var output: AudioDeviceID = 0
    @Published var volume: Float?

    /// System stats live in their own object: only the System tab watches them, so a sample (and its rolling digits)
    /// redraws that tab, not the whole panel (publishing them here cost 13–23% CPU while the tab was open).
    let system = SystemSamples()
    var sys: SysStats { get { system.stats } set { system.stats = newValue } }
    /// Last samples (oldest first, 0…1 except `down` in bytes/s) for the dot graphs. Only filled while System is open.
    var hist: SystemSamples.History { get { system.hist } set { system.hist = newValue } }
    static let histLen = 24
    private var prevCPU: (busy: UInt64, total: UInt64)?
    private var prevNet: (rx: UInt64, tx: UInt64, at: Date)?
    @Published var downloads: [URL] = []
    private var ticks = 0

    func start() {
        refresh(); pollAgents()
        // Tolerance lets macOS batch these wakeups with others: the biggest idle-energy lever for a background app.
        for (s, f) in [(60.0, refresh), (3, pollAgents), (1, tick)] {
            Timer.scheduledTimer(withTimeInterval: s, repeats: true) { _ in f() }.tolerance = s * 0.2
        }
    }

    func pollAgents() {
        work.async {
            let s = sortAgents(readSessions() + scanOtherAgents())
            DispatchQueue.main.async { if self.sessions != s { self.sessions = s } }   // every publish re-renders the whole view
        }
    }

    var lastPRFetch = Date.distantPast
    func refresh() {
        // limits rate-limit (429) and PRs cost 3 gh processes + network: both at most every 5 min
        let askLimits = Date().timeIntervalSince(lastLimitsFetch) > 300
        if askLimits { lastLimitsFetch = Date() }
        let askPRs = Date().timeIntervalSince(lastPRFetch) > 300
        if askPRs { lastPRFetch = Date() }
        work.async {
            let limits = askLimits ? fetchLimits() : nil
            let tokens = scanTokens()
            var prs: ([PR], [PR])?
            if askPRs {
                var seen = Set<String>()
                prs = (fetchPRs("review-requested:@me"),
                       (fetchPRs("author:@me") + fetchPRs("assignee:@me")).filter { seen.insert($0.url).inserted }
                           .sorted { $0.failing && !$1.failing })   // red builds first, so they make the top 3
            }
            DispatchQueue.main.async {
                if self.tokens != tokens { self.tokens = tokens }
                if let prs { self.toReview = prs.0; self.mine = prs.1 }
                if let limits { self.limits = limits } // keep last good value on errors
            }
        }
    }

    /// Only the open tab is polled; collapsed, only "is music playing" is checked, every 5 s.
    func tick() {
        ticks += 1
        if running { pomo -= 1; if pomo <= 0 { finish() } }
        if swStart != nil { clockTick.objectWillChange.send() }
        switch expanded ? tab : nil {
        case .system?: if ticks % 3 == 0 { sampleSystem() }   // every 3 s: each sample's digit roll costs CPU while it plays
        case .music?:   // each AppleScript poll costs ~100 ms of CPU: ask every 5 s and move the progress dots locally between
            if ticks % 5 == 0 { pollMedia() } else if let t = track, t.playing { track?.position = min(t.duration, t.position + 1) }
            if ticks % 3 == 0 { readAudio() }
        case .files?: if ticks % 5 == 0 { loadDownloads() }
        default: if ticks % 5 == 0 { pollMedia() }
        }
    }

    func refreshVisible() {
        guard expanded else { return }
        switch tab {
        case .system:   // a second sample shortly after gives a real CPU/network delta
            sampleSystem(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.sampleSystem() }
        case .music: pollMedia(); readAudio()
        case .files: loadDownloads()
        default: break
        }
    }

    // MARK: focus

    func finish() {
        running = false
        if cycle && onBreak {   // break over: a soft ping and back to focus, no popup
            NSSound(named: "Tink")?.play()
            onBreak = false; length = focusMinutes * 60; pomo = length
            return
        }
        pauseAllMedia()
        alarm = NSSound(named: "Glass"); alarm?.loops = true; alarm?.play()
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in self?.alarm?.stop() } // don't ring forever if away
        if cycle { round += 1; onBreak = true; length = (round % 4 == 0 ? 15 : 5) * 60 }
        pomo = length; done = true
        onDone?()
    }

    /// Whether the countdown on screen is the one in the current mode.
    var owns: Bool { (focusMode == .pomodoro) == cycle }

    func primary() {
        switch focusMode {
        case .stopwatch:
            if let s = swStart { swBase += Date().timeIntervalSince(s); swStart = nil } else { swStart = Date() }
        case .pomodoro where !cycle:
            cycle = true; onBreak = false; round = 0; length = focusMinutes * 60; pomo = length; running = true
        case .timer where cycle:
            cycle = false; length = minutes * 60; pomo = length; running = true
        default:
            running.toggle()
        }
        done = false
    }

    func startBench() { focusMode = .timer; setMinutes(25); running = true }

    func reset() {
        if focusMode == .stopwatch { swStart = nil; swBase = 0; return }
        running = false
        if cycle { onBreak = false; round = 0; length = focusMinutes * 60 }
        pomo = length
    }

    func setMinutes(_ v: Int) {
        if v != minutes { rulerFeedback() }
        minutes = v; cycle = false; running = false; length = v * 60; pomo = length
    }

    /// Pomodoro ruler: a new focus length restarts the current focus session, never a break.
    func setFocusMinutes(_ v: Int) {
        if v != focusMinutes { rulerFeedback() }
        focusMinutes = v
        if cycle && !onBreak { running = false; length = v * 60; pomo = length }
    }

    func approve(_ pr: PR, done: @escaping (Bool) -> Void) {
        work.async {
            let ok = approvePR(pr.url)
            DispatchQueue.main.async {
                if ok { withAnimation(.smooth(duration: 0.3)) { self.toReview.removeAll { $0.url == pr.url } } }
                done(ok)
            }
        }
    }

    func swElapsed(_ now: Date = Date()) -> TimeInterval { swBase + (swStart.map { now.timeIntervalSince($0) } ?? 0) }
    var timerActive: Bool { running || pomo < length }
    var progress: Double { Double(pomo) / Double(length) }
    var pomoText: String { clock(Double(pomo)) }

    // MARK: music

    func pollMedia() {
        let open = players.filter { !NSRunningApplication.runningApplications(withBundleIdentifier: $0.0).isEmpty }.map(\.1)
        guard !open.isEmpty else { if track != nil { track = nil; loadArt(nil) }; return }   // never launches a player
        mediaQueue.async {
            let all = open.compactMap(readTrack)
            let t = all.first(where: \.playing) ?? all.first
            DispatchQueue.main.async { if self.track != t { self.track = t }; self.loadArt(t) }
        }
    }

    func loadArt(_ t: Track?) {
        let key = t.map { "\($0.app)|\($0.title)|\($0.artist)" } ?? ""
        guard key != artKey else { return }
        artKey = key
        guard let t else { artDots = []; return }
        mediaQueue.async {
            let img = artwork(t), c = img.map(accentColor) ?? .white, dots = img.map { artGrid($0, Self.artSide) } ?? []
            DispatchQueue.main.async {
                guard self.artKey == key else { return }
                withAnimation(.smooth(duration: 0.4)) { self.artDots = dots; self.accent = c }
            }
        }
    }

    static let artSide = 20

    func control(_ cmd: String) {
        guard let app = track?.app else { return }
        if cmd == "playpause" { track?.playing.toggle() }   // feels instant; the next poll confirms
        mediaQueue.async {
            _ = runScript("tell application \"\(app)\" to \(cmd)")
            DispatchQueue.main.async { self.pollMedia() }
        }
    }
    func seek(_ seconds: Double) { track?.position = seconds; control("set player position to \(seconds)") }

    func readAudio() {
        let o = audioOutputs(), d = defaultOutput(), v = getVolume(d)
        if outputs != o { outputs = o }
        if output != d { output = d }
        if volume != v { volume = v }
    }
    func setVol(_ v: Double) { volume = Float(v); setVolume(output, Float(v)) }
    func setOutput(_ id: AudioDeviceID) { setDefaultOutput(id); readAudio() }

    // MARK: system

    func sampleSystem() {
        var s = SysStats()
        let c = cpuTicks(), p = prevCPU ?? (0, 0)
        if c.total > p.total { s.cpu = Double(c.busy - p.busy) / Double(c.total - p.total) }
        prevCPU = c
        s.gpu = gpuUtilization()
        s.memUsed = memoryUsed()
        if let b = battery() { s.battery = b.0; s.plugged = b.1 }
        if let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]) {
            s.diskFree = v.volumeAvailableCapacityForImportantUsage ?? 0
            s.diskTotal = Int64(v.volumeTotalCapacity ?? 0)
        }
        let n = netBytes(), now = Date()
        if let q = prevNet, n.rx >= q.rx, n.tx >= q.tx, case let dt = now.timeIntervalSince(q.at), dt > 0.2 {
            s.down = Double(n.rx - q.rx) / dt; s.up = Double(n.tx - q.tx) / dt
        } else { s.down = sys.down; s.up = sys.up }
        prevNet = (n.rx, n.tx, now)
        var h = hist
        let push = { (a: inout [Double], v: Double) in a.append(v); if a.count > Self.histLen { a.removeFirst() } }
        push(&h.cpu, s.cpu); push(&h.gpu, s.gpu ?? 0); push(&h.mem, Double(s.memUsed) / Double(SysStats.memTotal)); push(&h.down, s.down)
        system.hist = h   // graphs step without animation
        withAnimation(.smooth(duration: 0.25)) { system.stats = s }   // digits roll (blurred) as they change
    }

    func loadDownloads() {
        let d = recentDownloads(11)
        if downloads != d { downloads = d }
    }
}

func short(_ n: Int) -> String {
    let d = Double(n)
    return d >= 1e9 ? String(format: "%.1fB", d / 1e9) : d >= 1e6 ? String(format: "%.1fM", d / 1e6)
         : d >= 1e3 ? String(format: "%.0fK", d / 1e3) : "\(n)"
}
func clock(_ seconds: Double) -> String {
    let s = max(0, Int(seconds))
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}
func ago(_ d: Date) -> String {
    let m = max(0, Int(-d.timeIntervalSinceNow / 60))
    return m < 60 ? "\(m)m" : m < 1440 ? "\(m / 60)h" : "\(m / 1440)d"
}
func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
func pct(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }

// MARK: - UI  (black, white type, hierarchy by size/opacity; one accent per tab: amber for focus, the artwork's colour for music)

enum Tone {
    static let fg = Color.white
    static let dim = Color.white.opacity(0.55)
    static let faint = Color.white.opacity(0.14)
    static let card = Color.white.opacity(0.07)
    static let amber = Color(red: 1, green: 0.64, blue: 0.22)
    static let mint = Color(red: 0.45, green: 0.87, blue: 0.72)   // breaks
    static let claude = Color(red: 0.85, green: 0.47, blue: 0.34)
}

/// Quiet, native-feeling hover: rows get a soft highlight, dim icons light up, solid controls lift slightly.
struct Press: ButtonStyle {
    enum Kind { case plain, dim, row }
    var kind = Kind.plain
    func makeBody(configuration c: Configuration) -> some View { Hoverable(c: c, kind: kind) }

    struct Hoverable: View {
        let c: Configuration, kind: Kind
        @State private var hover = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        var body: some View {
            Group {
                if kind == .dim { c.label.foregroundStyle(hover ? Tone.fg : Tone.dim) } else { c.label }
            }
            .contentShape(Rectangle())
            .background {
                if kind == .row {
                    RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(hover ? 0.08 : 0)).padding(.horizontal, -6)
                }
            }
            .scaleEffect(c.isPressed ? 0.96 : kind == .plain && hover && !reduceMotion ? 1.04 : 1)
            .opacity(c.isPressed ? 0.5 : 1)
            .animation(.easeOut(duration: 0.15), value: c.isPressed)
            .onHover { h in withAnimation(.easeOut(duration: h ? 0.15 : 0.1)) { hover = h } }   // exit faster than enter
        }
    }
}

/// The dot design system: every mark in Nook is built from the same dot.
enum Dot {
    static let compact: CGFloat = 3.5, compactGap: CGFloat = 2   // every 3×3 square in the closed notch
    static let off = 0.18                                        // an unlit dot stays visible, like an LED matrix
    static func shape(_ r: CGRect) -> Path { Path(roundedRect: r, cornerRadius: r.width * 0.3) }
}

/// A line of dots split between the AIs, by each one's share of the 30-day tokens, in its colour.
struct ShareDots: View {
    let share: [String: Int]
    var body: some View {
        let total = Double(max(1, share.values.reduce(0, +)))
        let parts = share.sorted { $0.value > $1.value }
        return Canvas { ctx, size in   // as many dots as fit, each AI getting its share of them (at least one)
            let d = Dot.compact, gap: CGFloat = 2, n = Int((size.width + gap) / (d + gap))
            var colors = parts.flatMap { Array(repeating: agentColors[$0.key] ?? .white, count: max(1, Int((Double($0.value) / total * Double(n)).rounded()))) }
            colors = Array((colors + Array(repeating: colors.last ?? .white, count: n)).prefix(n))
            for (i, c) in colors.enumerated() { ctx.fill(Dot.shape(CGRect(x: CGFloat(i) * (d + gap), y: 0, width: d, height: d)), with: .color(c)) }
        }
        .frame(height: Dot.compact)
        .help(parts.map { "\($0.key) \(short($0.value))" }.joined(separator: " · "))
        .accessibilityElement().accessibilityLabel(parts.map { "\($0.key) \(short($0.value)) tokens" }.joined(separator: ", "))
    }
}

/// Numbers drawn in a 5×7 dot-matrix font (timer, pomodoro, stopwatch).
struct DotText: View {
    static let glyphs: [Character: [String]] = [
        "0": ["01110", "10001", "10001", "10001", "10001", "10001", "01110"],
        "1": ["00100", "01100", "00100", "00100", "00100", "00100", "01110"],
        "2": ["01110", "10001", "00001", "00010", "00100", "01000", "11111"],
        "3": ["11111", "00010", "00100", "00010", "00001", "10001", "01110"],
        "4": ["00010", "00110", "01010", "10010", "11111", "00010", "00010"],
        "5": ["11111", "10000", "11110", "00001", "00001", "10001", "01110"],
        "6": ["00110", "01000", "10000", "11110", "10001", "10001", "01110"],
        "7": ["11111", "00001", "00010", "00100", "01000", "01000", "01000"],
        "8": ["01110", "10001", "10001", "01110", "10001", "10001", "01110"],
        "9": ["01110", "10001", "10001", "01111", "00001", "00010", "01100"],
        ":": ["0", "0", "1", "0", "1", "0", "0"],
        ".": ["0", "0", "0", "0", "0", "0", "1"],
    ]
    let text: String
    var color: Color
    var dot: CGFloat = 5, gap: CGFloat = 1.6
    var cols: Int { text.reduce(0) { $0 + (Self.glyphs[$1]?[0].count ?? 2) } + max(0, text.count - 1) }
    var body: some View {
        let p = dot + gap
        Canvas { g, _ in
            var x: CGFloat = 0
            for ch in text {
                let rows = Self.glyphs[ch] ?? Array(repeating: "00", count: 7)
                for (r, row) in rows.enumerated() {
                    for (c, bit) in row.enumerated() {
                        g.fill(Dot.shape(CGRect(x: x + CGFloat(c) * p, y: CGFloat(r) * p, width: dot, height: dot)),
                               with: .color(color.opacity(bit == "1" ? 1 : 0.045)))   // unlit cells barely there
                    }
                }
                x += CGFloat(rows[0].count + 1) * p
            }
        }
        .frame(width: CGFloat(cols) * p - gap, height: 7 * p - gap)
        .accessibilityElement().accessibilityLabel(text)
    }
}

struct Card<Content: View>: View {
    var title = "", icon = "", trailing = ""
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !title.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: icon).frame(width: 14)
                    Text(title)
                    Spacer(minLength: 4)
                    Text(trailing).lineLimit(1)
                }
                .font(.system(size: 11, weight: .medium)).foregroundStyle(Tone.dim)
            }
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Tone.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// The "thinking" mark: a square of Claude-orange dots that twinkle while an agent works,
/// glow steady when one needs you, and sit dim when all are idle.
struct DotGrid: View {
    enum Mode: Hashable { case thinking, waiting, idle, off }
    struct Cell: Hashable { var color: Color, mode: Mode }
    let cells: [Cell]   // n×n, row by row
    var n = 3, dot = Dot.compact, gap = Dot.compactGap
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Every dot the same: one agent, a placeholder.
    init(mode: Mode, color: Color = Tone.claude, n: Int = 3, dot: CGFloat = Dot.compact, gap: CGFloat = Dot.compactGap) {
        self.init(cells: Array(repeating: Cell(color: mode == .off ? Tone.fg : color, mode: mode), count: n * n), n: n, dot: dot, gap: gap)
    }
    init(cells: [Cell], n: Int = 3, dot: CGFloat = Dot.compact, gap: CGFloat = Dot.compactGap) {
        self.cells = cells; self.n = n; self.dot = dot; self.gap = gap
    }

    /// Opacity of a still dot. Thinking, frozen, is a fixed mid-twinkle pattern.
    static func alpha(_ m: Mode, _ i: Int) -> Double {
        switch m {
        case .thinking: [0.3, 1, 0.55][(i * 7) % 3]
        case .waiting: 1
        case .idle: 0.4
        case .off: Dot.off
        }
    }

    var body: some View {
        Group {
            if cells.contains(where: { $0.mode == .thinking }) && !reduceMotion && !snapshotting {
                Twinkle(cells: cells, n: n, dot: dot, gap: gap).id(cells)   // new layers only when the agents change
            } else {
                Canvas { g, _ in
                    for (i, cell) in cells.enumerated() {
                        g.fill(Path(roundedRect: CGRect(x: CGFloat(i % n) * (dot + gap), y: CGFloat(i / n) * (dot + gap), width: dot, height: dot),
                                    cornerRadius: dot * 0.3),
                               with: .color(cell.color.opacity(Self.alpha(cell.mode, i))))
                    }
                }
            }
        }
        .frame(width: CGFloat(n) * dot + CGFloat(n - 1) * gap, height: CGFloat(n) * dot + CGFloat(n - 1) * gap)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The twinkle runs as Core Animation layers: the window server animates them, so Nook itself stays
/// asleep while agents think (a SwiftUI timeline here re-rendered the app ~15×/s, 15–30% CPU).
struct Twinkle: NSViewRepresentable {
    let cells: [DotGrid.Cell], n: Int, dot: CGFloat, gap: CGFloat
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        v.wantsLayer = true
        let start = CACurrentMediaTime()
        for (i, cell) in cells.enumerated() {
            let (r, c) = (i / n, i % n)
            let l = CALayer()
            l.frame = CGRect(x: CGFloat(c) * (dot + gap), y: CGFloat(n - 1 - r) * (dot + gap), width: dot, height: dot)   // AppKit y grows up
            l.cornerRadius = dot * 0.3
            l.backgroundColor = NSColor(cell.color).cgColor
            l.opacity = Float(cell.mode == .thinking ? 0.18 : DotGrid.alpha(cell.mode, i))
            if cell.mode == .thinking {
                let a = CAKeyframeAnimation(keyPath: "opacity")   // flash, fade, rest
                a.values = [0.18, 1, 0.18, 0.18]
                a.keyTimes = [0, 0.18, 0.5, 1]
                a.duration = 1.9
                a.repeatCount = .infinity
                a.beginTime = start + Double((r * 7 + c * 13) % 10) * 0.19   // fixed per-dot offset, so they twinkle out of step
                l.add(a, forKey: "twinkle")
            }
            v.layer?.addSublayer(l)
        }
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
}

/// Level (1…rows) of an equalizer column at step k: a fixed pattern, different per column, so it never visibly repeats in sync.
func eqLevel(col c: Int, step k: Int, rows: Int) -> Int {
    let pattern = [3, 1, 2, 3, 2, 1, 3, 2, 1, 2]   // out of 3
    return max(1, Int((Double(pattern[(k * 3 + c * 5) % pattern.count]) / 3 * Double(rows)).rounded()))
}

/// "Music is playing": columns of dots that jump like a VU meter, in the artwork's colour.
/// Core Animation, so the window server animates it while Nook sleeps (an animated SF Symbol here cost ~15% CPU).
struct DotEqualizer: View {
    let color: Color
    var cols = 3, rows = 3
    var dot = Dot.compact, gap = Dot.compactGap
    var playing = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Group {
            if playing && !reduceMotion && !snapshotting { Live(color: color, cols: cols, rows: rows, dot: dot, gap: gap) }
            else {
                Canvas { g, size in   // frozen first step; dim when paused
                    for c in 0..<cols {
                        for r in 0..<rows {
                            let lit = playing && r < eqLevel(col: c, step: 0, rows: rows)
                            g.fill(Path(roundedRect: CGRect(x: CGFloat(c) * (dot + gap), y: size.height - CGFloat(r + 1) * dot - CGFloat(r) * gap,
                                                            width: dot, height: dot), cornerRadius: dot * 0.3),
                                   with: .color(color.opacity(lit ? 1 : Dot.off)))
                        }
                    }
                }
            }
        }
        .frame(width: CGFloat(cols) * dot + CGFloat(cols - 1) * gap, height: CGFloat(rows) * dot + CGFloat(rows - 1) * gap)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    struct Live: NSViewRepresentable {
        let color: Color, cols: Int, rows: Int, dot: CGFloat, gap: CGFloat
        func makeNSView(context: Context) -> NSView {
            let v = NSView()
            v.wantsLayer = true
            let steps = 10
            for c in 0..<cols {
                for r in 0..<rows {   // AppKit's y grows upward: row 0 is the bottom one
                    let l = CALayer()
                    l.frame = CGRect(x: CGFloat(c) * (dot + gap), y: CGFloat(r) * (dot + gap), width: dot, height: dot)
                    l.cornerRadius = dot * 0.3
                    let a = CAKeyframeAnimation(keyPath: "opacity")
                    a.calculationMode = .discrete   // dots snap on and off, like a dot-matrix meter
                    a.values = (0..<steps).map { r < eqLevel(col: c, step: $0, rows: rows) ? 1 : Dot.off }
                    a.duration = Double(steps) * (0.13 + Double(c % 3) * 0.02)
                    a.repeatCount = .infinity
                    l.add(a, forKey: "eq")
                    v.layer?.addSublayer(l)
                }
            }
            return v
        }
        func updateNSView(_ v: NSView, context: Context) {
            v.layer?.sublayers?.forEach { $0.backgroundColor = NSColor(color).cgColor }
        }
    }
}

/// A row of dots as a progress bar or slider (music position, volume).
struct DotBar: View {
    var value: Double
    var tint = Tone.fg
    var dot: CGFloat = 4
    var onSet: ((Double) -> Void)?
    var onEnd: ((Double) -> Void)?
    var body: some View {
        let interactive = onSet != nil || onEnd != nil
        GeometryReader { g in
            let at = { (x: CGFloat) in min(1, max(0, Double(x / max(1, g.size.width)))) }
            Canvas { ctx, size in
                let gap: CGFloat = 2.5
                let n = max(1, Int((size.width + gap) / (dot + gap)))
                let step = (size.width - dot) / CGFloat(max(1, n - 1))   // spread to fill the width exactly
                for i in 0..<n {
                    let lit = (Double(i) + 0.5) / Double(n) <= value
                    ctx.fill(Path(roundedRect: CGRect(x: CGFloat(i) * step, y: (size.height - dot) / 2, width: dot, height: dot), cornerRadius: dot * 0.3),
                             with: .color(tint.opacity(lit ? 1 : Dot.off)))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { onSet?(at($0.location.x)) }.onEnded { onEnd?(at($0.location.x)) })
            .allowsHitTesting(interactive)
        }
        .frame(height: dot + (interactive ? 12 : 0))
    }
}

/// Dot-matrix graph in the style of the agents mark: one column per value (0…1), lit from the bottom.
/// History reads right to left, newest brightest; fewer values than columns leaves the left side dark.
struct DotGraph: View {
    let values: [Double]
    var cols = Model.histLen, rows = 4
    var fade = true   // history: older columns dimmer. Levels: even
    var body: some View {
        Canvas { g, size in
            let gap: CGFloat = 2
            let d = min((size.width - gap * CGFloat(cols - 1)) / CGFloat(cols), (size.height - gap * CGFloat(rows - 1)) / CGFloat(rows))
            let x0 = size.width - (CGFloat(cols) * d + CGFloat(cols - 1) * gap)
            let pad = cols - values.count
            for c in 0..<cols {
                let v = c >= pad ? min(1, max(0, values[c - pad])) : 0
                let lit = c < pad ? 0 : v > 0.01 ? max(1, Int((v * Double(rows)).rounded())) : 0
                for r in 0..<rows {
                    let rect = CGRect(x: x0 + CGFloat(c) * (d + gap), y: size.height - CGFloat(r + 1) * d - CGFloat(r) * gap, width: d, height: d)
                    g.fill(Path(roundedRect: rect, cornerRadius: d * 0.3),
                           with: .color(Tone.fg.opacity(r < lit ? (fade ? 0.35 + 0.65 * Double(c + 1) / Double(cols) : 0.9) : Dot.off * 0.6)))
                }
            }
        }
        .frame(height: 25)
        .accessibilityHidden(true)
    }
}

/// A level (battery, disk) as the same dots: columns fill left to right.
func dotLevel(_ v: Double) -> [Double] { (0..<Model.histLen).map { Double($0) < v * Double(Model.histLen) ? 1 : 0 } }

/// ImageRenderer can't draw AppKit views; snapshots use the static dots.
var snapshotting = false

/// Icon + number, for the compact notch.
func count(_ icon: String, _ n: Int, _ color: Color) -> some View {
    HStack(spacing: 3) { Image(systemName: icon).font(.system(size: 9, weight: .bold)); Text("\(n)").monospacedDigit() }
        .foregroundStyle(color)
}

struct Meter: View {
    let title: String, w: Usage.Window?
    var left: Double { max(0, 100 - (w?.utilization ?? 100)) }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                if let r = parseDate(w?.resets_at) {
                    (Text(Image(systemName: "arrow.clockwise")) + Text(" \(r, style: .relative)"))
                        .foregroundStyle(Tone.dim).lineLimit(1).accessibilityLabel(Text("resets in \(r, style: .relative)"))
                }
                Spacer()
                Text(w == nil ? "–" : "\(Int(left))%").monospacedDigit()
            }
            DotBar(value: left / 100)
        }
        .accessibilityElement(children: .combine)
    }
}

struct Stat: View {
    let label: String, value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.system(size: 10, weight: .medium)).foregroundStyle(Tone.dim)
            Text(value).font(.system(size: 15, weight: .semibold).monospacedDigit()).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// CI of a PR's last commit. Monochrome: failure is the only full-white mark, so it's the one that catches the eye.
struct CIBadge: View {
    let state: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Group {
            switch state {
            case "SUCCESS": Image(systemName: "checkmark").foregroundStyle(Tone.dim)
            case "FAILURE", "ERROR": Image(systemName: "xmark").foregroundStyle(Tone.fg).fontWeight(.bold)
            case "PENDING", "EXPECTED":
                Image(systemName: "circle.dotted").foregroundStyle(Tone.dim)
                    .symbolEffect(.rotate, options: .repeat(.periodic(delay: 4)), isActive: !reduceMotion)
            default: Color.clear
            }
        }
        .font(.system(size: 10))
        .frame(width: 12)
        .help(state.map { "CI: \($0.lowercased())" } ?? "No CI")
        .accessibilityLabel(state.map { "CI \($0.lowercased())" } ?? "No CI")
    }
}

func open(_ s: String) { if let u = URL(string: s) { NSWorkspace.shared.open(u) } }

/// A PR as a card: repo, title, size, CI. To-review cards add Review (ponytail in Claude Code) and Approve.
struct PRCard: View {
    enum Approval { case idle, confirm, sending, failed }
    let pr: PR, m: Model, review: Bool
    @State private var hover = false
    @State private var approval = Approval.idle

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(pr.repository.name).lineLimit(1)
                Text("#\(pr.number)").monospacedDigit()
                Spacer(minLength: 4)
                CIBadge(state: pr.ci)
            }
            .font(.system(size: 11, weight: .medium)).foregroundStyle(Tone.dim)
            Text(pr.title).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                if let a = pr.additions, let d = pr.deletions {
                    Text("+\(short(a)) −\(short(d))").monospacedDigit().foregroundStyle(Tone.dim)
                        .accessibilityLabel("\(a) lines added, \(d) removed")
                }
                Spacer(minLength: 0)
                if review {
                    Button { reviewWithPonytail(pr) } label: { pill(Label("Review", systemImage: "sparkle"), solid: false) }
                        .buttonStyle(Press()).help("Review with ponytail in Claude Code")
                    approveButton
                }
            }
            .font(.system(size: 11, weight: .semibold))
        }
        .padding(12)
        .frame(height: 104)
        .background(Color.white.opacity(hover ? 0.11 : 0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {   // a red build is the one card with an outline
            if pr.failing { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Tone.fg.opacity(0.5)) }
        }
        .contentShape(Rectangle())
        .onTapGesture { open(pr.url) }
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
        .help(pr.title)
    }

    func pill(_ content: some View, solid: Bool) -> some View {
        content.padding(.horizontal, 9).padding(.vertical, 5)
            .foregroundStyle(solid ? .black : Tone.fg)
            .background(solid ? Tone.fg : Color.white.opacity(0.12), in: Capsule())
    }

    /// Two clicks: ✓ arms it for 3 s, "Approve?" sends it.
    var approveButton: some View {
        Button {
            switch approval {
            case .idle, .failed:
                approval = .confirm
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if approval == .confirm { approval = .idle } }
            case .confirm:
                approval = .sending
                m.approve(pr) { ok in approval = ok ? .idle : .failed }
            case .sending: break
            }
        } label: {
            switch approval {
            case .idle: pill(Image(systemName: "checkmark"), solid: false)
            case .confirm: pill(Text("Approve?"), solid: true)
            case .sending: pill(ProgressView().controlSize(.mini), solid: false)
            case .failed: pill(Text("Failed"), solid: false)
            }
        }
        .buttonStyle(Press())
        .help("Approve")
        .accessibilityLabel(approval == .confirm ? "Confirm approve" : "Approve")
    }
}

struct GitHubView: View {
    @ObservedObject var m: Model
    @State private var mine = false
    var body: some View {
        let prs = mine ? m.mine : m.toReview
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 18) {
                Segment(label: "To review · \(m.toReview.count)", on: !mine, tint: Tone.fg) { mine = false }
                Segment(label: "Yours · \(m.mine.count)", on: mine, tint: Tone.fg) { mine = true }
                Spacer()
                Button("All \(Image(systemName: "arrow.up.right"))") { open(mine ? "https://github.com/pulls" : "https://github.com/pulls/review-requested") }
                    .buttonStyle(Press(kind: .dim))
            }
            if prs.isEmpty {
                Text(ghPath == nil ? "Install the GitHub CLI (gh) to see pull requests" : mine ? "No open pull requests" : "All clear, nothing to review")
                    .foregroundStyle(Tone.dim).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let grid = LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: mine ? 3 : 2), spacing: 10) {   // review cards need room for their buttons
                    ForEach(prs) { PRCard(pr: $0, m: m, review: !mine) }
                }
                ViewThatFits(in: .vertical) {   // scroll only past two rows
                    grid.frame(maxHeight: .infinity, alignment: .top)
                    ScrollView { grid }.scrollIndicators(.never)
                }
            }
        }
    }
}

/// Minute ruler: a column of dots per minute (taller every 5); drag across it to set a length.
/// While running, the lit columns drain away. One Canvas, not 60 views.
struct Ruler: View {
    static let span = 60
    let value: Int, enabled: Bool
    var tint = Tone.amber
    let onSet: (Int) -> Void
    var body: some View {
        GeometryReader { g in
            let step = g.size.width / CGFloat(Self.span)
            Canvas { ctx, _ in
                let d = min(step * 0.62, 5), pitch = d + 1.5
                for i in 1...Self.span {
                    let x = step * (CGFloat(i) - 0.5), lit = i <= value
                    if i == 1 || i % 5 == 0 {
                        ctx.draw(Text("\(i)").font(.system(size: 10, weight: .medium).monospacedDigit()).foregroundStyle(tint.opacity(lit ? 1 : 0.3)),
                                 at: CGPoint(x: x, y: 6))
                    }
                    for k in 0..<(i % 5 == 0 ? 5 : 3) {   // bottom-aligned column
                        ctx.fill(Dot.shape(CGRect(x: x - d / 2, y: 52 - CGFloat(k) * pitch - d, width: d, height: d)),
                                 with: .color(tint.opacity(lit ? 1 : Dot.off)))
                    }
                }
                let mx = step * (CGFloat(max(1, value)) - 0.5)   // the marker: one dot under the chosen minute
                ctx.fill(Dot.shape(CGRect(x: mx - d / 2, y: 60, width: d, height: d)), with: .color(tint))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { onSet(min(Self.span, max(1, Int($0.location.x / step) + 1))) })
            .allowsHitTesting(enabled)
        }
        .frame(height: 70)
        .accessibilityElement()
        .accessibilityLabel("Timer length").accessibilityValue("\(value) minutes")
        .accessibilityAdjustableAction { d in onSet(min(Self.span, max(1, value + (d == .increment ? 1 : -1)))) }
    }
}

/// Text tab with an underline, like the Focus modes.
struct Segment: View {
    let label: String, on: Bool
    var tint = Tone.amber
    let action: () -> Void
    var body: some View {
        Button { withAnimation(.smooth(duration: 0.2), action) } label: {
            Text(label).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(on ? Tone.fg : Tone.dim)
                .overlay(alignment: .bottom) {   // a dot marks the selected one
                    Dot.shape(CGRect(x: 0, y: 0, width: 4.5, height: 4.5)).fill(tint).frame(width: 4.5, height: 4.5).offset(y: 9).opacity(on ? 1 : 0)
                }
        }
        .buttonStyle(Press(kind: .row))
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct FocusView: View {
    @ObservedObject var m: Model
    @ObservedObject var tick: Tick   // this tab shows the clock: redraw it, not the whole panel

    var primaryTitle: String {
        if m.focusMode == .stopwatch { return m.swStart != nil ? "Pause" : m.swBase > 0 ? "Resume" : "Start" }
        return m.owns && m.running ? "Pause" : m.owns && m.timerActive ? "Resume" : "Start"
    }
    var canReset: Bool { m.focusMode == .stopwatch ? m.swElapsed() > 0 : m.owns && (m.timerActive || m.round > 0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 18) {
                ForEach(FocusMode.allCases, id: \.self) { mode in
                    Segment(label: mode.rawValue, on: m.focusMode == mode) { m.focusMode = mode }
                }
                Spacer()
                if canReset {
                    Button(action: m.reset) { Image(systemName: "arrow.counterclockwise").frame(width: 30, height: 30) }
                        .buttonStyle(Press(kind: .dim)).accessibilityLabel("Reset").help("Reset")
                }
                Button(action: m.primary) {
                    Text(primaryTitle).font(.system(size: 14, weight: .semibold)).foregroundStyle(Tone.amber)
                        .frame(minWidth: 64).padding(.horizontal, 16).padding(.vertical, 8)
                        .background(Tone.amber.opacity(0.18), in: Capsule())
                }
                .buttonStyle(Press())
            }
            if m.done {
                HStack {
                    Image(systemName: "checkmark")
                    Text(m.cycle ? "Nice work · take \(m.length / 60)" : "Time's up").fontWeight(.semibold)
                    Spacer()
                    Button("Dismiss") { withAnimation(.smooth(duration: 0.25)) { m.done = false } }.buttonStyle(Press())
                }
                .foregroundStyle(.black)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(Tone.fg, in: RoundedRectangle(cornerRadius: 10))
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }
            Group {
                switch m.focusMode {
                case .timer:
                    HStack(spacing: 24) {
                        Ruler(value: !m.cycle && m.timerActive ? (m.pomo + 59) / 60 : m.minutes,
                              enabled: !(m.running && !m.cycle), onSet: m.setMinutes)
                        DotText(text: m.cycle ? clock(Double(m.minutes * 60)) : m.pomoText, color: Tone.amber)
                            .frame(width: 170, alignment: .trailing)
                    }
                case .pomodoro:
                    let resting = m.cycle && m.onBreak
                    HStack(spacing: 24) {
                        Ruler(value: m.cycle && m.timerActive ? (m.pomo + 59) / 60 : m.focusMinutes,
                              enabled: !(m.cycle && (m.running || m.onBreak)), tint: resting ? Tone.mint : Tone.amber,
                              onSet: m.setFocusMinutes)
                        VStack(alignment: .trailing, spacing: 2) {
                            HStack(spacing: 5) {
                                Text(resting ? "Break" : "Focus").font(.system(size: 11, weight: .semibold))
                                HStack(spacing: 2.5) {
                                    ForEach(0..<4, id: \.self) { i in   // rounds done in this set of four
                                        Dot.shape(CGRect(x: 0, y: 0, width: 5, height: 5))
                                            .fill(Tone.amber.opacity(m.round > 0 && i <= (m.round - 1) % 4 ? 1 : Dot.off))
                                            .frame(width: 5, height: 5)
                                    }
                                }
                            }
                            .accessibilityElement().accessibilityLabel("\(resting ? "Break" : "Focus"), \(m.round) sessions done")
                            DotText(text: m.cycle ? m.pomoText : clock(Double(m.focusMinutes * 60)), color: resting ? Tone.mint : Tone.amber)
                        }
                        .foregroundStyle(resting ? Tone.mint : Tone.amber)
                        .frame(width: 170, alignment: .trailing)
                    }
                case .stopwatch:
                    TimelineView(.animation(minimumInterval: 0.1, paused: m.swStart == nil)) { ctx in   // tenths: 10 redraws/s, only while visible and running
                        let e = m.swElapsed(ctx.date)
                        HStack(alignment: .bottom, spacing: 6) {
                            DotText(text: clock(e), color: Tone.amber, dot: 6, gap: 2)
                            DotText(text: ".\(Int(e * 10) % 10)", color: Tone.amber.opacity(0.5), dot: 4, gap: 1.5)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .foregroundStyle(Tone.amber)
            .frame(maxHeight: .infinity)
        }
    }
}

struct MusicView: View {
    @ObservedObject var m: Model
    @State private var scrub: Double?
    @State private var showOutputs = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func activate(_ app: String) {
        guard let id = players.first(where: { $0.1 == app })?.0,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }

    var body: some View {
        if let t = m.track { player(t) } else {
            VStack(spacing: 10) {
                DotEqualizer(color: Tone.fg, cols: 6, rows: 4, dot: 5, gap: 3, playing: false)
                Text("Nothing playing").foregroundStyle(Tone.dim)
                HStack {
                    ForEach(players, id: \.1) { p in
                        if NSWorkspace.shared.urlForApplication(withBundleIdentifier: p.0) != nil {
                            Button("Open \(p.1)") { activate(p.1) }
                                .padding(.horizontal, 12).padding(.vertical, 6).background(Tone.card, in: Capsule())
                                .buttonStyle(Press())
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    func player(_ t: Track) -> some View {
        HStack(spacing: 20) {
            Group {
                if m.artDots.isEmpty { DotGrid(mode: .idle, color: Tone.fg, n: 10, dot: 11, gap: 4.5) }   // no artwork yet
                else {
                    Canvas { g, size in   // the cover, redrawn as dots
                        let n = Model.artSide, pitch = size.width / CGFloat(n), d = pitch * 0.78
                        for (i, c) in m.artDots.enumerated() {
                            g.fill(Dot.shape(CGRect(x: CGFloat(i % n) * pitch, y: CGFloat(i / n) * pitch, width: d, height: d)), with: .color(c))
                        }
                    }
                }
            }
            .frame(width: 150, height: 150)
            .shadow(color: m.accent.opacity(m.artDots.isEmpty ? 0 : 0.5), radius: 26)   // the artwork lights the panel
            .scaleEffect(t.playing || reduceMotion ? 1 : 0.93)                       // paused: it sinks back a little
            .animation(.smooth(duration: 0.35), value: t.playing)
            .onTapGesture { activate(t.app) }
            .help("Open \(t.app)")
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(t.title).font(.system(size: 18, weight: .semibold)).lineLimit(1)
                        Text(t.artist).font(.system(size: 13)).foregroundStyle(Tone.dim).lineLimit(1)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 6) {
                        DotEqualizer(color: m.artDots.isEmpty ? Tone.fg : m.accent, cols: 6, rows: 4, dot: 4, gap: 2.5, playing: t.playing)
                        Text(t.app).font(.system(size: 11, weight: .medium)).foregroundStyle(Tone.dim)
                    }
                }
                VStack(spacing: 2) {
                    let at = scrub ?? (t.duration > 0 ? t.position / t.duration : 0)
                    DotBar(value: at, onSet: { scrub = $0 }, onEnd: { m.seek($0 * t.duration); scrub = nil })
                        .accessibilityLabel("Position")
                    HStack {
                        Text(clock(at * t.duration))
                        Spacer()
                        Text("-" + clock(t.duration * (1 - at)))
                    }
                    .font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(Tone.dim)
                }
                HStack(spacing: 30) {
                    Button { m.control("previous track") } label: { Image(systemName: "backward.fill").font(.system(size: 18)) }
                        .buttonStyle(Press()).accessibilityLabel("Previous")
                    Button { m.control("playpause") } label: {
                        Image(systemName: t.playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 18, weight: .bold)).foregroundStyle(.black)
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 46, height: 46).background(Tone.fg, in: Circle())
                    }
                    .buttonStyle(Press()).accessibilityLabel(t.playing ? "Pause" : "Play")
                    Button { m.control("next track") } label: { Image(systemName: "forward.fill").font(.system(size: 18)) }
                        .buttonStyle(Press()).accessibilityLabel("Next")
                }
                .frame(maxWidth: .infinity)
                HStack(spacing: 10) {
                    Image(systemName: "speaker.wave.2.fill").foregroundStyle(Tone.dim).frame(width: 18)
                    if let v = m.volume { DotBar(value: Double(v), tint: Tone.dim, dot: 3.5, onSet: m.setVol).accessibilityLabel("Volume") }
                    else { Text("Volume set by the device").foregroundStyle(Tone.dim); Spacer() }
                    Button { withAnimation(.smooth(duration: 0.2)) { showOutputs.toggle() } } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "airplayaudio")
                            Text(m.outputs.first { $0.id == m.output }?.name ?? "Output").lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down").font(.system(size: 8))
                        }
                        .frame(maxWidth: 140)
                    }
                    .buttonStyle(Press(kind: .dim)).help("Sound output")
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if showOutputs {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(m.outputs) { o in
                                Button { m.setOutput(o.id); withAnimation(.smooth(duration: 0.2)) { showOutputs = false } } label: {
                                    HStack {
                                        Image(systemName: "checkmark").opacity(o.id == m.output ? 1 : 0).frame(width: 12)
                                        Text(o.name).lineLimit(1)
                                        Spacer()
                                    }
                                    .frame(height: 24)
                                }
                                .buttonStyle(Press(kind: .row))
                            }
                        }
                        .padding(10)
                    }
                    .frame(width: 230).frame(maxHeight: 150).fixedSize(horizontal: false, vertical: true)
                    .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .shadow(color: .black.opacity(0.5), radius: 16)
                    .offset(y: -26)
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottomTrailing)))
                }
            }
        }
    }
}

struct Tile: View {
    let title: String, icon: String, value: String
    var sub = ""
    var graph: [Double]?
    var fade = true
    var body: some View {
        Card(title: title, icon: icon, trailing: sub) {
            Text(value).font(.system(size: 24, weight: .medium).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.6).contentTransition(.numericText())
                .drawingGroup()   // the roll's blur renders on the GPU (on the CPU it cost ~20% while this tab was open)
            Spacer(minLength: 0)
            if let graph { DotGraph(values: graph, fade: fade) }
        }
        .accessibilityElement(children: .combine)
    }
}

struct SystemView: View {
    @ObservedObject var m: SystemSamples
    var body: some View {
        let s = m.stats, h = m.hist
        let rate = { (v: Double) in bytes(Int64(v)) + "/s" }
        let netScale = max(h.down.max() ?? 0, 100_000)   // the graph scales to the busiest recent second, at least 100 KB/s
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Tile(title: "CPU", icon: "cpu", value: pct(s.cpu), graph: h.cpu)
                Tile(title: "GPU", icon: "cube", value: s.gpu.map(pct) ?? "–", graph: s.gpu == nil ? nil : h.gpu)
                Tile(title: "Memory", icon: "memorychip", value: pct(Double(s.memUsed) / Double(SysStats.memTotal)),
                     sub: bytes(s.memUsed), graph: h.mem)
            }
            HStack(spacing: 10) {
                Tile(title: "Battery", icon: s.plugged ? "battery.100percent.bolt" : "battery.75percent",
                     value: s.battery.map { "\($0)%" } ?? "AC", sub: s.plugged ? "Plugged in" : "",
                     graph: s.battery.map { dotLevel(Double($0) / 100) }, fade: false)
                Tile(title: "Disk", icon: "internaldrive", value: bytes(s.diskFree), sub: "free",
                     graph: s.diskTotal > 0 ? dotLevel(1 - Double(s.diskFree) / Double(s.diskTotal)) : nil, fade: false)
                Tile(title: "Network", icon: "network", value: "↓ " + rate(s.down), sub: "↑ " + rate(s.up),
                     graph: h.down.map { $0 / netScale })
            }
        }
    }
}

struct FilesView: View {
    @ObservedObject var m: Model
    func cell(_ url: URL, name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 44, height: 44)
                Text(name).font(.system(size: 10, weight: .medium)).lineLimit(2).truncationMode(.middle)
                    .multilineTextAlignment(.center).frame(height: 26, alignment: .top)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 4)
        }
        .buttonStyle(Press(kind: .row))
    }
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 6), spacing: 10) {
            ForEach(m.downloads, id: \.self) { u in
                cell(u, name: u.lastPathComponent) {   // ⌥-click shows it in Finder
                    if NSEvent.modifierFlags.contains(.option) { NSWorkspace.shared.activateFileViewerSelecting([u]) } else { NSWorkspace.shared.open(u) }
                }
                .onDrag { NSItemProvider(contentsOf: u) ?? NSItemProvider() }
                .help("\(u.lastPathComponent)\nClick to open · ⌥-click to show in Finder · drag to use")
            }
            cell(downloadsDir, name: "All downloads") { NSWorkspace.shared.open(downloadsDir) }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

struct NotchView: View {
    @ObservedObject var m: Model
    let notchHeight: CGFloat
    let onHover: (Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    static let contentHeight: CGFloat = 236

    var agentsText: String {
        m.agents == 0 ? "No agents" : "\(m.working) working, \(m.waiting) need you, \(m.idle) idle"
    }

    /// Collapsed: agents + PRs left of the notch, the most urgent of timer / music / limits right of it.
    var status: some View {
        HStack {
            HStack(spacing: 8) {   // working · needs you · idle
                HStack(spacing: 5) {
                    DotGrid(cells: m.agentDots(3))
                    Text("\(m.working)").monospacedDigit()
                        .foregroundStyle(m.sessions.first { $0.state == .working }?.color ?? Tone.dim)
                }
                if m.waiting > 0 { count("hand.raised.fill", m.waiting, Tone.fg) }
                if m.idle > 0 { count("moon.zzz.fill", m.idle, Tone.dim) }
            }
            .accessibilityElement(children: .ignore).accessibilityLabel(agentsText)
            Spacer()
            Group {
                if m.done {
                    Label("Done", systemImage: "checkmark")
                } else if m.timerActive {   // the square empties as time runs out
                    let tint = m.cycle && m.onBreak ? Tone.mint : Tone.amber
                    Ticking(tick: m.clockTick) {
                        HStack(spacing: 5) {
                            DotGrid(cells: (0..<9).map { .init(color: tint, mode: $0 < Int((m.progress * 9).rounded(.up)) ? .waiting : .off) })
                            Text(m.pomoText).monospacedDigit().foregroundStyle(tint)
                        }
                    }
                    .opacity(m.running ? 1 : 0.55)
                } else if m.swStart != nil {
                    Ticking(tick: m.clockTick) {
                        HStack(spacing: 5) {
                            DotGrid(mode: .thinking, color: Tone.amber)
                            Text(clock(m.swElapsed())).monospacedDigit().foregroundStyle(Tone.amber)
                        }
                    }
                } else if m.track?.playing == true {
                    DotEqualizer(color: m.accent)
                        .accessibilityElement().accessibilityLabel("Playing \(m.track?.title ?? "")")
                } else {
                    HStack(spacing: 8) {
                        if !m.toReview.isEmpty {
                            count("arrow.triangle.pull", m.toReview.count, Tone.fg)
                                .accessibilityLabel("\(m.toReview.count) pull requests waiting for your review")
                        }
                        if case let failing = m.mine.filter(\.failing).count, failing > 0 {
                            count("xmark", failing, Tone.fg).accessibilityLabel("\(failing) of your pull requests failing CI")
                        }
                        Text(m.limits?.five_hour.map { "\(Int(100 - $0.utilization))%" } ?? "–").monospacedDigit()
                    }
                }
            }
            .contentTransition(.numericText())
        }
    }

    /// Expanded: tabs left of the notch, title + quit right of it.
    var tabs: some View {
        HStack(spacing: 2) {
            ForEach(Tab.allCases, id: \.self) { t in
                Button { withAnimation(.smooth(duration: 0.25)) { m.tab = t } } label: {
                    Image(systemName: t.icon).font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(m.tab == t ? Tone.fg : Tone.dim)
                        .frame(width: 30, height: 24)
                        .background(Color.white.opacity(m.tab == t ? 0.14 : 0), in: Capsule())
                }
                .buttonStyle(Press())
                .accessibilityLabel(t.title).accessibilityAddTraits(m.tab == t ? .isSelected : []).help(t.title)
            }
            Spacer()
            Text(m.tab.title).font(.system(size: 13, weight: .semibold))
                .contentTransition(.opacity)
            Button { NSApp.terminate(nil) } label: { Image(systemName: "power").frame(width: 24, height: 24) }
                .buttonStyle(Press(kind: .dim))
                .accessibilityLabel("Quit Nook").help("Quit Nook \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")")
        }
    }

    @ViewBuilder var content: some View {
        switch m.tab {
        case .agents:
            HStack(spacing: 10) {
                Card(title: "Agents", icon: "terminal", trailing: m.agents > 4 ? "+\(m.agents - 4) more" : "") {
                    HStack(spacing: 16) {
                        DotGrid(cells: m.agentDots(5), n: 5, dot: 6, gap: 3.5)
                        Stat(label: "WORKING", value: "\(m.working)")
                        Stat(label: "NEED YOU", value: "\(m.waiting)")
                        Stat(label: "IDLE", value: "\(m.idle)")
                    }
                    .padding(.bottom, 4)
                    if m.sessions.isEmpty { Text("No agents open").foregroundStyle(Tone.dim) }
                    ForEach(m.sessions.prefix(4)) { s in
                        HStack(spacing: 8) {
                            DotGrid(mode: s.mode, color: s.color, n: 2, dot: 3, gap: 1.5)
                            Text(s.title).lineLimit(1).truncationMode(.middle)
                            if let tool = s.tool {   // Claude rows stay unlabeled: it's the default
                                Text(tool).font(.system(size: 10, weight: .semibold)).foregroundStyle(s.color)
                                    .padding(.horizontal, 5).padding(.vertical, 1).background(Tone.card, in: Capsule())
                            }
                            Spacer(minLength: 6)
                            switch s.state {
                            case .working: Text("Working").foregroundStyle(s.color)
                            case .waiting: Text("Needs you").foregroundStyle(Tone.fg).fontWeight(.semibold)
                            case .idle: Text(s.since.map { "Idle " + ago($0) } ?? "Idle")
                                .foregroundStyle(Tone.dim)
                            }
                        }
                        .frame(height: 20)
                        .help(s.cwd ?? s.title)
                    }
                }
                VStack(spacing: 10) {
                    Card(title: "Claude", icon: "sparkle") {
                        VStack(spacing: 12) {
                            Meter(title: "Session", w: m.limits?.five_hour)
                            Meter(title: "Weekly", w: m.limits?.seven_day)
                        }
                    }
                    Card(title: "Tokens", icon: "chart.bar") {
                        HStack {
                            Stat(label: "TODAY", value: short(m.tokens.today))
                            Stat(label: "30 DAYS", value: short(m.tokens.month))
                            Stat(label: "TOP MODEL", value: modelName(m.tokens.top))
                        }
                        if m.tokens.byTool.count > 1 { ShareDots(share: m.tokens.byTool) }
                    }
                    .frame(height: 84)
                }
            }
        case .github: GitHubView(m: m)
        case .focus: FocusView(m: m, tick: m.clockTick)
        case .music: MusicView(m: m)
        case .system: SystemView(m: m.system)
        case .files: FilesView(m: m)
        }
    }

    // same rounded square as a dot (radius = 0.3 x side), so the closed notch reads as one wide dot
    var corner: CGFloat { m.expanded ? 16 : (notchHeight * 0.3).rounded() }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Group { if m.expanded { tabs } else { status } }
                .frame(height: notchHeight)
            if m.expanded {
                content
                    .id(m.tab)
                    .frame(height: Self.contentHeight)
                    .transition(.opacity.combined(with: .offset(y: -6)))
            }
        }
        .padding(.horizontal, 18).padding(.bottom, m.expanded ? 16 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(.black, in: UnevenRoundedRectangle(bottomLeadingRadius: corner, bottomTrailingRadius: corner))
        .overlay(alignment: .bottom) {   // collapsed: the whole countdown is one hairline
            if m.timerActive && !m.expanded {
                Ticking(tick: m.clockTick) { DotBar(value: m.progress, tint: Tone.amber, dot: 2) }.opacity(m.running ? 1 : 0.4)
                    .padding(.horizontal, 20).padding(.bottom, 4)
                    .transition(.opacity)
            }
        }
        .foregroundStyle(Tone.fg)
        .font(.system(size: 12, weight: .medium))
        .onHover(perform: onHover)
    }
}

// MARK: - Window pinned to the notch

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = Model()
    var panel: NSPanel!
    var runningSub: Any?
    var screen: NSScreen { NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main! }
    var notchHeight: CGFloat { max(screen.safeAreaInsets.top, 32) }

    func applicationDidFinishLaunching(_ n: Notification) {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: NotchView(m: model, notchHeight: notchHeight) { [weak self] in self?.hover($0) })
        resize(false)
        panel.orderFrontRegardless()
        model.onDone = { [weak self] in   // pop the notch open on the timer so the finish is seen
            guard let self else { return }
            withAnimation(.smooth(duration: 0.3)) { self.model.tab = .focus; self.model.expanded = true }
            self.resize(true)
        }
        runningSub = model.$running.sink { [weak self] _ in   // grow/shrink the pill for the progress line
            DispatchQueue.main.async { if let self, !self.model.expanded { self.resize(false) } }
        }
        model.start()
        // `Nook --bench <tab>`: open on a tab with the timer running, off-screen, to measure CPU repeatably.
        if let i = CommandLine.arguments.firstIndex(of: "--bench"), i + 1 < CommandLine.arguments.count, let tab = Tab(rawValue: CommandLine.arguments[i + 1]) {
            model.tab = tab; model.expanded = true; model.startBench()
            resize(true); panel.setFrameOrigin(NSPoint(x: -5000, y: -5000))
        }
    }

    // Resizing the window fires spurious hover exits; trust the real mouse position instead.
    func hover(_ h: Bool) {
        let inside = h || panel.frame.contains(NSEvent.mouseLocation)
        guard inside != model.expanded else { return }
        withAnimation(.smooth(duration: inside ? 0.3 : 0.2)) { model.expanded = inside }
        resize(inside)
    }

    func resize(_ expanded: Bool) {
        let s = screen
        let notchW = s.frame.width - (s.auxiliaryTopLeftArea?.width ?? 0) - (s.auxiliaryTopRightArea?.width ?? 0)
        let collapsedW = max(notchW, 180) + 200   // ~100 pt each side for agents / status
        // expanded must fully cover the collapsed pill, or hovering its edge collapses/expands forever
        let size = expanded ? NSSize(width: max(620, collapsedW + 40), height: notchHeight + 10 + NotchView.contentHeight + 16)
                            : NSSize(width: collapsedW, height: notchHeight + (model.timerActive ? 8 : 0))
        panel.setFrame(NSRect(x: s.frame.midX - size.width / 2, y: s.frame.maxY - size.height,
                              width: size.width, height: size.height), display: true, animate: true)
    }
}

// `Nook --selftest`: checks the pure logic and exits non-zero on failure (run by `make test` and the git hooks).
if CommandLine.arguments.dropFirst().first == "--selftest" { MainActor.assumeIsolated {
    var failed = 0
    func check(_ ok: Bool, _ what: String) { if !ok { failed += 1; print("✕ \(what)") } }
    // formatting
    check(clock(0) == "0:00" && clock(65) == "1:05" && clock(3725) == "1:02:05" && clock(-3) == "0:00", "clock")
    check(short(999) == "999" && short(12_400) == "12K" && short(3_400_000) == "3.4M" && short(2_000_000_000) == "2.0B", "short")
    check(ago(Date()) == "0m" && ago(Date(timeIntervalSinceNow: -7200)) == "2h" && ago(Date(timeIntervalSinceNow: -3 * 86400)) == "3d", "ago")
    check(pct(0.456) == "46%", "pct")
    // dot font: every glyph is 7 even rows of dots (digits 5 wide, punctuation 1)
    check(DotText.glyphs.values.allSatisfy { g in g.count == 7 && g.allSatisfy { $0.count == g[0].count && $0.allSatisfy("01".contains) } }, "glyph shapes")
    check("0123456789".allSatisfy { DotText.glyphs[$0]![0].count == 5 }, "digit width")
    check("0123456789:".allSatisfy { DotText.glyphs[$0] != nil }, "glyph coverage")
    // agent whitelist
    check(matchAgent(name: "codex", args: "") == "Codex", "codex by name")
    check(matchAgent(name: "node", args: "node /opt/homebrew/bin/gemini") == "Gemini", "gemini via node")
    check(matchAgent(name: "node", args: "node /x/node_modules/@openai/codex/bin/codex.js") == "Codex", "codex via node")
    check(matchAgent(name: "copilot-helper", args: "") == nil, "lookalike name rejected")
    check(matchAgent(name: "node", args: "node /Applications/Teams.app/server.js") == nil, "unrelated node rejected")
    // agents: what needs you first, then working, then idle (newest first)
    let s = sortAgents([AgentSession(pid: 1, status: "idle", statusUpdatedAt: 1), AgentSession(pid: 2, status: "busy"),
                        AgentSession(pid: 3, status: "waiting"), AgentSession(pid: 4, status: "idle", statusUpdatedAt: 2)])
    check(s.map(\.pid) == [3, 2, 4, 1], "sortAgents order")
    let m = Model()
    m.sessions = [AgentSession(pid: 1, status: "busy"), AgentSession(pid: 2, status: "idle", tool: "Gemini")]
    let dots = m.agentDots(3)
    check(dots.count == 9 && dots.filter { $0.mode == .thinking }.count == 5 && dots.filter { $0.mode == .idle }.count == 4, "agentDots share")
    check(m.working == 1 && m.idle == 1 && m.waiting == 0, "agent counts")
    m.sessions = []
    check(m.agentDots(3).allSatisfy { $0.mode == .off }, "agentDots empty")
    // session logs: tokens and "a tool call hasn't run yet"
    func feed(_ tool: String, _ lines: [String]) -> LogState { var st = LogState(); lines.forEach { parseLog(tool, Data($0.utf8), into: &st) }; return st }
    var cx = feed("Codex", [#"{"timestamp":"2026-12-09T10:00:00.000Z","type":"session_meta","payload":{"id":"x","cwd":"/p"}}"#,
                            #"{"timestamp":"2026-12-09T10:00:01.000Z","type":"token_usage_record","payload":{"response_id":"r1","model":"gpt-5","usage":{"total_tokens":12400}}}"#,
                            #"{"timestamp":"2026-12-09T10:00:02.000Z","type":"response_item","payload":{"type":"function_call","call_id":"c1"}}"#])
    check(cx.cwd == "/p" && cx.entries.first?.n == 12400 && cx.entries.first?.model == "gpt-5", "codex tokens + cwd")
    check(cx.open == ["c1"], "codex call pending")
    parseLog("Codex", Data(#"{"type":"response_item","payload":{"type":"function_call_output","call_id":"c1"}}"#.utf8), into: &cx)
    check(cx.open.isEmpty, "codex call answered")
    let gm = feed("Gemini", [#"{"sessionId":"s","projectHash":"h"}"#,
                             #"{"id":"m1","timestamp":"2026-12-09T10:00:00.000Z","type":"gemini","model":"gemini-2.5-pro","tokens":{"total":8420},"toolCalls":[{"status":"scheduled"}]}"#])
    check(gm.entries.first?.n == 8420 && gm.open == ["m1"], "gemini tokens + scheduled call")
    check(feed("Gemini", [#"{"id":"m1","type":"gemini","toolCalls":[{"status":"success"}]}"#]).open.isEmpty, "gemini call done")
    check(modelName("anthropic/claude-sonnet-4.6") == "sonnet-4.6" && modelName("gpt-5") == "gpt-5", "modelName")
    // album accent: grey covers fall back to white
    let grey = NSImage(size: .init(width: 8, height: 8), flipped: false) { NSColor.gray.setFill(); $0.fill(); return true }
    check(accentColor(grey) == .white, "grey accent → white")
    print(failed == 0 ? "✓ selftest passed" : "✕ \(failed) check(s) failed")
    exit(failed == 0 ? 0 : 1)
}}

// `Nook --snapshot <dir>`: render collapsed + every tab to PNG for design review.
if CommandLine.arguments.count > 2, CommandLine.arguments[1] == "--snapshot" { MainActor.assumeIsolated {
    snapshotting = true
    let m = Model()
    let fake = { (n: Int, t: String) in PR(number: n, title: t, url: "u\(n)", repository: .init(name: n > 100 ? "web-app" : "design-system")) }
    let ci = { (state: String) in PR.Commits(nodes: [.init(commit: .init(statusCheckRollup: .init(state: state)))]) }
    m.toReview = [fake(137, "Add cache headers to product pages"), fake(12, "Fix mobile header overlap")]
    m.toReview[0].commits = ci("SUCCESS")
    m.mine = ["Dark mode tokens", "Button focus ring", "Docs: theming guide", "Bump deps", "Icon set v2"].enumerated().map { fake($0.offset + 40, $0.element) }
    for i in m.toReview.indices { m.toReview[i].additions = 42 * (i + 1); m.toReview[i].deletions = 7 }   // fake diff sizes
    for i in m.mine.indices { m.mine[i].additions = 12; m.mine[i].deletions = 3 * (i + 1) }
    m.mine[0].commits = ci("FAILURE"); m.mine[1].commits = ci("PENDING"); m.mine[2].commits = ci("SUCCESS")
    m.sessions = sortAgents([AgentSession(pid: 1, cwd: "/x/web-app", status: "waiting", statusUpdatedAt: Date().timeIntervalSince1970 * 1000, tool: "Codex"),
                  AgentSession(pid: 2, cwd: "/x/nook", status: "busy"),
                  AgentSession(pid: 3, cwd: "/x/design-system", status: "idle", statusUpdatedAt: (Date().timeIntervalSince1970 - 720) * 1000),
                  AgentSession(pid: 4, cwd: "/x/flos-professional", status: "busy", tool: "Gemini"),
                  AgentSession(pid: 5, cwd: "/x/flos-professional", status: "idle", statusUpdatedAt: (Date().timeIntervalSince1970 - 7200) * 1000)])
    m.pomo = 14 * 60 + 7; m.length = 25 * 60; m.running = true; m.minutes = 25
    m.tokens = TokenStats(today: 42_000_000, month: 1_200_000_000, top: "claude-opus-5-5", byTool: ["Claude": 1_000_000_000, "Codex": 150_000_000, "Gemini": 50_000_000])
    let reset = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3 * 3600 + 7 * 60))
    m.limits = try? JSONDecoder().decode(Usage.self, from: Data(#"{"five_hour":{"utilization":3,"resets_at":"\#(reset)"},"seven_day":{"utilization":41}}"#.utf8))
    let fill = {
    m.track = Track(app: "Spotify", playing: true, title: "Neon Tidewater", artist: "Lumen Harbor", duration: 228, position: 130, artURL: "")
    m.accent = Color(red: 0.95, green: 0.4, blue: 0.6)
    m.artDots = (0..<(Model.artSide * Model.artSide)).map { i in   // fake cover: a pink sunset over water
        let (x, y) = (Double(i % Model.artSide) / 19, Double(i / Model.artSide) / 19)
        let sun = max(0, 1 - hypot(x - 0.5, y - 0.45) * 4.5)
        return y > 0.62 ? Color(red: 0.55 + 0.3 * sun, green: 0.2, blue: 0.4 + 0.1 * x) : Color(red: 0.85 + 0.15 * sun, green: 0.35 + 0.6 * sun, blue: 0.55 + 0.4 * sun)
    }
    m.outputs = [Output(id: 1, name: "MacBook Pro Speakers")]; m.output = 1; m.volume = 0.6
    m.sys = SysStats(cpu: 0.12, gpu: 0.21, memUsed: SysStats.memTotal * 69 / 100, battery: 81, plugged: false,
                     diskFree: 455_000_000_000, diskTotal: 994_000_000_000, down: 35_000, up: 2_700_000)
    let wave = { (base: Double, amp: Double) in (0..<Model.histLen).map { base + amp * sin(Double($0) * 0.7) * cos(Double($0) * 0.23) } }
    m.hist = (cpu: wave(0.25, 0.2), gpu: wave(0.2, 0.15), mem: wave(0.69, 0.03), down: wave(40_000, 35_000).map { max(0, $0) })
    m.downloads = ["Invoice-0423.pdf", "brand-assets.zip", "IMG_2041.HEIC", "meeting-notes.md", "Figma-Installer.dmg"]
        .map { URL(fileURLWithPath: "/tmp/\($0)") }
    }
    let out = URL(fileURLWithPath: CommandLine.arguments[2])
    let shots: [(String, Bool, Tab)] = [("collapsed", false, .agents), ("expanded", true, .agents), ("github", true, .github), ("focus", true, .focus), ("pomodoro", true, .focus),
                                        ("music", true, .music), ("system", true, .system), ("files", true, .files)]
    for (name, exp, tab) in shots {
        m.expanded = exp; m.tab = tab; fill()
        if name == "pomodoro" { m.focusMode = .pomodoro; m.cycle = true; m.round = 2; m.focusMinutes = 25; m.pomo = 9 * 60 + 41 }   // opening a tab loads live data: put the fakes back
        let h: CGFloat = exp ? 32 + 10 + NotchView.contentHeight + 16 : 40
        let r = ImageRenderer(content: NotchView(m: m, notchHeight: 32) { _ in }.frame(width: exp ? 620 : 400, height: h)
            .background(.gray).environment(\.locale, Locale(identifier: "en_US")))
        r.scale = 2
        if let img = r.nsImage, let tiff = img.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: out.appendingPathComponent("\(name).png"))
        }
    }
    exit(0)
} }

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
