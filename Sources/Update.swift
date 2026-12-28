import AppKit
import CryptoKit

/// Keeps Lidfall up to date from its GitHub releases (the only thing it ever asks the network, and only with "Check for
/// updates automatically" on, or when you ask). The design is Afterglow's: each release's update.json is signed with
/// Lidfall's own Ed25519 key (tools/update-sign.swift) and nothing in it is used until that checks out; the download is
/// checked again (size, SHA-256, bundle id, version, code signature), unpacked beside the app, and swapped in while
/// you're away (the screen locked or asleep, and no fold showing) by a small helper that puts the old copy back if the
/// new one doesn't come up.
///
/// One difference for a resident app that must stay small: the checking and downloading run in a short-lived process
/// of their own (`Lidfall --update auto|manual`), so the agent never loads the network stack. That process leaves
/// `staged.json` (what's waiting) and `outcome.json` (what it found) in Lidfall's caches; the agent reads them, and
/// installs.
///
/// Development builds (anything build.sh makes without RELEASE=1) never update themselves, and only they honour the
/// LIDFALL_UPDATE_* test variables: _FEED (another update.json, file: URLs allowed), _TESTKEY (another public key).
enum Update {
    #if LIDFALL_DEV
    static let devBuild = true
    #else
    static let devBuild = false
    #endif
    static let env: [String: String] = devBuild ? ProcessInfo.processInfo.environment.filter { $0.key.hasPrefix("LIDFALL_UPDATE_") } : [:]
    /// The public half of the key releases are signed with. **Never change it**: every copy out there trusts only this
    /// one (and Tidewall's catalogue carries it, to check Lidfall before installing it).
    static let publicKey = "20VY56bm9n49YSbaFKLc+du4La+bx6LNLZM7OlDd8kI="
    static var trustedKeys: [String] { [publicKey] + (env["LIDFALL_UPDATE_TESTKEY"].map { [$0] } ?? []) }
    static let feed = URL(string: env["LIDFALL_UPDATE_FEED"] ?? "https://github.com/Keshav-Madhav/lidfall/releases/latest/download/update.json")!
    static let releasesPage = URL(string: "https://github.com/Keshav-Madhav/lidfall/releases/latest")!
    static var testFeed: Bool { env["LIDFALL_UPDATE_FEED"] != nil }
    static let minOS = "14.0"

    /// GitHub only, over https (a test feed may use files).
    static func mayDownload(_ url: URL) -> Bool { (url.scheme == "https" && url.host == "github.com") || testFeed }

    /// Why updates are off altogether (nil: they're on).
    static var off: String? {
        if Addon.isTestCopy { return "A test copy doesn’t update itself." }
        return devBuild && !testFeed ? "This is a development build; it doesn’t update itself." : nil
    }

    /// Lidfall's caches (a test copy and the checks have their own, so no test touches the real one's).
    static let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(Addon.isTestCopy ? "app.lidfall.test-\(Addon.id)" : CommandLine.arguments.contains("--check") ? "app.lidfall.check" : "app.lidfall")
    static var stagedFile: URL { caches.appendingPathComponent("staged.json") }
    static var outcomeFile: URL { caches.appendingPathComponent("outcome.json") }
    static var alive: URL { caches.appendingPathComponent("update-alive") }
    static var result: URL { caches.appendingPathComponent("update-result") }
    /// Beside the app, so every step of the swap is a rename on one volume.
    static var work: URL { Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent(".lidfall-update-\(getuid())") }

    /// Why this copy can't replace itself (nil: it can).
    static var cantInstall: String? {
        if Bundle.main.bundleURL.path.contains("/AppTranslocation/") { return "Move Lidfall to your Applications folder to get updates." }
        if !FileManager.default.isWritableFile(atPath: Bundle.main.bundleURL.deletingLastPathComponent().path) { return "Lidfall can’t replace itself in its folder." }
        return nil
    }

    static func newer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    /// What's waiting to install.
    struct Staged: Codable { let version: String, path: String, hash: String }
    static var staged: Staged? {
        guard let d = try? Data(contentsOf: stagedFile), let s = try? JSONDecoder().decode(Staged.self, from: d),
              newer(s.version, than: Addon.version), FileManager.default.fileExists(atPath: s.path) else { return nil }
        return s
    }

