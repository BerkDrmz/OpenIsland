import Foundation
import IslandCore
import SwiftUI

/// Donanım çentiğinin sıvı gibi uzayan devamı.
///
/// - Gövdenin alt köşeleri Apple'ın **sürekli eğrilik** (squircle) köşeleridir
///   (`UnevenRoundedRectangle(style: .continuous)`); dairesel yay değil.
/// - `notch` stilinde gövde, `topRadius` kadar içeriden başlar; üst köşelerde dışa kıvrım yoktur (31 Aralık 2026).
/// - Boyut ve iki yarıçap aynı yay ile animasyonlanır; köşeler hiçbir karede kopmaz.
struct IslandShape: InsettableShape {
    var style: IslandStyle
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    var insetAmount: CGFloat = 0

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set {
            topRadius = newValue.first
            bottomRadius = newValue.second
        }
    }

    func inset(by amount: CGFloat) -> IslandShape {
        var shape = self
        shape.insetAmount += amount
        return shape
    }

    func path(in rect: CGRect) -> Path {
        let rect = rect.insetBy(dx: insetAmount, dy: insetAmount)
        guard rect.width > 0, rect.height > 0 else { return Path() }

        switch style {
        case .pill:
            let radius = max(min(bottomRadius - insetAmount, rect.height / 2), 0)
            return Path(roundedRect: rect, cornerRadius: radius, style: .continuous)

        case .notch:
            let flare = max(min(topRadius, rect.width / 4), 0)
            let body = CGRect(x: rect.minX + flare, y: rect.minY, width: rect.width - flare * 2, height: rect.height)
            let radius = max(min(bottomRadius - insetAmount, body.height, body.width / 2), 0)
            let bodyPath = UnevenRoundedRectangle(
                topLeadingRadius: 0, bottomLeadingRadius: radius,
                bottomTrailingRadius: radius, topTrailingRadius: 0,
                style: .continuous
            ).path(in: body)

            // 31 Aralık 2026: üst köşelerdeki dışa kıvrık "kulaklar" kaldırıldı (kullanıcı isteği). Gövde aynı yerde ve aynı
            // boyutta kalır (`bodyInset`, içerik ve fare alanı değişmez); yanlar üst kenara düz iner.
            return bodyPath
        }
    }
}

/// Adanın fiziksel gövdesi: opak #000000 dolgu + yalnızca yükseldiğinde görünen iki katmanlı gölge.
///
/// Notch stilinde hiçbir görünüm yükseltilmez (Revizyon 18): açık ada da çentiğin gölgesiz devamıdır. Gölge
/// yalnızca pill (yüzen kapsül) içindir; notch'ta bir gün kullanılırsa diye **fiziksel çentik bandına** (menü
/// çubuğu yüksekliği) düşmeyecek şekilde maskelenir. Siyah dolgunun kendisi maskelenmez ve opaklığı hiçbir
/// geçişte değişmez.
struct IslandSurface<Surface: InsettableShape>: View {
    let shape: Surface
    let elevation: Double
    /// Notch stilinde çentik yüksekliği; pill stilinde 0 (yüzen kapsül her yönde ayrışabilir).
    var shadowClearance: CGFloat = 0

    /// Gölgenin çizilebildiği pay (ortam gölgesi yarıçapı + ofset).
    private static var bleed: CGFloat { 40 }

    var body: some View {
        ZStack {
            // Yükseltilmeyen notch'ta bu gölge alt ağacı görünmez; shape yolunu her kare yeniden üretme.
            if elevation > 0 {
                let shadowView = shape
                    .fill(IslandPalette.surface)
                    .shadow(color: .black.opacity(IslandElevation.contactOpacity * elevation),
                            radius: IslandElevation.contactRadius, y: IslandElevation.contactOffset)
                    .shadow(color: .black.opacity(IslandElevation.ambientOpacity * elevation),
                            radius: IslandElevation.ambientRadius, y: IslandElevation.ambientOffset)
                if shadowClearance > 0 {
                    shadowView
                        .padding(Self.bleed)
                        .mask {
                            VStack(spacing: 0) {
                                Color.clear.frame(height: Self.bleed + shadowClearance)
                                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                                    .frame(height: 8)
                                Color.black
                            }
                        }
                        .padding(-Self.bleed)
                } else {
                    shadowView
                }
            }
            shape.fill(IslandPalette.surface)
        }
    }
}

/// Cam kenarında kırılan ışık: 0,5 pt, alta doğru belirginleşen gradyan kontur.
/// Üst kenar ekranın kenarına yapıştığı için orada ışık yok; bu yüzden düz bir "border" gibi görünmez.
struct IslandEdgeHighlight<Surface: InsettableShape>: View {
    let shape: Surface
    let intensity: Double


    var body: some View {
        // Sıfır yoğunlukta konturun görünümü yok; gereksiz stroke/path çizimini atla.
        if intensity > 0 {
            shape
                .strokeBorder(IslandEdgeStyle.gradient, lineWidth: 0.5)
                .opacity(intensity)
                .allowsHitTesting(false)
        }
    }
}

/// Morph the path on a fixed canvas instead of proposing a different size to the content every frame.
/// The underlying path, corner physics and center/top anchor are identical to IslandShape.
struct IslandCanvasShape: InsettableShape {
    var surfaceSize: CGSize
    var shape: IslandShape
    var geometryRecorder: SurfaceGeometryRecorder?
    var recordingTopInset: CGFloat = 0

    func recordingGeometry(_ recorder: SurfaceGeometryRecorder?, topInset: CGFloat) -> Self {
        var result = self
        result.geometryRecorder = recorder
        result.recordingTopInset = topInset
        return result
    }

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(AnimatablePair(surfaceSize.width, surfaceSize.height), shape.animatableData) }
        set {
            surfaceSize = CGSize(width: newValue.first.first, height: newValue.first.second)
            shape.animatableData = newValue.second
        }
    }

    func inset(by amount: CGFloat) -> Self {
        var result = self
        result.shape = shape.inset(by: amount)
        return result
    }

    func path(in rect: CGRect) -> Path {
        let path = shape.path(in: CGRect(x: rect.midX - surfaceSize.width / 2, y: rect.minY,
                                        width: surfaceSize.width, height: surfaceSize.height))
        // Only the filled surface records its actually evaluated contour. Normal rendering has no sink.
        geometryRecorder?.record(path.boundingRect.offsetBy(dx: 0, dy: recordingTopInset))
        return path
    }
}

private enum IslandEdgeStyle {
    static let gradient = LinearGradient(
        stops: [
            .init(color: .white.opacity(0), location: 0),
            .init(color: .white.opacity(0.05), location: 0.45),
            .init(color: .white.opacity(0.15), location: 1),
        ],
        startPoint: .top, endPoint: .bottom
    )

}

/// Diagnostic-only mailbox: Shape evaluation may run off the main thread; no UI invalidation or task.
final class SurfaceGeometryRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var rect: CGRect?

    func record(_ value: CGRect) {
        lock.lock()
        rect = value
        lock.unlock()
    }

    func latest() -> CGRect? {
        lock.lock()
        defer { lock.unlock() }
        return rect
    }
}
