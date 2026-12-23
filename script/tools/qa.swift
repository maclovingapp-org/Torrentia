// Sends a live QA command to a running Torrentia started with --qa-mode.
import Foundation
DistributedNotificationCenter.default().postNotificationName(Notification.Name("com.macloving.torrentia.QA"), object: CommandLine.arguments.dropFirst().joined(separator: " "), userInfo: nil, deliverImmediately: true)
RunLoop.current.run(until: Date().addingTimeInterval(0.2))
