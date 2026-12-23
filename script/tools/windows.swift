import CoreGraphics
import Foundation
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
for w in list where (w[kCGWindowOwnerName as String] as? String) == CommandLine.arguments[1] {
    let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
    print(w[kCGWindowNumber as String]!, w[kCGWindowLayer as String]!, b["Width"] ?? 0, b["Height"] ?? 0, w[kCGWindowName as String] ?? "")
}
