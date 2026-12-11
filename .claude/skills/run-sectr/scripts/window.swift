// sectr-window <pid> [all]: prints "windowID width height x y" for each on-screen, normal-level window of
// the process, biggest first; with "all", windows at any level too (menu bar extras, popovers).
// Coordinates are global points (top-left origin), as CGEvent uses them.
import CoreGraphics
import Foundation

guard CommandLine.arguments.count > 1, let pid = Int32(CommandLine.arguments[1]) else {
    FileHandle.standardError.write("usage: sectr-window <pid>\n".data(using: .utf8)!)
    exit(2)
}
let anyLevel = CommandLine.arguments.count > 2 && CommandLine.arguments[2] == "all"
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
let windows = list.compactMap { w -> (Int, Int, Int, Int, Int)? in
    guard (w[kCGWindowOwnerPID as String] as? Int32) == pid, anyLevel || (w[kCGWindowLayer as String] as? Int) == 0,
          let b = w[kCGWindowBounds as String] as? [String: Any], let id = w[kCGWindowNumber as String] as? Int else { return nil }
    func v(_ k: String) -> Int { Int((b[k] as? Double) ?? Double((b[k] as? Int) ?? 0)) }
    return (id, v("Width"), v("Height"), v("X"), v("Y"))
}
for w in windows.sorted(by: { $0.1 * $0.2 > $1.1 * $1.2 }) {
    print(w.0, w.1, w.2, w.3, w.4)
}
