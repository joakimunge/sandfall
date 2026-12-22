import AppKit
import ScreenSaver

/// Screen saver view that runs a `SandWorld` and draws it as chunky pixels.
@objc(SandfallView)
final class SandfallView: ScreenSaverView {
    private var world: SandWorld?
    private var bitmap: CGContext?
    private var cellSize: CGFloat = 4

    /// Roughly how many cells wide the world is, whatever the screen size.
    private var targetColumns: CGFloat { isPreview ? 160 : 400 }

    override init?(frame: NSRect, isPreview: Bool) {
        super.init(frame: frame, isPreview: isPreview)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    private func setUp() {
        animationTimeInterval = 1.0 / 60.0
        if !isPreview {
            // Since macOS 14 the host process (legacyScreenSaver) keeps saver views
            // alive and animating after the screen saver is dismissed. Quitting the
            // host on "will stop" is the usual workaround.
            DistributedNotificationCenter.default().addObserver(
                self,
                selector: #selector(screenSaverWillStop(_:)),
                name: Notification.Name("com.apple.screensaver.willstop"),
                object: nil
            )
        }
    }

    @objc private func screenSaverWillStop(_ notification: Notification) {
        exit(0)
    }

    override var hasConfigureSheet: Bool { false }
    override var configureSheet: NSWindow? { nil }

    override func startAnimation() {
        super.startAnimation()
        prepareWorld()
    }

    override func animateOneFrame() {
        prepareWorld()
        guard let world else { return }
        world.step()
        world.render()
        needsDisplay = true
    }

    override func draw(_ rect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        guard let world, let image = bitmap?.makeImage() else {
            ctx.setFillColor(CGColor(red: 11 / 255, green: 14 / 255, blue: 30 / 255, alpha: 1))
            ctx.fill(bounds)
            return
        }
        ctx.interpolationQuality = .none
        // Anchored to the bottom so the floor sits on the screen edge; any
        // fractional overflow is clipped at the top.
        ctx.draw(image, in: CGRect(
            x: 0,
            y: 0,
            width: CGFloat(world.width) * cellSize,
            height: CGFloat(world.height) * cellSize
        ))
    }

    /// Creates the world on first use and again whenever the view changes size.
    private func prepareWorld() {
        let size = bounds.size
        guard size.width >= 1, size.height >= 1 else { return }
        let cell = max(1, (size.width / targetColumns).rounded())
        let columns = Int((size.width / cell).rounded(.up))
        let rows = Int((size.height / cell).rounded(.up))
        if let world, world.width == columns, world.height == rows { return }

        bitmap = nil
        let newWorld = SandWorld(width: columns, height: rows, seed: UInt64.random(in: 1...UInt64.max))
        world = newWorld
        cellSize = cell
        bitmap = SandfallView.makeBitmap(for: newWorld)
    }

    static func makeBitmap(for world: SandWorld) -> CGContext? {
        CGContext(
            data: world.pixels,
            width: world.width,
            height: world.height,
            bitsPerComponent: 8,
            bytesPerRow: world.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )
    }
}
