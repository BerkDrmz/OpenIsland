import AppKit
import SwiftUI

@MainActor
final class StorageCleanupWindow: NSObject, NSWindowDelegate {
    static let shared = StorageCleanupWindow()
    private var window: NSWindow?
    private let model = StorageCleanupModel()

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
        } else {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 530, height: 520),
                                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            panel.title = "OpenIsland · Depolama"
            panel.minSize = NSSize(width: 480, height: 420)
            panel.contentViewController = NSHostingController(rootView: StorageCleanupView(model: model))
            panel.isReleasedWhenClosed = false
            panel.delegate = self
            panel.center()
            panel.makeKeyAndOrderFront(nil)
            window = panel
            model.open()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Pencere ve tarama sonucu kapanınca bırakılır; on binlerce dosyanın listesi uygulama açık kaldıkça bellekte durmaz.
    func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil
        window = nil
        model.close()
    }
}

@MainActor
@Observable
private final class StorageCleanupModel {
    var report: StorageCleanup.Report?
    var status: String?
    var busy = false
    var runningApps: Set<String> = []
    @ObservationIgnored private var isOpen = false
    @ObservationIgnored private var scanTask: Task<StorageCleanup.Report, Never>?

    var cleanableCaches: [StorageCleanup.Cache] {
        report?.caches.filter { cache in
            cache.bundleID.map { !runningApps.contains($0) } ?? true
        } ?? []
    }

    func open() {
        isOpen = true
        scan()
    }

    /// Süren tarama durur. Onaylanmış temizlik veya arşivleme yarıda kesilmez; yalnız sonucu tutulmaz.
    func close() {
        isOpen = false
        report = nil
        status = nil
        runningApps = []
        guard let scanTask else { return }
        scanTask.cancel()
        self.scanTask = nil
        busy = false
    }

    func scan() { scan(status: nil) }

    private func scan(status message: String?) {
        guard !busy, isOpen else { return }
        busy = true
        status = message
        let task = Task.detached(priority: .utility) { StorageCleanup.scan() }
        scanTask = task
        Task {
            let result = await task.value
            guard scanTask == task else { return } // pencere kapandı; belki yeniden açılıp yeni tarama başladı
            scanTask = nil
            report = result
            runningApps = Self.runningBundleIDs()
            busy = false
        }
    }

    /// Dosyaları değiştiren iş bitti: pencere açıksa liste yenilenir.
    private func finished(_ message: String) {
        busy = false
        scan(status: message)
    }

    func clean() {
        guard !busy else { return }
        let caches = cleanableCaches
        busy = true
        status = nil
        Task {
            let result = await Task.detached(priority: .utility) {
                StorageCleanup.clean(caches, runningBundleIDs: Self.runningBundleIDs)
            }.value
            let available = result.available.map { " Şu an \(Self.bytes($0)) boş." } ?? ""
            let skipped = result.skipped == 0 ? "" : " \(result.skipped) dosya atlandı."
            finished("\(result.removed) önbellek dosyası temizlendi.\(skipped)\(available)")
        }
    }

    func archive(_ file: StorageCleanup.Item) {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.title = "Harici diskte arşiv klasörü seç"
        panel.message = "Doğrulanan kopya seçili klasöre taşınacak."
        panel.prompt = "Arşivle"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        busy = true
        status = "\(file.url.lastPathComponent) arşivleniyor…"
        Task {
            finished(await Task.detached(priority: .utility) {
                do {
                    try StorageCleanup.archive(file, to: directory)
                    return "\(file.url.lastPathComponent) harici diske taşındı."
                } catch {
                    return error.localizedDescription
                }
            }.value)
        }
    }

    nonisolated private static func runningBundleIDs() -> Set<String> {
        Set(["com.google.Chrome", "com.microsoft.VSCode"].filter {
            !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
        })
    }

    static func bytes(_ amount: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: amount, countStyle: .decimal)
    }
}

private struct StorageCleanupView: View {
    let model: StorageCleanupModel
    @State private var confirm = false
    private let target = StorageCleanup.target

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let available = model.report?.available {
                Text("\(StorageCleanupModel.bytes(available)) boş").font(.title.bold())
                ProgressView(value: min(max(Double(available) / Double(target), 0), 1))
                    .accessibilityLabel("100 GB boş alan hedefine ilerleme")
                Text(available >= target ? "100 GB hedefi karşılandı." :
                        "100 GB hedefine \(StorageCleanupModel.bytes(target - available)) kaldı.")
                    .foregroundStyle(.secondary)
            } else {
                Text("Dahili disk").font(.title.bold())
                Text(model.busy ? "Depolama taranıyor…" : "Boş alan okunamadı.")
                    .foregroundStyle(.secondary)
            }

            List {
                Section("Yeniden indirilebilen önbellekler") {
                    if model.report?.caches.isEmpty == true {
                        Text("İki günden eski uygun önbellek bulunamadı.").foregroundStyle(.secondary)
                    }
                    ForEach(model.report?.caches ?? []) { cache in
                        HStack {
                            Text(cache.name)
                            Spacer()
                            if let id = cache.bundleID, model.runningApps.contains(id) {
                                Text("Uygulamayı kapat ve yenile").foregroundStyle(.secondary)
                            }
                            Text(StorageCleanupModel.bytes(cache.bytes)).monospacedDigit()
                        }
                    }
                }
                Section("Finder’da incelenebilecek büyük dosyalar") {
                    if model.report?.largeFiles.isEmpty == true {
                        Text("Taranan klasörlerin üst düzeyinde 250 MB üzeri dosya bulunamadı.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(model.report?.largeFiles ?? []) { file in
                        HStack {
                            Text(file.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(StorageCleanupModel.bytes(file.bytes)).monospacedDigit()
                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([file.url])
                            } label: {
                                Image(systemName: "arrow.up.forward.square")
                            }
                            .buttonStyle(.borderless)
                            .help("Finder’da göster")
                            .accessibilityLabel("\(file.url.lastPathComponent) Finder’da göster")
                            Button("Arşivle…") { model.archive(file) }
                                .buttonStyle(.borderless)
                                .disabled(model.busy)
                        }
                    }
                }
            }
            if let status = model.status { Text(status).font(.callout) }
            HStack {
                Button("Çöp Kutusu") { NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")) }
                if model.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Yenile", action: model.scan).disabled(model.busy)
                Button("Önbellekleri Temizle") { confirm = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.busy || model.cleanableCaches.isEmpty || (model.report?.available ?? target) >= target)
            }
        }
        .padding(20)
        .alert("Önbellekler temizlensin mi?", isPresented: $confirm) {
            Button("Vazgeç", role: .cancel) {}
            Button("Temizle", role: .destructive, action: model.clean)
        } message: {
            Text("Uygun önbellekler kalıcı olarak silinir ve gerektiğinde tekrar indirilir. Temizlik 100 GB boş alana ulaşıldığında durur.")
        }
    }
}
