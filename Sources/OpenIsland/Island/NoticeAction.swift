import AppKit
import IslandCore

/// Bildirimin kendi işini tek dokunuşla yapan düğmeleri: ilki asıl iş, ikincisi sessiz seçenek.
enum NoticeAction: Equatable {
    case joinMeeting(URL)
    case showMeeting
    case snoozeMeeting
    case reveal(URL)
    case shelve(URL)
    case extendFocus
    case finishFocus

    static let focusExtensionMinutes = 5

    var title: String {
        switch self {
        case .joinMeeting: "Katıl"
        case .showMeeting: "Takvimde aç"
        case .snoozeMeeting: "Sonra"
        case .reveal: "Göster"
        case .shelve: "Rafa koy"
        case .extendFocus: "\(Self.focusExtensionMinutes) dk daha"
        case .finishFocus: "Bitir"
        }
    }

    var hint: String {
        switch self {
        case .joinMeeting(let url): url.host.map { "\($0) bağlantısını açar" } ?? "Toplantı bağlantısını açar"
        case .showMeeting: "Etkinliği Takvim'de gösterir"
        case .snoozeMeeting: "Başlamadan 1 dakika önce yeniden hatırlatır"
        case .reveal: "Dosyayı Finder'da gösterir"
        case .shelve: "Dosyayı Raf'a ekler"
        case .extendFocus: "Zamanlayıcıyı \(Self.focusExtensionMinutes) dakika daha çalıştırır"
        case .finishFocus: "Bildirimi kapatır"
        }
    }

    static func actions(for notice: IslandNotice) -> [NoticeAction] {
        switch notice {
        case .meeting(_, _, let url): [url.map(NoticeAction.joinMeeting) ?? .showMeeting, .snoozeMeeting]
        case .transferFinished(_, let url?): [.reveal(url), .shelve(url)]
        case .timerFinished: [.extendFocus, .finishFocus]
        default: []
        }
    }
}

extension AppEnvironment {
    func perform(_ action: NoticeAction) {
        switch action {
        case .joinMeeting(let url): AppHandoff.open(url)
        case .showMeeting: if let event = calendar.lastReminded { calendar.open(event) }
        case .snoozeMeeting: if let event = calendar.lastReminded { calendar.snooze(event) }
        case .reveal(let url):
            // Dosya bu arada taşındıysa en azından indiği klasör açılır.
            if FileManager.default.fileExists(atPath: url.path) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            else { NSWorkspace.shared.open(url.deletingLastPathComponent()) }
        case .shelve(let url):
            guard FileManager.default.fileExists(atPath: url.path) else { NSSound.beep(); break }
            shelf.add(url, temporary: false)
        case .extendFocus: focusTimer.extend(byMinutes: NoticeAction.focusExtensionMinutes)
        case .finishFocus: break
        }
        onNoticeHandled?()
    }
}
