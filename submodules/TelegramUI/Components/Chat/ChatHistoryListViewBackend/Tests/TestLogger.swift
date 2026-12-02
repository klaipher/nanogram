import Foundation
import TelegramCore

// The backend writes its CoreList invariant findings to the app's log (`CoreListInvariantLog`), and `Logger.shared`
// asserts in a process that installed none. To the console, so a finding shows in the test log.
let installTestLogger: Void = {
    let logger = Logger(rootPath: NSTemporaryDirectory(), basePath: NSTemporaryDirectory() + "/ChatHistoryListViewBackendTests-logs")
    logger.logToFile = false
    logger.logToConsole = true
    Logger.setSharedLogger(logger)
}()
