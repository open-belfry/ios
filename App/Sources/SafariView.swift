import SafariServices
import UIKit

/// A web page inside the app, in Safari's own view. For addresses that are also this app's
/// universal links (https://chat.<domain>/events/…): the system's Safari view never hands a page
/// back to an app, this build or another one installed beside it, and it shares no cookies or
/// storage with the app. No window to show it on: the system opens it (an app opening its own
/// universal link goes to Safari).
@MainActor func openWebPage(_ url: URL) {
    guard url.scheme == "https" else { return }
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    guard var top = scene?.keyWindow?.rootViewController ?? scene?.windows.first?.rootViewController else {
        UIApplication.shared.open(url)
        return
    }
    while let next = top.presentedViewController { top = next }
    let page = SFSafariViewController(url: url)
    page.view.accessibilityIdentifier = "web-page"
    top.present(page, animated: true)
}
