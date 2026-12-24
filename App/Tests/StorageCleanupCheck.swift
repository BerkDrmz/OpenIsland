import AppKit
import Darwin

// The storage window against a throwaway home folder (CFFIXED_USER_HOME): which files the scan accepts, what cleaning
// removes, and that closing the window gives back everything the scan collected. The real home is never read.
@main struct StorageCleanupCheck {
    static func require(_ condition: Bool, _ message: @autoclosure () -> String) {
        if !condition { print("FAIL: \(message())"); exit(1) }
    }
    static func live() -> Int { var s = malloc_statistics_t(); malloc_zone_statistics(nil, &s); return s.size_in_use }
    static func footprint() -> (now: Double, peak: Double) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return (Double(info.phys_footprint) / 1_048_576, Double(info.ledger_phys_footprint_peak) / 1_048_576)
    }
    static func write(_ url: URL, bytes: Int = 4096, days: Double = 5) {
        try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // In pieces: a 260 MB buffer would stay in the footprint measured below.
        let file = open(url.path, O_CREAT | O_TRUNC | O_WRONLY, 0o600), piece = [UInt8](repeating: 1, count: min(bytes, 1 << 20))
        require(file >= 0, "fixture \(url.path)")
        for start in stride(from: 0, to: bytes, by: piece.count) {
            let size = min(piece.count, bytes - start)
            require(Darwin.write(file, piece, size) == size, "fixture \(url.path)")
        }
        close(file)
        var times = [timeval](repeating: timeval(tv_sec: Int(Date.now.timeIntervalSince1970 - days * 86_400), tv_usec: 0), count: 2)
        utimes(url.path, &times)
    }

    @MainActor static func main() async throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        guard let fixture = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"], home.lastPathComponent == "openisland-cleanup-home",
              home.path == URL(fileURLWithPath: fixture).resolvingSymlinksInPath().path else { exit(78) }
        rules(home: home)
        try await window(home: home)
        print("PASS: storage cleanup rules and window lifetime")
    }

    static func rules(home: URL) {
        let root = home.appendingPathComponent("rules"), npm = root.appendingPathComponent(".npm/_cacache/content-v2")
        let outside = root.appendingPathComponent("outside/secret")
        write(outside)
        write(npm.appendingPathComponent("sha512/aa/old ğü 1")); write(npm.appendingPathComponent("sha512/bb/Paket.app/icerik"))
        write(npm.appendingPathComponent("sha512/new"), days: 1); write(npm.appendingPathComponent("index-1")); write(npm.appendingPathComponent(".gizli"))
        try! FileManager.default.createSymbolicLink(at: npm.appendingPathComponent("link"), withDestinationURL: outside)
        try! FileManager.default.createSymbolicLink(at: npm.appendingPathComponent("linkdir"), withDestinationURL: outside.deletingLastPathComponent())
        write(npm.appendingPathComponent("hard")); link(npm.appendingPathComponent("hard").path, root.appendingPathComponent("hard2").path)
        write(root.appendingPathComponent("Library/Caches/Google/Chrome/Default/Cache/Cache_Data/f_1"), bytes: 9000)
        // A cache folder which is itself a link is skipped.
        try! FileManager.default.createDirectory(at: root.appendingPathComponent(".cache/pip"), withIntermediateDirectories: true)
        try! FileManager.default.createSymbolicLink(at: root.appendingPathComponent(".cache/pip/http-v2"), withDestinationURL: outside.deletingLastPathComponent())
        write(root.appendingPathComponent("Downloads/kucuk.zip"))
        let big = root.appendingPathComponent("Downloads/büyük film.mov")
        write(big, bytes: 260_000_000)

        let report = StorageCleanup.scan(home: root, temporary: root.appendingPathComponent("tmp"))
        require(report.caches.map(\.name) == ["npm indirme önbelleği", "Chrome önbelleği"] || report.caches.map(\.name) == ["Chrome önbelleği", "npm indirme önbelleği"],
                "sources: \(report.caches.map(\.name))")
        require(report.largeFiles.map(\.url.lastPathComponent) == ["büyük film.mov"], "large files: \(report.largeFiles.map(\.url.path))")
        require(report.caches.first { $0.bundleID == nil }?.bytes == 3 * 4096, "npm bytes: \(report.caches.map(\.bytes))")

        // One accepted file changes after the scan: it must stay.
        let changed = npm.appendingPathComponent(".gizli")
        write(changed, bytes: 5000)
        let result = StorageCleanup.clean(report.caches, target: .max, home: root) { ["com.google.Chrome"] }
        require(result.removed == 2 && result.skipped == 2, "clean: \(result)")
        let left = Set(FileManager.default.enumerator(at: npm, includingPropertiesForKeys: nil)!.compactMap { ($0 as? URL)?.lastPathComponent })
        require(left.isSuperset(of: ["new", "index-1", ".gizli", "link", "linkdir", "hard"]) && !left.contains("old ğü 1") && !left.contains("icerik"), "left: \(left)")
        require(FileManager.default.fileExists(atPath: outside.path) && FileManager.default.fileExists(atPath: big.path), "a file outside the caches was removed")
        // Below the free-space target nothing is removed.
        write(npm.appendingPathComponent("sha512/again"))
        let again = StorageCleanup.scan(home: root, temporary: root.appendingPathComponent("tmp"))
        require(StorageCleanup.clean(again.caches, target: 0, home: root) { [] }.removed == 0, "cleaned although the target was met")
    }

    @MainActor static func window(home: URL) async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let empty = home.appendingPathComponent(".npm/_cacache/content-v2"), parked = home.appendingPathComponent("parked")
        func panel() -> NSWindow? { NSApp.windows.first { $0.title == "OpenIsland · Depolama" && $0.isVisible } }
        func settle() async throws {
            var last = -1, quiet = 0
            while quiet < 4 { // 0.8 s without a change over 64 KB
                try await Task.sleep(for: .milliseconds(200))
                let now = live(); quiet = abs(now - last) < 65_536 ? quiet + 1 : 0; last = now
            }
        }
        func cycle() async throws -> (open: Int, closed: Int) {
            StorageCleanupWindow.shared.show()
            require(panel() != nil, "window did not open")
            try await settle(); let open = live()
            weak var content = panel()?.contentViewController
            panel()?.close()
            try await settle()
            require(content == nil, "closed window kept its content")
            return (open, live())
        }
        // Warm the UI frameworks with an empty home, so only what the scan leaves behind is compared.
        _ = try? FileManager.default.moveItem(at: empty, to: parked)
        for _ in 0..<2 { StorageCleanupWindow.shared.show(); try await settle(); panel()?.close(); try await settle() }
        let base = live(), before = footprint().now
        try FileManager.default.moveItem(at: parked, to: empty)
        StorageCleanupWindow.shared.show()
        try await settle()
        let open = live() - base, peak = footprint()
        panel()?.close()
        try await settle()
        let kept = live() - base
        print(String(format: "18 000 files: open +%.1f MB live, closed +%.1f MB live; footprint %.0f before, %.0f open, %.0f peak, %.0f closed",
                     Double(open) / 1_048_576, Double(kept) / 1_048_576, before, peak.now, peak.peak, footprint().now))
        require(kept < 1_048_576, "the closed window still holds \(kept / 1024) KB of the scan")
        require(peak.peak - before < 40, "the scan peaked \(Int(peak.peak - before)) MB above the open app")
        // Closing in the middle of a scan and reopening must show a complete new scan, not a cancelled one.
        for _ in 0..<3 { StorageCleanupWindow.shared.show(); try await Task.sleep(for: .milliseconds(15)); panel()?.close() }
        let cycles = try await cycle()
        require(cycles.open - base > open / 2, "reopening after an interrupted scan showed \((cycles.open - base) / 1024) KB instead of \(open / 1024) KB")
        require(cycles.closed - base < 1_048_576, "repeated opening leaked \((cycles.closed - base) / 1024) KB")
    }
}
