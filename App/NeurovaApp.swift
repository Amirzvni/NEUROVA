import NeurovaDomain
import SwiftUI

/// Quit hook: no `claude` process may outlive NEUROVA, and an open shift is closed with a report.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppModel.current?.prepareForQuit() }
    }
}

@main
struct NeurovaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    init() {
        Typography.registerBundledFonts()
    }

    var body: some Scene {
        WindowGroup("NEUROVA") {
            LocalizedRoot(model: model) { RootView() }
                .frame(minWidth: 960, minHeight: 640)
                .task { await model.bootstrap() }
                .onOpenURL { url in if url.isFileURL { model.importFiles([url]) } }
        }
        .defaultSize(width: 1240, height: 820)
        .windowToolbarStyle(.unified)

        Settings {
            LocalizedRoot(model: model) {
                SettingsView().frame(width: 620, height: 640)
            }
        }
    }
}

/// Applies language (strings, locale, layout direction) and appearance to a view tree.
struct LocalizedRoot<Content: View>: View {
    let model: AppModel
    @ViewBuilder var content: () -> Content

    var body: some View {
        let strings = model.strings
        content()
            .environment(model)
            .environment(\.strings, strings)
            .environment(\.locale, strings.locale)
            .environment(\.calendar, strings.calendar)
            .environment(\.layoutDirection, strings.language.isRightToLeft ? .rightToLeft : .leftToRight)
            .preferredColorScheme(model.appearance == .light ? .light : model.appearance == .dark ? .dark : nil)
            .tint(Palette.primary)
    }
}
