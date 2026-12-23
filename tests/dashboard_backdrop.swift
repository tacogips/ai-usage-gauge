// Manual macOS compositor check. Only two 4 x 4 pt areas of the dashboard
// gutter are sampled. The synthetic background never receives clicks.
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
// CG coordinates run down the screen. AppKit coordinates run up the window.
let samples = [210, 410].map { CGRect(x: frame.minX + 256, y: frame.minY + CGFloat($0), width: 4, height: 4) }
let upper = NSView(frame: CGRect(x: 0, y: box.height - 310, width: box.width, height: 310))
upper.wantsLayer = true
backdrop.contentView!.addSubview(upper)

func checkOrder(_ sample: CGRect) {
    let layers = windows().filter { ($0[kCGWindowLayer as String] as? Int) == 0 && bounds($0).intersects(sample) }
    guard layers.count >= 2, bounds(layers[0]) == frame,
          layers[0][kCGWindowNumber as String] as? Int == number,
          layers[1][kCGWindowNumber as String] as? Int == backdrop.windowNumber
    else { fail("the window moved or the sample was obscured") }
}

func measure(_ sample: CGRect) throws -> (Int, Int) {
    checkOrder(sample)
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
    defer { try? FileManager.default.removeItem(at: path) }
    let capture = Process()
    capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    capture.arguments = ["-x", "-R", "\(Int(sample.minX)),\(Int(sample.minY)),4,4", path.path]
    try capture.run()
    capture.waitUntilExit()
    checkOrder(sample)
    guard capture.terminationStatus == 0,
          let image = NSBitmapImageRep(data: try Data(contentsOf: path)),
          let pixel = image.colorAt(x: image.pixelsWide/2, y: image.pixelsHigh/2)?.usingColorSpace(.sRGB)
    else { fail("could not sample the compositor") }
    return (Int(pixel.redComponent * 255), Int(pixel.blueComponent * 255))
}

func pattern(_ top: NSColor, _ bottom: NSColor) throws -> [(Int, Int)] {
    backdrop.backgroundColor = bottom
    upper.layer!.backgroundColor = top.cgColor
    backdrop.order(.below, relativeTo: number)
    RunLoop.main.run(until: Date().addingTimeInterval(1))
    return try samples.map(measure)
}

func check(_ red: (Int, Int), _ blue: (Int, Int), _ label: String) {
    let delta = (red.0 - blue.0, blue.1 - red.1)
    print(label, "red and blue channel differences", delta)
    guard delta.0 >= 80 && delta.1 >= 80 else { fail("backdrop transmission too low at " + label) }
}

let first = try pattern(.red, .blue)
let second = try pattern(.blue, .red)
backdrop.orderOut(nil)
check(first[0], second[0], "upper patch")
check(second[1], first[1], "lower patch")
