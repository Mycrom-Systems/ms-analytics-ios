// A made-up app with three screens: a basket and a PIN pad in UIKit, and a list in SwiftUI. It uses only the
// package's public functions, as a real app would.
import MetricSenseiAnalytics
import SwiftUI
import UIKit

/// Starts the package against the test environment.
@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ app: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        Analytics.shared.configure(siteId: "MS-GWLQG2TE", host: "https://analytics.api.dev.metricsensei.com")
        Analytics.shared.setReplayConsent(true)
        return true
    }
}

/// Shows the first screen.
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(_ scene: UIScene, willConnectTo s: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let w = UIWindow(windowScene: scene)
        w.rootViewController = Basket()
        w.makeKeyAndVisible()
        window = w
    }

    /// Swaps the screen for `next`.
    static func show(_ next: UIViewController) {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            (scene.delegate as? SceneDelegate)?.window?.rootViewController = next
        }
    }
}

/// A plain filled button.
func button(_ title: String, _ color: UIColor, _ act: @escaping () -> Void = {}) -> UIButton {
    let b = UIButton(type: .system, primaryAction: UIAction(title: title) { _ in act() })
    b.backgroundColor = color
    b.setTitleColor(.white, for: .normal)
    b.layer.cornerRadius = 10
    return b
}

/// A text, a typed field and two buttons.
final class Basket: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .white
        let name = UILabel(frame: CGRect(x: 20, y: 100, width: 300, height: 24))
        name.text = "Jane Basket"
        let field = UITextField(frame: CGRect(x: 20, y: 150, width: 300, height: 40))
        field.text = "typed secret"
        field.borderStyle = .roundedRect
        let pay = button("Pay", .systemBlue)
        pay.frame = CGRect(x: 20, y: 300, width: 335, height: 48)
        let next = button("Next", .systemGreen) { SceneDelegate.show(Pin()) }
        next.frame = CGRect(x: 20, y: 500, width: 335, height: 48)
        for v in [name, field, pay, next] { view.addSubview(v) }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        Analytics.shared.screen("IosBasket")
        Analytics.shared.flush()
    }
}

/// A PIN pad the app draws itself.
final class Pin: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .white
        for (i, key) in ["1", "2", "3", "4", "5", "6", "7", "8", "9", "*", "0", "#"].enumerated() {
            let b = button(key, .darkGray)
            b.frame = CGRect(x: 45 + (i % 3) * 100, y: 200 + (i / 3) * 90, width: 80, height: 80)
            view.addSubview(b)
        }
        let next = button("Next", .systemGreen) {
            SceneDelegate.show(UIHostingController(rootView: Items()))
        }
        next.frame = CGRect(x: 20, y: 620, width: 335, height: 48)
        view.addSubview(next)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        Analytics.shared.screen("IosPin")
    }
}

/// A SwiftUI screen, which stays one grey box while outlines are off.
struct Items: View {
    var body: some View {
        VStack(spacing: 16) {
            Text("Secret name")
            ForEach(0..<4) { Text("Item row \($0)") }
            Button("Order") {}.buttonStyle(.borderedProminent)
        }
        .onAppear { Analytics.shared.screen("IosSwiftUI") }
    }
}
