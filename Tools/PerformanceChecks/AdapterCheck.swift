import Foundation

@main struct AdapterCheck {
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("openisland-adapter-check-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("fake-adapter.pl")
        let count = root.appendingPathComponent("starts")
        // The framework argument becomes a private marker path in this minimal test publisher.
        try "open my $f, '>>', $ARGV[0] or die; print $f \"start\\n\"; close $f; exit 0;".write(to: script, atomically: true, encoding: .utf8)
        let adapter = MediaRemoteAdapterSource(paths: .init(script: script, library: count))
        adapter.start()
        try await Task.sleep(for: .milliseconds(400)) // process exits and schedules 2-second recovery
        adapter.stop()
        try await Task.sleep(for: .seconds(2.3))
        let starts = try String(contentsOf: count, encoding: .utf8).split(separator: "\n")
        precondition(starts.count == 1, "A stopped adapter restarted in the background")
        adapter.start()
        try await Task.sleep(for: .milliseconds(300))
        adapter.stop()
        let final = try String(contentsOf: count, encoding: .utf8).split(separator: "\n")
        precondition(final.count == 2, "Explicit restart failed")
        // Incremental lines: fields are merged, artwork survives position updates, null clears.
        let stream = root.appendingPathComponent("stream.pl")
        try """
        $| = 1;
        print '{"type":"data","diff":false,"payload":{"title":"A","playing":true,"playbackRate":0,"artworkData":"AQID","bundleIdentifier":"x.helper","parentApplicationBundleIdentifier":"x"}}', "\\n";
        print '{"type":"data","diff":true,"payload":{"elapsedTime":12.5,"artist":"B"}}', "\\n";
        print '{"type":"data","diff":true,"payload":{"artworkData":null,"playing":false}}', "\\n";
        print '{"type":"data","diff":false,"payload":null}', "\\n";
        sleep 5;
        """.write(to: stream, atomically: true, encoding: .utf8)
        let reader = MediaRemoteAdapterSource(paths: .init(script: stream, library: count))
        var received: [NowPlayingInfo?] = []
        reader.onUpdate = { received.append($0) }
        reader.start()
        for _ in 0..<200 where received.count < 4 { try await Task.sleep(for: .milliseconds(10)) }
        reader.stop()
        precondition(received.count == 4)
        precondition(received[0]?.artworkData == Data([1, 2, 3]) && received[0]?.playbackRate == 1 && received[0]?.bundleIdentifier == "x")
        precondition(received[1]?.artworkData == Data([1, 2, 3]) && received[1]?.elapsed == 12.5 && received[1]?.artist == "B")
        precondition(received[2]?.artworkData == nil && received[2]?.isPlaying == false && received[3] == nil)
        print("PASS: media bridge lines merge; artwork decoded once and kept; null clears")
        print("PASS: real adapter process exit → pending restart → stop cancels recovery; explicit restart still works")
    }
}
