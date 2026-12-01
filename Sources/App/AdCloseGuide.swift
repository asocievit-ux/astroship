import Foundation
#if os(iOS)
import UIKit

/// Google's App Open (and interstitial) ads own their close button; the SDK exposes no
/// supported API to enlarge or restyle it, and modifying the ad's view hierarchy would
/// violate AdMob policy. We instead:
/// 1. Show a clear, large-× instruction *before* the ad presents.
/// 2. Keep a bottom-of-screen hint (below typical ad content, not covering the top ×)
///    while the ad is on screen.
@MainActor
enum AdCloseGuide {
    private static var hintWindow: UIWindow?
    private static var guideWindow: UIWindow?

    /// Full-screen instruction with a large ×, then continues after a short pause or a tap.
    static func presentBriefly() async {
        guard let scene = foregroundScene() else { return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            var resumed = false
            let finish = {
                guard !resumed else { return }
                resumed = true
                hideGuide()
                c.resume()
            }
            let win = makeWindow(on: scene)
            let root = UIViewController()
            root.view.backgroundColor = UIColor(white: 0, alpha: 0.72)

            let card = UIView()
            card.translatesAutoresizingMaskIntoConstraints = false
            card.backgroundColor = UIColor(white: 0.12, alpha: 0.96)
            card.layer.cornerRadius = 20
            root.view.addSubview(card)

            let xMark = UIImageView(image: UIImage(systemName: "xmark.circle.fill"))
            xMark.translatesAutoresizingMaskIntoConstraints = false
            xMark.tintColor = .white
            xMark.contentMode = .scaleAspectFit
            xMark.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 72, weight: .bold)

            let title = UILabel()
            title.translatesAutoresizingMaskIntoConstraints = false
            title.text = L("ads.closeGuideTitle")
            title.textColor = .white
            title.font = .preferredFont(forTextStyle: .title2)
            title.textAlignment = .center
            title.numberOfLines = 0

            let body = UILabel()
            body.translatesAutoresizingMaskIntoConstraints = false
            body.text = L("ads.closeGuideBody")
            body.textColor = UIColor(white: 0.9, alpha: 1)
            body.font = .preferredFont(forTextStyle: .body)
            body.textAlignment = .center
            body.numberOfLines = 0

            let go = UIButton(type: .system)
            go.translatesAutoresizingMaskIntoConstraints = false
            go.setTitle(L("ads.closeGuideContinue"), for: .normal)
            go.titleLabel?.font = .preferredFont(forTextStyle: .headline)
            go.setTitleColor(.black, for: .normal)
            go.backgroundColor = .white
            go.layer.cornerRadius = 14
            go.contentEdgeInsets = UIEdgeInsets(top: 14, left: 24, bottom: 14, right: 24)
            go.addAction(UIAction { _ in finish() }, for: .touchUpInside)

            let stack = UIStackView(arrangedSubviews: [xMark, title, body, go])
            stack.translatesAutoresizingMaskIntoConstraints = false
            stack.axis = .vertical
            stack.alignment = .center
            stack.spacing = 16
            card.addSubview(stack)

            NSLayoutConstraint.activate([
                card.leadingAnchor.constraint(equalTo: root.view.layoutMarginsGuide.leadingAnchor, constant: 8),
                card.trailingAnchor.constraint(equalTo: root.view.layoutMarginsGuide.trailingAnchor, constant: -8),
                card.centerYAnchor.constraint(equalTo: root.view.centerYAnchor),
                xMark.widthAnchor.constraint(equalToConstant: 88),
                xMark.heightAnchor.constraint(equalToConstant: 88),
                stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 22),
                stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -22),
                stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 28),
                stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -24),
                go.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            ])

            win.rootViewController = root
            win.makeKeyAndVisible()
            guideWindow = win
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.8, execute: finish)
        }
    }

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
        hideGuide()
        hideHint()
    }

    private static func hideGuide() {
        guideWindow?.isHidden = true
        guideWindow = nil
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
