// Manual macOS compositor check. Only a 4 x 4 pt area of the dashboard
// gutter is sampled. The synthetic background never receives clicks.
import AppKit
import CoreGraphics

func fail(_ message: String) -> Never {
    print("Dashboard backdrop check failed — \(message)")
    exit(1)
}

typealias Info = [String: Any]
func windows() -> [Info] {
    CGWindowListCopyWindowInfo(.optionOnScreenOnly, 0) as? [Info] ?? []
}
func bounds(_ row: Info) -> CGRect {
    guard let value = row[kCGWindowBounds as String] else { return .null }
    return CGRect(dictionaryRepresentation: value as! CFDictionary) ?? .null
}

let args = CommandLine.arguments
guard args.count == 2, let pid = Int32(args[1]), pid > 0,
      let gauge = NSRunningApplication(processIdentifier: pid),
      gauge.executableURL?.lastPathComponent == "ai-usage-gauge-app"
else { fail("supply the running Odin Gauge PID") }
guard CGPreflightScreenCaptureAccess() else { fail("screen capture permission unavailable") }
guard !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency else {
    fail("Reduce Transparency is enabled, so the expected surface is opaque")
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
guard let row = windows().first(where: {
    ($0[kCGWindowOwnerPID as String] as? Int32) == pid &&
    ($0[kCGWindowName as String] as? String) == "Gauge" &&
    ($0[kCGWindowLayer as String] as? Int) == 0
}), let number = row[kCGWindowNumber as String] as? Int else { fail("open the dashboard") }
let frame = bounds(row)
guard frame.width >= 740 && frame.height >= 450 else { fail("use the two-column layout") }
let box = CGRect(x: frame.minX, y: NSScreen.screens[0].frame.height - frame.maxY,
                 width: frame.width, height: frame.height)
let backdrop = NSWindow(contentRect: box, styleMask: .borderless, backing: .buffered, defer: false)
backdrop.ignoresMouseEvents = true
backdrop.hasShadow = false
gauge.activate(options: [])
RunLoop.main.run(until: Date().addingTimeInterval(0.3))
let sample = CGRect(x: frame.minX + 256, y: frame.minY + 410, width: 4, height: 4)

func checkOrder() {
    let layers = windows().filter { ($0[kCGWindowLayer as String] as? Int) == 0 && bounds($0).intersects(sample) }
    guard layers.count >= 2, bounds(layers[0]) == frame,
          layers[0][kCGWindowNumber as String] as? Int == number,
          layers[1][kCGWindowNumber as String] as? Int == backdrop.windowNumber
    else { fail("the window moved or the sample was obscured") }
}

func measure(_ color: NSColor) throws -> (Int, Int) {
    backdrop.backgroundColor = color
    backdrop.order(.below, relativeTo: number)
    RunLoop.main.run(until: Date().addingTimeInterval(1))
    checkOrder()
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
    defer { try? FileManager.default.removeItem(at: path) }
    let capture = Process()
    capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    capture.arguments = ["-x", "-R", "\(Int(sample.minX)),\(Int(sample.minY)),4,4", path.path]
    try capture.run()
    capture.waitUntilExit()
    checkOrder()
    guard capture.terminationStatus == 0,
          let image = NSBitmapImageRep(data: try Data(contentsOf: path)),
          let pixel = image.colorAt(x: image.pixelsWide/2, y: image.pixelsHigh/2)?.usingColorSpace(.sRGB)
    else { fail("could not sample the compositor") }
    return (Int(pixel.redComponent * 255), Int(pixel.blueComponent * 255))
}

let red = try measure(.red)
let blue = try measure(.blue)
backdrop.orderOut(nil)
let delta = (red.0 - blue.0, blue.1 - red.1)
print("Red and blue channel differences", delta)
guard delta.0 >= 80 && delta.1 >= 80 else { fail("backdrop transmission too low") }
