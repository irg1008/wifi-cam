import CameraKit
import SwiftUI

/// The name shown inside the app and used for its folder in Photos.
let appName = "Sunpier"

@main
struct SunpierApp: App {
    #if DEBUG
    private let testRun: Void = TestRun.start()
    #endif
    @State private var library = LibraryModel()
    @State private var log = PhotoLog()
    @State private var looks = LookStore()
    @State private var edits = EditLog()
    @State private var clipboard = EditClipboard()
    @State private var pro = ProStore()
    @Environment(\.scenePhase) private var phase
    /// The looks that files brought, and the message about them.
    @State private var added: (ids: [String], failed: [String]) = ([], [])
    @State private var message: UIAlertController?
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        WindowGroup {
            TabView(selection: Binding { library.tab } set: { library.pick($0) }) {
                Tab("Cameras", systemImage: "camera", value: .cameras) { CamerasScreen() }
                Tab("Library", systemImage: "photo.on.rectangle.angled", value: .library) { LibraryScreen() }
            }
            .environment(library)
            .environment(log)
            .environment(looks)
            .environment(edits)
            .environment(clipboard)
            .environment(pro)
            .tint(.orange)
            .turnsWhenWide()
            .onChange(of: QuickActions.shared.wanted, initial: true) { _, wanted in
                switch wanted {
                case .camera, .cameras, .add(.files), .open: library.tab = .cameras
                case .photo(let id):
                    library.show([id], closesPhoto: true)
                    QuickActions.shared.wanted = nil
                case .library, .add(.iPhone): library.tab = .library
                case nil: break
                }
            }
            .onOpenURL { link in
                if link.isFileURL, link.pathExtension.lowercased() == "cube" { addLook(link) } else { QuickActions.shared.open(link) }
            }
            .onChange(of: phase, initial: true) {
                guard phase != .inactive else { return }
                QuickActions.shared.update()
                WidgetUpdates.setCamera(from: library.cameras)
            }
        }
    }

    /// A LUT from Files or the Share menu. Several arrive one by one, so what is said counts all of them.
    private func addLook(_ file: URL) {
        Task {
            let result = await looks.importLooks(from: [file])
            // iOS leaves copies of shared files in the app's own folder.
            if file.path.contains("/Documents/Inbox/") { try? FileManager.default.removeItem(at: file) }
            added.ids += result.ids
            added.failed += result.failed
            let text = LookStore.report(added)
            if let message, message.presentingViewController != nil { return message.message = text }
            added = result
            var top = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController }.first
            while let next = top?.presentedViewController { top = next }
            // By hand, since an open editor or sheet would hide an alert of this screen.
            let new = UIAlertController(title: String(localized: "Looks"), message: LookStore.report(result), preferredStyle: .alert)
            new.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
            message = new
            top?.present(new, animated: true)
        }
    }

    /// Debug builds can use the simulated cameras instead of real ones.
    static func session(for brand: Brand) -> any CameraSession {
        #if DEBUG
        if let kind = TestRun.cameras {
            return brand.makeSession(.simulated(brand, isV3: kind == "v3", isFlaky: kind == "flaky", lane: TestRun.lane))
        }
        #endif
        return brand.makeSession()
    }
}
