import SwiftUI
import Foundation
import Shared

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
        }
    }
}