    /// What the last check found, in words for the panel: ("current" | "ready" | "failed" | "blocked" | "off", text).
    static var outcome: [String: String] {
        if let why = off { return ["state": "off", "text": why] }
        if let s = staged { return ["state": "ready", "text": "Version \(s.version) is ready. Restart Lidfall to install it now, or it installs itself while you’re away."] }
        guard let d = try? Data(contentsOf: outcomeFile), let o = try? JSONSerialization.jsonObject(with: d) as? [String: String] else { return [:] }
        return o
    }

    // MARK: checking (the --update process, and --check update)

    /// Checks the feed and, if there's a newer version, downloads, checks and stages it. Blocks until done (it runs a
    /// run loop while waiting). Returns the state and a sentence.
    static func check(manual: Bool) -> (state: String, text: String) {
        if let why = off { return ("off", why) }
        var request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("Lidfall/\(Addon.version)", forHTTPHeaderField: "User-Agent")
        guard let (data, code) = fetch(request), code == 200 || testFeed,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let release = Release(feed: json) else {
            return ("failed", "Couldn’t read the update information.")
        }
        // nothing in the feed is trusted until its signature checks out (the zip is checked again once it's here)
        guard release.isSigned(by: trustedKeys) else { return ("failed", "the update information isn’t signed by Lidfall") }
        let v = release.version, os = ProcessInfo.processInfo.operatingSystemVersion
        guard newer(v, than: Addon.version) else { return ("current", "You have version \(Addon.version), the newest.") }
        guard !newer(release.minOS, than: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)") else { return ("failed", "Lidfall \(v) needs macOS \(release.minOS).") }
        guard mayDownload(release.url) else { return ("failed", "the update isn’t on GitHub") }
        if let why = cantInstall { return ("blocked", "Lidfall \(v) is out. \(why)") }
        if let s = staged, s.version == v { return ("ready", "Version \(v) is ready. Restart Lidfall to install it now, or it installs itself while you’re away.") }
        guard let file = download(release.url) else { return ("failed", "the download failed") }
        switch stage(file, release) {
        case .failure(let why): return ("failed", why.description)
        case .success(let (app, hash)):
            try? FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
            if let d = try? JSONEncoder().encode(Staged(version: v, path: app.path, hash: hash)) { try? d.write(to: stagedFile) }
            return ("ready", "Version \(v) is ready. Restart Lidfall to install it now, or it installs itself while you’re away.")
        }
    }

    private static func fetch(_ r: URLRequest) -> (Data, Int)? {
        var out: (Data, Int)?, done = false
        URLSession.shared.dataTask(with: r) { data, response, error in
            if let data, error == nil { out = (data, (response as? HTTPURLResponse)?.statusCode ?? 200) }
            done = true
        }.resume()
        while !done { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        return out
    }

    private static func download(_ url: URL) -> URL? {
        var out: URL?, done = false
        let keep = FileManager.default.temporaryDirectory.appendingPathComponent("lidfall-update-\(UUID().uuidString).zip")
        URLSession.shared.downloadTask(with: url) { file, response, error in
            let ok = file != nil && error == nil && ((response as? HTTPURLResponse)?.statusCode == 200 || testFeed)
            if ok, let file, (try? FileManager.default.moveItem(at: file, to: keep)) != nil { out = keep }
            done = true
        }.resume()
        while !done { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        return out
    }

    /// Checks the zip and unpacks it beside the app. The app and its code-signature hash.
    static func stage(_ zip: URL, _ release: Release) -> Result<(URL, String), Failure> {
        let fm = FileManager.default, v = release.version
        defer { try? fm.removeItem(at: zip) }
        guard (try? fm.attributesOfItem(atPath: zip.path))?[.size] as? Int == release.size else { return .failure(Failure("size mismatch")) }
        guard sha256(of: zip) == release.sha.lowercased() else { return .failure(Failure("checksum mismatch")) }
        let dir = work.appendingPathComponent(v)
        try? fm.removeItem(at: dir)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        guard run("/usr/bin/ditto", ["-x", "-k", zip.path, dir.path]).status == 0 else { return .failure(Failure("couldn’t unpack the update")) }
        let app = dir.appendingPathComponent("Lidfall.app")
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == "app.lidfall", info?["CFBundleShortVersionString"] as? String == v else {
            return .failure(Failure("the update isn’t Lidfall \(v)"))
        }
        run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path])
        guard let hash = codeHash(app) else { return .failure(Failure("the update’s code signature is broken")) }
        return .success((app, hash))
    }

