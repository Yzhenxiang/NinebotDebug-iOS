import UIKit

/// Port of `com.reawork.tftpatcher.ColorWheelView`.
///
/// Android builds a 256×256 HSV bitmap lazily (`BITMAP_SIZE`), draws it into a
/// square that is inset by 8dp, strokes a 1dp ring with `Color.rgb(78, 84, 98)`
/// and paints a black 7dp marker with a white inner stroke on top. Touches map
/// the pointer to polar coordinates and emit one colour per movement, exactly
/// like `updateFromTouch`/`emitColor` do there.
/// `UIControl` (a `UIView` subclass) is used instead of a bare `UIView` because
/// the ported API emits `sendActions(for: .valueChanged)`, which only
/// `UIControl` provides; that is the UIKit counterpart of the Java
/// `OnColorChangedListener`.
final class ColorWheelView: UIControl {

    // MARK: - Geometry (straight from the Java constants)

    private enum BitmapMetrics {
        static let side: Int = 256
        static let sideCG: CGFloat = 256
        /// `BITMAP_SIZE / 2f - 1f` in Java.
        static let radius: CGFloat = 127
    }

    private enum MarkerMetrics {
        /// `dp(7)` in Java: radius of both marker strokes.
        static let radius: CGFloat = 7
        /// `dp(4)` black outer stroke.
        static let outerStroke: CGFloat = 4
        /// `dp(2)` white inner stroke.
        static let innerStroke: CGFloat = 2
    }

    /// Inset Java applies to the drawn wheel (`size = min(w, h) - dp(8)`).
    private static let preferredSide: CGFloat = 230

    // MARK: - Public state

    /// Hue in degrees, 0..<360. Default 335 to match the Java field.
    var hue: CGFloat = 335 {
        didSet {
            let wrapped = hue.truncatingRemainder(dividingBy: 360)
            hue = wrapped < 0 ? wrapped + 360 : wrapped
            setNeedsDisplay()
        }
    }

    /// Saturation 0...1. Default 0.75 to match the Java field.
    var saturation: CGFloat = 0.75 {
        didSet {
            saturation = ColorWheelView.clamp01(saturation)
            setNeedsDisplay()
        }
    }

    /// Value/brightness 0...1. Default 1 to match the Java field.
    var brightness: CGFloat = 1 {
        didSet {
            brightness = ColorWheelView.clamp01(brightness)
            setNeedsDisplay()
        }
    }

    var selectedColor: UIColor {
        UIColor(hue: hue / 360, saturation: saturation, brightness: brightness, alpha: 1)
    }

    // MARK: - Cached wheel image

    /// `ensureBitmap()` counterpart: built once, then reused for every draw.
    private lazy var wheelImage: CGImage? = ColorWheelView.makeWheelImage()

    // MARK: - Init

