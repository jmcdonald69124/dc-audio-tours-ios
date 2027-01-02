import SwiftUI
import UIKit

/// The ink-and-watercolor landmark drawings bundled in `Content/Drawings` (shared with the website).
/// `.full` is 1200×800, `.thumb` 480×320. WebP decodes natively on iOS 14+.
enum Drawings {
    enum Size { case full, thumb }

    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 80
        return cache
    }()

    static func image(_ name: String, _ size: Size) -> UIImage? {
        let file = size == .thumb ? "\(name)-480" : name
        if let hit = cache.object(forKey: file as NSString) { return hit }
        guard let url = Bundle.main.url(forResource: file, withExtension: "webp", subdirectory: "Content/Drawings"),
              let image = UIImage(contentsOfFile: url.path) else { return nil }
        cache.setObject(image, forKey: file as NSString)
        return image
    }
}

/// A framed drawing: paper-toned card, soft rounded corners, hairline border. Draws nothing when there is no drawing.
/// Decorative — the stop or tour name is always next to it — so it is hidden from VoiceOver.
struct Drawing: View {
    let name: String?
    var size: Drawings.Size = .full
    var cornerRadius: CGFloat = 14

    var body: some View {
        if let name, let image = Drawings.image(name, size) {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            Color(hex: 0xF4EFE6)
                .aspectRatio(3 / 2, contentMode: .fit)
                .overlay { Image(uiImage: image).resizable().scaledToFill() }
                .clipShape(shape)
                .overlay { shape.strokeBorder(Ed.border, lineWidth: 1) }
                .shadow(color: .black.opacity(size == .full ? 0.18 : 0), radius: 18, y: 12)
                .accessibilityHidden(true)
        }
    }
}

/// Small framed drawing for list rows (tour index, stop timeline).
struct DrawingThumb: View {
    let name: String
    var width: CGFloat = 64

    var body: some View {
        Drawing(name: name, size: .thumb, cornerRadius: 8)
            .frame(width: width, height: width * 2 / 3)
    }
}

/// The drawing washed faintly behind a dark hero band, fading in from the right so the title stays readable.
struct HeroDrawingWash: View {
    let name: String?

    var body: some View {
        if let name, let image = Drawings.image(name, .full) {
            Color.clear
                .overlay { Image(uiImage: image).resizable().scaledToFill() }
                .clipped()
                .opacity(0.34)
                .saturation(0.85)
                .mask(LinearGradient(colors: [.clear, .black], startPoint: UnitPoint(x: 0.12, y: 0.45), endPoint: UnitPoint(x: 0.85, y: 0.55)))
                .accessibilityHidden(true)
        }
    }
}
