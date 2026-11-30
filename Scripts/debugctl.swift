// Sends a debug command to the running Mac app:  debugctl bench 2000 | selftest | login | pair
import Foundation
let a = CommandLine.arguments
var info: [String: Any] = [:]
switch a.dropFirst().first {
case "bench": info["bench"] = Int(a.count > 2 ? a[2] : "") ?? 1000; info["interval"] = Int(a.count > 3 ? a[3] : "") ?? 5
case "selftest": info["selftest"] = 1
case "login": info["login"] = 1
case "pair": info["pair"] = 1
default: print("usage: debugctl bench N | selftest | login | pair"); exit(2)
}
DistributedNotificationCenter.default().postNotificationName(.init("com.padinput.PadInput.debug"), object: nil, userInfo: info, deliverImmediately: true)