    override init(frame: CGRect) {
        super.init(frame: frame)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        backgroundColor = .clear
        isOpaque = false
        isMultipleTouchEnabled = false
        contentMode = .redraw
        // `setContentDescription("RGB 色轮")` in Java.
        isAccessibilityElement = true
        accessibilityLabel = "RGB 色轮"
        accessibilityTraits = .adjustable
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: Self.preferredSide, height: Self.preferredSide)
    }

    // MARK: - API (mirrors setColor / setBrightness / getSelectedColor)

    /// Java: `setColor(int color, boolean notify)`.
    func setColor(_ color: UIColor, notify: Bool) {
        var h: CGFloat = 0
        var s: CGFloat = 0
        var v: CGFloat = 0
        var a: CGFloat = 0
        guard color.getHue(&h, saturation: &s, brightness: &v, alpha: &a) else { return }
        hue = h * 360
        saturation = s
        brightness = v
        setNeedsDisplay()
        if notify {
            sendActions(for: .valueChanged)
        }
    }

    /// Java: `setBrightness(float brightness, boolean notify)`.
    func setBrightness(_ value: CGFloat, notify: Bool) {
        brightness = value
        setNeedsDisplay()
        if notify {
            sendActions(for: .valueChanged)
        }
    }

    // MARK: - Drawing

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let side = min(bounds.width, bounds.height)
        guard side > 0 else { return }

        let wheelRect = CGRect(
            x: (bounds.width - side) / 2,
            y: (bounds.height - side) / 2,
            width: side,
            height: side
        )

        if let wheelImage = wheelImage {
            context.draw(wheelImage, in: wheelRect)
        }

        // 1pt edge ring, `Color.rgb(78, 84, 98)`.
        context.setStrokeColor(Palette.wheelEdge.cgColor)
        context.setLineWidth(1)
        context.strokeEllipse(in: wheelRect.insetBy(dx: 0.5, dy: 0.5))

        drawMarker(in: wheelRect, context: context)
    }

    private func drawMarker(in wheelRect: CGRect, context: CGContext) {
        let center = CGPoint(x: wheelRect.midX, y: wheelRect.midY)
        let angle = hue * CGFloat.pi / 180
        let markerDistance = (wheelRect.width / 2) * saturation
        let markerCenter = CGPoint(
            x: center.x + cos(angle) * markerDistance,
            y: center.y + sin(angle) * markerDistance
        )
        let markerRect = CGRect(
            x: markerCenter.x - MarkerMetrics.radius,
            y: markerCenter.y - MarkerMetrics.radius,
            width: MarkerMetrics.radius * 2,
            height: MarkerMetrics.radius * 2
        )

        // Java draws the black stroke first, then the white one on the same circle.
        context.setStrokeColor(UIColor.black.cgColor)
        context.setLineWidth(MarkerMetrics.outerStroke)
        context.strokeEllipse(in: markerRect)

        context.setStrokeColor(UIColor.white.cgColor)
        context.setLineWidth(MarkerMetrics.innerStroke)
        context.strokeEllipse(in: markerRect)
    }

    // MARK: - Touch (Java's onTouchEvent)

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isEnabled, let touch = touches.first else { return }
        updateFromTouch(touch.location(in: self))
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isEnabled, let touch = touches.first else { return }
        updateFromTouch(touch.location(in: self))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isEnabled, let touch = touches.first else { return }
        updateFromTouch(touch.location(in: self))
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        // Java only calls requestDisallowInterceptTouchEvent(false) here; UIKit
        // needs no equivalent because this view never claims the parent's touches.
    }

    /// Java: `updateFromTouch(float x, float y)`.
    private func updateFromTouch(_ point: CGPoint) {
        let radius = min(bounds.width, bounds.height) / 2 - 4
        let dx = point.x - bounds.width / 2
        let dy = point.y - bounds.height / 2
        let distance = sqrt(dx * dx + dy * dy)
        saturation = ColorWheelView.clamp01(distance / max(1, radius))
        let degrees = atan2(dy, dx) * 180 / CGFloat.pi
        hue = (degrees + 360).truncatingRemainder(dividingBy: 360)
        setNeedsDisplay()
        sendActions(for: .valueChanged)
    }

    // MARK: - Bitmap construction (Java's ensureBitmap)

    private static func makeWheelImage() -> CGImage? {
        let side = BitmapMetrics.side
        let center = BitmapMetrics.sideCG / 2
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let radius = BitmapMetrics.radius

        for y in 0..<side {
            let dy = CGFloat(y) + 0.5 - center
            let rowOffset = y * side * 4
            for x in 0..<side {
                let dx = CGFloat(x) + 0.5 - center
                let distance = sqrt(dx * dx + dy * dy)
                guard distance <= radius else { continue }

                let angle = atan2(dy, dx) * 180 / CGFloat.pi
                let hue = (angle + 360).truncatingRemainder(dividingBy: 360)
                let saturation = min(1, distance / radius)
                let rgb = hsvToRGB(hue: hue, saturation: saturation, value: 1)
                let offset = rowOffset + x * 4
                pixels[offset] = rgb.0
                pixels[offset + 1] = rgb.1
                pixels[offset + 2] = rgb.2
                pixels[offset + 3] = 255
            }
        }

        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: side,
            height: side,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    /// `Color.HSVToColor` equivalent, hue in degrees, saturation/value 0...1.
    private static func hsvToRGB(
        hue: CGFloat,
        saturation: CGFloat,
        value: CGFloat
    ) -> (UInt8, UInt8, UInt8) {
        let sector = hue / 60
        let index = Int(sector) % 6
        let fraction = sector - CGFloat(Int(sector))
        let p = value * (1 - saturation)
        let q = value * (1 - saturation * fraction)
        let t = value * (1 - saturation * (1 - fraction))

        let channels: (CGFloat, CGFloat, CGFloat)
        switch index {
        case 0: channels = (value, t, p)
        case 1: channels = (q, value, p)
        case 2: channels = (p, value, t)
        case 3: channels = (p, q, value)
        case 4: channels = (t, p, value)
        default: channels = (value, p, q)
        }

        func byte(_ channel: CGFloat) -> UInt8 {
            UInt8(max(0, min(255, (channel * 255).rounded())))
        }

        return (byte(channels.0), byte(channels.1), byte(channels.2))
    }

    private static func clamp01(_ value: CGFloat) -> CGFloat {
        max(0, min(1, value))
    }
}
