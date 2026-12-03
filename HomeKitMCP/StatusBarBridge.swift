import Foundation

/// Shared protocol between the Mac Catalyst app and the AppKit plugin bundle.
/// The plugin's principal class must conform to this protocol.
@objc(StatusBarBridgeProtocol) protocol StatusBarBridgeProtocol {
    func setupStatusBar()
    func suppressWindows()
    func setSessionCount(_ count: Int)
    func setHomeSummary(_ summary: String)
    func closeAllWindows()
}
