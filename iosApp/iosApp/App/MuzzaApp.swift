import SwiftUI
import Foundation
import Shared
import UIKit

@main
struct MuzzaApp: App {
    init() {
        let locale = Locale.current
        let defaults = UserDefaults.standard
        let storedCountry = defaults.string(forKey: "muzza.contentCountry")?
            .trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let storedLanguage = defaults.string(forKey: "muzza.contentLanguage")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let gl = storedCountry?.isEmpty == false ? storedCountry!
            : (locale.region?.identifier.isEmpty == false ? locale.region!.identifier : "US")
        let hl = storedLanguage?.isEmpty == false ? storedLanguage!
            : (locale.language.languageCode?.identifier ?? "en")
        IosBridgeKt.configureIosLocale(gl: gl, hl: hl)
        NSSetUncaughtExceptionHandler { exception in
            let message = "\(exception.name.rawValue): \(exception.reason ?? "")\n\(exception.callStackSymbols.joined(separator: "\n"))"
            let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                .appendingPathComponent("Muzza", isDirectory: true)
            if let directory {
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try? message.write(to: directory.appendingPathComponent("native-crash.txt"), atomically: true, encoding: .utf8)
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .background(MuzzaCaptureShield())
        }
    }
}

private struct MuzzaCaptureShield: UIViewRepresentable {
    @AppStorage("muzza.protectScreenCapture") private var enabled = false

    func makeUIView(context: Context) -> ShieldAnchor {
        let view = ShieldAnchor()
        view.enabled = enabled
        return view
    }

    func updateUIView(_ view: ShieldAnchor, context: Context) {
        view.enabled = enabled
        view.updateShield()
    }
}

private final class ShieldAnchor: UIView {
    var enabled = false
    private let shield = UIView()
    private var shieldWindow: UIWindow?
    private var observers: [NSObjectProtocol] = []
    private var inactive = UIApplication.shared.applicationState != .active
    private var sceneInactive = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        shield.backgroundColor = .systemBackground
        shield.isUserInteractionEnabled = false
        let label = UILabel()
        label.text = NSLocalizedString("Content hidden during screen sharing", comment: "")
        label.textColor = .secondaryLabel
        label.font = .preferredFont(forTextStyle: .headline)
        label.textAlignment = .center
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        shield.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: shield.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: shield.centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: shield.leadingAnchor, constant: 24),
            label.trailingAnchor.constraint(lessThanOrEqualTo: shield.trailingAnchor, constant: -24),
        ])
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.inactive = true
            self?.updateShield()
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.inactive = false
            self?.updateShield()
        })
        observers.append(center.addObserver(forName: UIScreen.capturedDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.updateShield()
        })
        observers.append(center.addObserver(forName: UIScene.willDeactivateNotification, object: nil, queue: .main) { [weak self] notification in
            guard let self, notification.object as? UIWindowScene === self.window?.windowScene else { return }
            self.sceneInactive = true
            self.updateShield()
        })
        observers.append(center.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) { [weak self] notification in
            guard let self, notification.object as? UIWindowScene === self.window?.windowScene else { return }
            self.sceneInactive = false
            self.updateShield()
        })
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        shieldWindow?.isHidden = true
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        shieldWindow?.isHidden = true
        shieldWindow = nil
        sceneInactive = window?.windowScene?.activationState != .foregroundActive
        updateShield()
    }

    func updateShield() {
        guard let scene = window?.windowScene else { return }
        let captured = scene.screen.isCaptured
        if enabled && (inactive || sceneInactive || captured) {
            if shieldWindow?.windowScene !== scene {
                shieldWindow?.isHidden = true
                let window = UIWindow(windowScene: scene)
                window.windowLevel = .alert + 1
                window.isUserInteractionEnabled = false
                let controller = UIViewController()
                controller.view = shield
                window.rootViewController = controller
                shieldWindow = window
            }
            shieldWindow?.isHidden = false
        } else {
            shieldWindow?.isHidden = true
        }
    }
}
