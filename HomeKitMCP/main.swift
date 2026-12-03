import UIKit

// UIKit entry point with no scene manifest: the app never creates a window.
// It lives in the menu bar (or, with --headless, serves one client on stdio).
_ = UIApplicationMain(
    CommandLine.argc,
    CommandLine.unsafeArgv,
    nil,
    NSStringFromClass(AppDelegate.self)
)
