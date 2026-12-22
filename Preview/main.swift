import AppKit
import ImageIO
import ScreenSaver
import UniformTypeIdentifiers

// Preview tool for Sandfall.
//
//   sandfall-preview                      opens a window running the saver
//   sandfall-preview --snapshot out.png   runs the simulation headless and writes PNGs
//       [--width 400] [--height 250] [--steps 3000] [--every 0] [--scale 3] [--seed 1]
//
// With --every N a frame is written every N steps as out-000N.png.

let arguments = CommandLine.arguments

func value(_ flag: String) -> String? {
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

func writePNG(_ world: SandWorld, to path: String, scale: Int) {
    guard let source = SandfallView.makeBitmap(for: world)?.makeImage(),
          let canvas = CGContext(
              data: nil,
              width: world.width * scale,
              height: world.height * scale,
              bitsPerComponent: 8,
              bytesPerRow: 0,
              space: CGColorSpace(name: CGColorSpace.sRGB)!,
              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
          )
    else { fatalError("could not create bitmap") }
    canvas.interpolationQuality = .none
    canvas.draw(source, in: CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height))
    guard let image = canvas.makeImage(),
          let destination = CGImageDestinationCreateWithURL(
              URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil
          )
    else { fatalError("could not write \(path)") }
    CGImageDestinationAddImage(destination, image, nil)
    CGImageDestinationFinalize(destination)
}

if let output = value("--snapshot") {
    let width = Int(value("--width") ?? "") ?? 400
    let height = Int(value("--height") ?? "") ?? 250
    let steps = Int(value("--steps") ?? "") ?? 3000
    let every = Int(value("--every") ?? "") ?? 0
    let scale = Int(value("--scale") ?? "") ?? 3
    let seed = UInt64(value("--seed") ?? "") ?? 1

    let world = SandWorld(width: width, height: height, seed: seed)
    let base = (output as NSString).deletingPathExtension
    let started = Date()
    for step in 1...max(1, steps) {
        world.step()
        let isLast = step == steps
        if (every > 0 && step % every == 0) || (every == 0 && isLast) {
            world.render()
            let path = every > 0 ? String(format: "%@-%05d.png", base, step) : output
            writePNG(world, to: path, scale: scale)
            print("step \(step): phase \(world.phase.rawValue), fill \(String(format: "%.3f", world.fill)), world \(world.worldsMade) -> \(path)")
        }
    }
    let seconds = Date().timeIntervalSince(started)
    print(String(format: "%d steps in %.2fs (%.2f ms/step incl. snapshots)", steps, seconds, seconds * 1000 / Double(steps)))
    exit(0)
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)

let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
    styleMask: [.titled, .closable, .resizable, .miniaturizable],
    backing: .buffered,
    defer: false
)
window.title = "Sandfall preview"
guard let content = window.contentView, let saver = SandfallView(frame: content.bounds, isPreview: false) else {
    fatalError("could not create the saver view")
}
saver.autoresizingMask = [.width, .height]
content.addSubview(saver)
window.center()
window.makeKeyAndOrderFront(nil)
saver.startAnimation()
app.activate(ignoringOtherApps: true)
app.run()
