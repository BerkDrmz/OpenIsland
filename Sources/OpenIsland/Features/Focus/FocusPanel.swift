import AppKit
import IslandCore
import SwiftUI

/// Odak zamanlayıcısı: dururken dakika çarkı ve "Başlat", çalışırken geri sayım, "İptal" ve "Duraklat" (AppKit
/// `FocusPanelView` ile aynı tasarım). Kısa/uzun mola yok.
struct FocusPanel: View {
    let timer: FocusTimer
    private typealias F = IslandLayoutEngine.Focus

    var body: some View {
        let idle = timer.runState == .idle
        HStack(spacing: F.buttonSpacing) {
            if idle {
                HStack(spacing: IslandSpacing.s) {
                    MinuteWheel(timer: timer).frame(width: F.wheelWidth, height: F.height)
                    Text("dk odak").font(.system(size: 13, weight: .medium)).foregroundStyle(IslandPalette.secondary)
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    TimelineView(PausablePeriodicSchedule(anchor: anchor, interval: 1, isPaused: !timer.isRunning)) { context in
                        Text(timer.remaining(at: context.date).rounded(.up).clockString)
                            .font(.system(size: 36, weight: .light)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                    Text(detail).font(IslandType.caption).foregroundStyle(IslandPalette.secondary)
                }
            }
            Spacer(minLength: 0)
            if !idle {
                CircleTextButton(title: "İptal", tint: nil, action: timer.reset)
                    .frame(width: F.ringSize, height: F.ringSize)
            }
            ZStack {
                if !idle {
                    TimeProgressView(style: .ring(lineWidth: 2.5), timing: timer.progressTiming, tint: NSColor(FocusTimer.tint),
                                     track: .white.withAlphaComponent(0.14))
                }
                CircleTextButton(title: idle ? "Başlat" : timer.isRunning ? "Duraklat" : "Sürdür",
                                 tint: timer.isRunning ? .orange : .green, action: timer.toggle)
                    .frame(width: F.buttonSize, height: F.buttonSize)
            }
            .frame(width: F.ringSize, height: F.ringSize)
        }
        .frame(width: F.width, height: F.height)
    }

    private var anchor: Date { if case .running(let end) = timer.runState { end } else { .now } }

    private var detail: String {
        if case .running(let end) = timer.runState { return "Bitiş \(end.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))" }
        return "Duraklatıldı"
    }
}

private struct CircleTextButton: View {
    let title: String
    let tint: Color?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint ?? .white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Circle().fill((tint ?? .white).opacity(tint == nil ? 0.16 : 0.22)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}

/// Paylaşılan AppKit dakika çarkı (`FocusMinuteWheel`).
private struct MinuteWheel: NSViewRepresentable {
    let timer: FocusTimer

    func makeNSView(context: Context) -> FocusMinuteWheel {
        let wheel = FocusMinuteWheel(value: Int(timer.minutes), range: FocusTimer.minuteRange,
                                     rowHeight: IslandLayoutEngine.Focus.wheelRowHeight)
        wheel.onCommit = { [timer] in timer.setMinutes(Double($0)) }
        return wheel
    }

    func updateNSView(_ wheel: FocusMinuteWheel, context: Context) { wheel.set(value: Int(timer.minutes)) }
}

/// Apple Anımsatıcılar listesi: bugün ve gecikmiş olanlar, tek tıkla tamamla, satır içi ekle.
/// İzin yoksa yalnızca "Erişim ver" gösterir; adanın geri kalanını etkilemez.
struct RemindersList: View {
    let reminders: RemindersService
    let limit: Int
    @State private var draft = ""
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    var body: some View {
        VStack(alignment: .leading, spacing: IslandSpacing.xs) {
            if !reminders.hasAccess {
                Text("Bugünkü anımsatıcılarınızı görmek için erişim verin.")
                    .font(IslandType.caption).foregroundStyle(IslandPalette.secondary)
                Button("Erişim ver", action: reminders.requestAccess)
                    .buttonStyle(.plain).font(IslandType.caption2)
            } else {
                if reminders.items.isEmpty {
                    Button(action: reminders.openApp) {
                        Text("Bugün için anımsatıcı yok").font(IslandType.caption).foregroundStyle(IslandPalette.tertiary)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Anımsatıcılar'da aç")
                }
                ForEach(reminders.items.prefix(limit)) { item in
                    HStack(spacing: 6) {
                        Button {
                            withAnimation(IslandMotion.control) { reminders.complete(item) }
                        } label: {
                            Image(systemName: "circle")
                                .font(.system(size: 12))
                                .foregroundStyle(item.listColor.map(Color.init(nsColor:)) ?? IslandPalette.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(item.title) tamamlandı olarak işaretle")
                        // Başlığa tıklama → Reminders; daire → tamamla (hızlı işlem adada kalır).
                        Button { reminders.open(item) } label: {
                            Text(item.title).font(IslandType.caption).lineLimit(1).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Anımsatıcılar'da aç")
                        .accessibilityHint("Anımsatıcılar uygulamasında açar")
                        if item.isOverdue {
                            Text(differentiateWithoutColor ? "Gecikti ⚠︎" : "Gecikti")
                                .font(IslandType.caption2).foregroundStyle(.orange)
                        }
                    }
                }
                TextField("Yeni anımsatıcı", text: $draft)
                    .textFieldStyle(.plain)
                    .font(IslandType.caption)
                    .onSubmit {
                        reminders.add(title: draft)
                        draft = ""
                    }
                if let error = reminders.lastError {
                    Text(error).font(IslandType.caption2).foregroundStyle(.orange)
                }
            }
        }
        .onAppear(perform: reminders.beginViewing)
        .onDisappear(perform: reminders.endViewing)
    }
}
