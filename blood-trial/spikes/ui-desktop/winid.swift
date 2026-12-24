import CoreGraphics
import Foundation
// Prints the number of the on-screen window of a process, waiting up to 5 s; then the ms waited.
let pid = Int(CommandLine.arguments[1])!
let start = Date()
while Date().timeIntervalSince(start) < 5 {
  let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
  for w in list where (w[kCGWindowOwnerPID as String] as! Int) == pid {
    let b = w[kCGWindowBounds as String] as! [String: Double]
    if b["Height"]! > 100 { print(w[kCGWindowNumber as String]!, Int(Date().timeIntervalSince(start) * 1000)); exit(0) }
  }
  usleep(2000)
}
exit(1)