    // MARK: installing (the agent)

    /// Quits, and a helper swaps the staged copy in and opens it. If it doesn't come up within 3 minutes the helper puts
    /// this copy back and opens it again. False: nothing to install, or it changed since it was checked.
    static func install() -> Bool {
        guard off == nil, let s = staged, codeHash(URL(fileURLWithPath: s.path)) == s.hash else { return false }
        try? FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
        let script = installScript(app: Bundle.main.bundleURL, new: URL(fileURLWithPath: s.path), previous: work.appendingPathComponent("previous.app"),
                                   alive: alive, result: result, version: s.version, hash: s.hash, from: Addon.version)
        try? FileManager.default.removeItem(at: stagedFile)
        guard spawnDetached(script) else { return false }
        NSApp.terminate(nil)
        return true
    }

    /// It's up: the helper that installed it may let go of the previous copy.
    static func cameUp() {
        guard !Addon.isTestCopy else { return }
        try? FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
        try? Addon.version.write(to: alive, atomically: true, encoding: .utf8)
    }

    /// The helper: waits for this process to end, swaps the copies by renaming, opens the new one, and waits for it to
    /// say it's up (`alive`); if it doesn't, it stops it and puts the previous copy back. The outcome goes in `result`.
    /// (`pid`, `waits` and `opener` are for --check update, which runs it on copies without opening anything.)
    static func installScript(app: URL, new: URL, previous: URL, alive: URL, result: URL, version: String, hash: String, from: String,
                              pid: Int32 = getpid(), waits: Int = 900, opener: String = "/usr/bin/open") -> String {
        let q = shQuote
        return """
        APP=\(q(app.path)); NEW=\(q(new.path)); PREV=\(q(previous.path)); OK=\(q(alive.path)); RES=\(q(result.path))
        V=\(q(version)); HASH=\(q(hash)); MYUID=\(getuid()); EXE="$APP/Contents/MacOS/Lidfall"
        launch() { \(opener) "$APP" --args --updated-from \(q(from)); }
        report() { echo "$1" > "$RES"; }
        stop() { for sig in TERM TERM TERM KILL; do ps=""
            for p in $(pgrep -U "$MYUID" -x Lidfall); do [ "$(ps -o comm= -p "$p" 2>/dev/null)" = "$EXE" ] && ps="$ps $p"; done
            [ -z "$ps" ] && return 0; kill -$sig $ps 2>/dev/null; sleep 1; done; }
        while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done
        if [ "$(/usr/bin/codesign -dv --verbose=4 "$NEW" 2>&1 | grep '^CDHash=')" != "$HASH" ]; then report "failed $V"; launch; exit 0; fi
        rm -rf "$PREV"; rm -f "$OK"
        if ! mv "$APP" "$PREV"; then report "failed $V"; launch; exit 0; fi
        if ! mv "$NEW" "$APP"; then mv "$PREV" "$APP"; report "failed $V"; launch; exit 0; fi
        launch
        i=0; while [ $i -lt \(waits) ]; do
          if [ "$(cat "$OK" 2>/dev/null)" = "$V" ]; then rm -rf "$PREV"; report "ok $V"; exit 0; fi
          sleep 0.2; i=$((i+1)); done
        stop
        outcome="rollbackfailed"
        if mv "$APP" "$APP.failed"; then
          if mv "$PREV" "$APP"; then rm -rf "$APP.failed"; outcome="rolledback"; else mv "$APP.failed" "$APP"; fi
        fi
        report "$outcome $V"; launch
        """
    }

    // MARK: tools

    static func sha256(of file: URL) -> String? {
        guard let h = FileHandle(forReadingAtPath: file.path) else { return nil }
        var hasher = SHA256()
        while case let chunk = h.readData(ofLength: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        try? h.close()
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The bundle's code-directory hash if its signature (which seals every file in it) verifies; nil if not.
    static func codeHash(_ app: URL) -> String? {
        guard run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]).status == 0 else { return nil }
        return run("/usr/bin/codesign", ["-dv", "--verbose=4", app.path]).output.split(separator: "\n").first { $0.hasPrefix("CDHash=") }.map(String.init)
    }

