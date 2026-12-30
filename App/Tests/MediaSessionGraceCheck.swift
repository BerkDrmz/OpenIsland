import AppKit
import IslandCore

/// Sarmada "Şimdi Çalıyor" bilgisini bir an silen oynatıcılar (Chrome'daki canlı yayın, 31 Aralık 2026 kaydı:
/// her sarmada `payload: null`, 0,5–1,7 sn sonra aynı başlık) adanın medya kanadını kapatıp açmamalı. Gerçek
/// `MediaController` ve `IslandMachine` kullanılır; kaynak yalnız bu sürece ait bir sahte kaynaktır (oynatıcı yok).
@main @MainActor struct MediaSessionGraceCheck {
    static var failures: [String] = []
    static var checks = 0
    static func check(_ ok: Bool, _ name: String) { checks += 1; if !ok { failures.append(name); print("FAIL \(name)") } }

    static func main() async {
        _ = NSApplication.shared
        let source = GraceSource()
        let media = MediaController(testSource: source)
        media.sessionEndGrace = .milliseconds(400)
        var machine = IslandMachine()
        var sessionEnds = 0, playbackChanges: [Bool] = [], trackNotices = 0, phases: [IslandPhase] = []
        func record() { if phases.last != machine.phase { phases.append(machine.phase) } }
        media.onSessionEnd = { sessionEnds += 1; machine.send(.mediaSessionEnded); record() }
        media.onPlaybackChange = { playing in playbackChanges.append(playing); machine.send(.mediaPlaybackChanged(isPlaying: playing)); record() }
        media.onTrackChange = { _ in trackNotices += 1 }

        source.publish(title: "NOW İzle", elapsed: 12_242_538)
        check(machine.phase == .compact(.media), "playing stream shows the media wing")
        playbackChanges.removeAll(); phases = [machine.phase]

        // Kayıttaki gibi: boş bilgi, ~0,5 sn sonra aynı yayın; arka arkaya birkaç sarma.
        for step in 0..<4 {
            source.clear()
            check(media.nowPlaying?.title == "NOW İzle", "seek \(step): last info is kept while the player is silent")
            try? await Task.sleep(for: .milliseconds(150))
            source.publish(title: "NOW İzle", elapsed: 12_242_538 + Double(step) * 10)
            try? await Task.sleep(for: .milliseconds(60))
        }
        try? await Task.sleep(for: .milliseconds(600)) // bekleyen bir bitiş görevi yanlışlıkla çalışmasın
        check(sessionEnds == 0, "seek gaps do not end the media session (ends=\(sessionEnds))")
        check(playbackChanges.isEmpty, "seek gaps do not toggle playback (\(playbackChanges))")
        check(trackNotices == 0, "same title after a gap does not raise a track notice (\(trackNotices))")
        check(phases == [.compact(.media)], "island stays on the media wing (\(phases))")

        // Oynatıcı gerçekten kapandı: süre dolunca oturum biter, kanat kalkar.
        source.clear()
        try? await Task.sleep(for: .milliseconds(200))
        check(sessionEnds == 0 && media.nowPlaying != nil, "session survives within the grace period")
        try? await Task.sleep(for: .milliseconds(500))
        check(sessionEnds == 1 && media.nowPlaying == nil, "a lasting silence ends the session once (ends=\(sessionEnds))")
        check(machine.phase == .idle, "media wing leaves after the player stops (\(machine.phase))")

        // Boşluktan sonra farklı bir parça gelirse gerçek parça değişimi olarak bildirilir.
        source.publish(title: "Bölüm 7", elapsed: 0)
        source.clear()
        try? await Task.sleep(for: .milliseconds(100))
        source.publish(title: "Bölüm 8", elapsed: 0)
        check(trackNotices == 1, "a different title after a gap is still a track change (\(trackNotices))")
        media.stop()

        print("\(checks) checks, \(failures.count) failures")
        exit(failures.isEmpty ? 0 : 1)
    }
}

@MainActor private final class GraceSource: MediaSource {
    let id = "openisland.grace-fixture"
    let isSystemWide = true
    var onUpdate: ((NowPlayingInfo?) -> Void)?
    func start() {}
    func stop() {}
    func perform(_ command: MediaCommand) {}
    func seek(to time: TimeInterval) async -> Bool { true }
    func publish(title: String, elapsed: Double) {
        onUpdate?(NowPlayingInfo(title: title, artist: "", album: "", duration: 0, elapsed: elapsed, timestamp: Date(),
                                 playbackRate: 1, isPlaying: true, artworkData: nil, bundleIdentifier: "com.google.Chrome"))
    }
    func clear() { onUpdate?(nil) }
}
