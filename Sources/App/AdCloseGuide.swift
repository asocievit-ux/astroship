import Foundation
#if os(iOS)
import UIKit

/// Google's App Open (and interstitial) ads own their close button; the SDK exposes no
/// supported API to enlarge or restyle it, and modifying the ad's view hierarchy would
/// violate AdMob policy. We instead keep a bottom-of-screen hint (below typical ad content,
/// not covering the top ×) — only while an ad is actually on screen (shown from the SDK's
/// will-present callback, removed when the ad is dismissed or fails). No explanation is shown
/// when no ad is shown.
@MainActor
enum AdCloseGuide {
    private static var hintWindow: UIWindow?

    /// Bottom hint while the SDK ad is up. Kept in the bottom safe area so it does not
    /// cover the SDK close control at the top of the ad.
    static func showHint() {
        hideHint()
        guard let scene = foregroundScene() else { return }
        let win = makeWindow(on: scene)
        win.windowLevel = .alert
        let root = UIViewController()
        root.view.backgroundColor = .clear

        let bar = UIView()
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.backgroundColor = UIColor(white: 0.08, alpha: 0.94)
        bar.layer.cornerRadius = 16
        root.view.addSubview(bar)

        let icon = UIImageView(image: UIImage(systemName: "xmark.circle.fill"))
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.tintColor = .white
        icon.contentMode = .scaleAspectFit
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 28, weight: .bold)

        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.text = L("ads.closeHint")
        label.textColor = .white
        label.font = .preferredFont(forTextStyle: .headline)
        label.numberOfLines = 2

        let row = UIStackView(arrangedSubviews: [icon, label])
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        bar.addSubview(row)

        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: root.view.layoutMarginsGuide.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.view.layoutMarginsGuide.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: root.view.safeAreaLayoutGuide.bottomAnchor, constant: -10),
            icon.widthAnchor.constraint(equalToConstant: 36),
            icon.heightAnchor.constraint(equalToConstant: 36),
            row.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -16),
            row.topAnchor.constraint(equalTo: bar.topAnchor, constant: 14),
            row.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -14),
        ])

        win.rootViewController = root
        win.isUserInteractionEnabled = false
        win.makeKeyAndVisible()
        hintWindow = win
    }

    static func hide() {
        hideHint()
    }

    private static func hideHint() {
        hintWindow?.isHidden = true
        hintWindow = nil
    }

    private static func makeWindow(on scene: UIWindowScene) -> UIWindow {
        let w = UIWindow(windowScene: scene)
        w.windowLevel = .alert + 1
        w.backgroundColor = .clear
        return w
    }

    private static func foregroundScene() -> UIWindowScene? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }
}
#endif
