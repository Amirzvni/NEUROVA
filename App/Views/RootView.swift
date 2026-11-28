import SwiftUI

enum SidebarItem: String, Hashable, CaseIterable, Identifiable {
    case dashboard, settings
    var id: String { rawValue }
    var icon: String { self == .dashboard ? "sparkles" : "gearshape.fill" }
    var titleKey: String { "nav.\(rawValue)" }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var selection: SidebarItem? = .dashboard

    var body: some View {
        switch model.phase {
        case .loading:
            ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.background)
        case .failed(let message):
            StartupFailureView(message: message)
        case .ready:
            NavigationSplitView {
                Sidebar(selection: $selection)
                    .navigationSplitViewColumnWidth(min: 210, ideal: 230, max: 280)
            } detail: {
                VStack(spacing: 0) {
                    Group {
                        switch selection ?? .dashboard {
                        case .dashboard: DashboardView()
                        case .settings: SettingsView()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    SignatureFooter()
                }
                .background(Palette.background)
            }
        }
    }
}

struct Sidebar: View {
    @Binding var selection: SidebarItem?
    @Environment(\.strings) private var s

    var body: some View {
        List(selection: $selection) {
            HStack(spacing: 10) {
                LogoMark().frame(width: 34, height: 34)
                Text("NEUROVA")
                    .font(.system(size: 19, weight: .black, design: .rounded))
                    .foregroundStyle(LinearGradient(colors: [Palette.primary, Palette.sky], startPoint: .leading, endPoint: .trailing))
                    .environment(\.layoutDirection, .leftToRight)
            }
            .padding(.vertical, 10)
            .selectionDisabled()

            ForEach(SidebarItem.allCases) { item in
                Label { Text(s(item.titleKey)).nFont(.headline) } icon: {
                    Image(systemName: item.icon).foregroundStyle(Palette.primary)
                }
                .tag(item)
            }
        }
        .listStyle(.sidebar)
    }
}

/// "Created by Amir Rezvani ❤️" — shown on every main screen.
struct SignatureFooter: View {
    var body: some View {
        Text(verbatim: "Created by Amir Rezvani ❤️")
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(Palette.textSecondary.opacity(0.8))
            .environment(\.layoutDirection, .leftToRight)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .accessibilityLabel("Created by Amir Rezvani")
    }
}

struct StartupFailureView: View {
    let message: String
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        VStack(spacing: Metrics.xl) {
            MascotView(mood: .sleepy).frame(width: 140)
            Text(s("startup.title")).nFont(.title).foregroundStyle(Palette.textPrimary)
            Text(message).nFont(.body).foregroundStyle(Palette.textSecondary)
                .multilineTextAlignment(.center).frame(maxWidth: 460)
            if let root = model.paths?.root {
                Button(s("settings.data.reveal")) { NSWorkspace.shared.activateFileViewerSelecting([root]) }
                    .buttonStyle(ClaySecondaryButtonStyle())
            }
            SignatureFooter()
        }
        .padding(Metrics.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.background)
    }
}
