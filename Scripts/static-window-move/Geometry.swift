// Read WindowServer geometry and hit-test results. No pixel or window-title queries.
import AppKit

_ = NSApplication.shared
let reportsTransforms = CommandLine.arguments.contains("--transforms")
let apps = ["com.openai.chat", "com.openai.codex", "com.google.Chrome", "dev.zed.Zed"]
let screen = CGDisplayBounds(CGMainDisplayID())
let top = NSScreen.screens[0].frame.maxY

func emit(_ value: Any) {
    let data = try! JSONSerialization.data(withJSONObject: value)
    FileHandle.standardOutput.write(data + Data([10]))
}

struct TransformReader {
    private typealias Connection = @convention(c) () -> Int32
    private typealias Bounds = @convention(c) (Int32, UInt32, UnsafeMutablePointer<CGRect>) -> Int32
    private typealias Transform = @convention(c) (Int32, UInt32, UnsafeMutablePointer<CGAffineTransform>) -> Int32

    private let connection: Int32
    private let bounds: Bounds
    private let transform: Transform

    init?() {
        guard let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let connectionSymbol = dlsym(library, "SLSMainConnectionID"),
              let boundsSymbol = dlsym(library, "SLSGetWindowBounds"),
              let transformSymbol = dlsym(library, "SLSGetWindowTransform") else { return nil }
        connection = unsafeBitCast(connectionSymbol, to: Connection.self)()
        guard connection != 0 else { return nil }
        bounds = unsafeBitCast(boundsSymbol, to: Bounds.self)
        transform = unsafeBitCast(transformSymbol, to: Transform.self)
    }

    func geometry(for id: UInt32) -> (CGRect, CGAffineTransform)? {
        var base = CGRect.zero
        var drawing = CGAffineTransform.identity
        var verifiedBase = CGRect.zero
        guard bounds(connection, id, &base) == 0, transform(connection, id, &drawing) == 0,
              bounds(connection, id, &verifiedBase) == 0, base == verifiedBase else { return nil }
        return (base, drawing)
    }
}

let transformReader = reportsTransforms ? TransformReader() : nil

func windows(including ids: Set<UInt32> = []) -> [[String: Any]] {
    let list = ids.isEmpty
        ? CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0)
        : CGWindowListCopyWindowInfo([.excludeDesktopElements], 0)
    return (list as? [[String: Any]] ?? []).compactMap { row in
        guard row[kCGWindowLayer as String] as? Int == 0,
              let pid = row[kCGWindowOwnerPID as String] as? Int32,
              let app = NSRunningApplication(processIdentifier: pid),
              let bundle = app.bundleIdentifier, apps.contains(bundle),
              let wid = row[kCGWindowNumber as String] as? UInt32,
              ids.isEmpty || ids.contains(wid),
              let bounds = row[kCGWindowBounds as String] as? NSDictionary,
              let r = CGRect(dictionaryRepresentation: bounds),
              r.width > 1, r.height > 1 else { return nil }
        var result: [String: Any] = ["id": wid, "pid": pid, "bundle": bundle,
                                     "frame": [r.minX, r.minY, r.width, r.height]]
        if let (base, transform) = transformReader?.geometry(for: wid) {
            result["onScreen"] = row[kCGWindowIsOnscreen as String] as? Bool ?? false
            result["base"] = [base.minX, base.minY, base.width, base.height]
            result["transform"] = [transform.a, transform.b, transform.c, transform.d, transform.tx, transform.ty]
        }
        return result
    }
}

for line in AnyIterator({ readLine() }) {
    let words = line.split(separator: " ")
    let ids = words.first == "ids" ? Set(words.dropFirst().compactMap { UInt32($0) }) : []
    let values = words.first == "ids" ? [] : words.compactMap { Double($0) }
    let hits = stride(from: 0, to: values.count - values.count % 2, by: 2).map { index in
        NSWindow.windowNumber(at: CGPoint(x: values[index], y: top - values[index + 1]),
                              belowWindowWithWindowNumber: 0)
    }
    emit(["windows": windows(including: ids), "hits": hits, "screen": [screen.width, screen.height],
          "otherDisplays": NSScreen.screens.dropFirst().map {
              [$0.frame.minX, top - $0.frame.maxY, $0.frame.width, $0.frame.height]
          }])
}
