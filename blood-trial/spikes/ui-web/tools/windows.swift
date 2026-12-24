import CoreGraphics
let pid = Int32(CommandLine.arguments[1])!
for w in CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as! [[String: Any]] where w["kCGWindowOwnerPID"] as? Int32 == pid { print(w["kCGWindowBounds"]!, w["kCGWindowIsOnscreen"] ?? 0) }