    @discardableResult
    static func run(_ tool: String, _ arguments: [String]) -> (status: Int32, output: String) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        p.standardOutput = pipe
        p.standardError = pipe
        guard (try? p.run()) != nil else { return (-1, "") }
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: out, as: UTF8.self))
    }

    /// A /bin/sh script that outlives this process: a session of its own and a clean environment.
    static func spawnDetached(_ script: String) -> Bool {
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))
        var pid: pid_t = 0
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sh"), strdup("-c"), strdup(script), nil]
        let envp: [UnsafeMutablePointer<CChar>?] = ["PATH=/usr/bin:/bin:/usr/sbin:/sbin", "HOME=\(NSHomeDirectory())", "USER=\(NSUserName())",
                                                    "TMPDIR=\(NSTemporaryDirectory())"].map { (e: String) in strdup(e) } + [nil]
        let rc = posix_spawn(&pid, "/bin/sh", nil, &attr, argv, envp)
        posix_spawnattr_destroy(&attr)
        argv.forEach { free($0) }
        envp.forEach { free($0) }
        return rc == 0
    }

    static func shQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// The `--update` process: checks (and stages), says what it found if asked by you, writes the outcome, exits.
    static func runChild(manual: Bool) -> Int32 {
        let (state, text) = check(manual: manual)
        try? FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
        if let d = try? JSONSerialization.data(withJSONObject: ["state": state, "text": text, "at": ISO8601DateFormatter().string(from: Date())]) {
            try? d.write(to: outcomeFile)
        }
        if manual && !Addon.isTestCopy {
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            NSApp.activate(ignoringOtherApps: true)
            let a = NSAlert()
            a.messageText = ["current": "Lidfall is up to date", "ready": "An update is ready", "off": "Updates are off"][state] ?? "Couldn’t check for updates"
            a.informativeText = text.prefix(1).uppercased() + text.dropFirst()
            if state == "blocked" { a.addButton(withTitle: "Download"); a.addButton(withTitle: "Later") }
            if a.runModal() == .alertFirstButtonReturn, state == "blocked" { NSWorkspace.shared.open(releasesPage) }
        }
        Addon.log("[update] \(state): \(text)")
        return state == "failed" ? 1 : 0
    }
}

/// A release as update.json describes it. Nothing in it may be acted on until `isSigned`.
struct Release {
    let version, sha, minOS, notes: String
    let url: URL
    let size: Int
    let signature: Data

    init?(feed: [String: Any]) {
        guard let version = feed["version"] as? String, let u = feed["url"] as? String, let url = URL(string: u),
              let sha = feed["sha256"] as? String, let signature = (feed["signature"] as? String).flatMap({ Data(base64Encoded: $0) }),
              let size = (feed["size"] as? NSNumber)?.intValue, let minOS = feed["minimumSystemVersion"] as? String,
              let notes = feed["notes"] as? String else { return nil }
        (self.version, self.url, self.sha, self.signature, self.size, self.minOS, self.notes) = (version, url, sha, signature, size, minOS, notes)
    }

    /// What the signature covers (tools/update-sign.swift makes the same): every field the app acts on, after a line
    /// that says what it is, so nothing signed for another purpose (Tidewall's or Afterglow's updates) passes.
    static func message(version: String, sha: String, size: Int, minOS: String, notes: String) -> Data {
        let n = SHA256.hash(data: Data(notes.utf8)).map { String(format: "%02x", $0) }.joined()
        return Data("lidfall-update-v1\n\(version)\n\(sha.lowercased())\n\(size)\n\(minOS)\n\(n)".utf8)
    }

    func isSigned(by keys: [String]) -> Bool {
        let m = Release.message(version: version, sha: sha, size: size, minOS: minOS, notes: notes)
        return keys.contains { key in
            (Data(base64Encoded: key).flatMap { try? Curve25519.Signing.PublicKey(rawRepresentation: $0) })?.isValidSignature(signature, for: m) ?? false
        }
    }
}
