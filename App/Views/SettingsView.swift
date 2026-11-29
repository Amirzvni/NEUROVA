import ClaudeEngine
import NeurovaDomain
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        @Bindable var model = model
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.xl) {
                Text(s("nav.settings")).nFont(.display).foregroundStyle(Palette.textPrimary)

                section(s("settings.general"), icon: "globe", accent: "sky") {
                    row(s("settings.language")) {
                        Picker("", selection: $model.language) {
                            Text(s("settings.language.system")).tag(AppLanguage.system)
                            Text(verbatim: "English").tag(AppLanguage.english)
                            Text(verbatim: "فارسی").tag(AppLanguage.persian)
                        }
                        .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 300)
                    }
                    row(s("settings.appearance")) {
                        Picker("", selection: $model.appearance) {
                            Text(s("settings.appearance.system")).tag(AppAppearance.system)
                            Text(s("settings.appearance.light")).tag(AppAppearance.light)
                            Text(s("settings.appearance.dark")).tag(AppAppearance.dark)
                        }
                        .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 300)
                    }
                }

                section(s("settings.engine"), icon: "brain.head.profile", accent: "blue") {
                    EngineSettings()
                }

                section(s("settings.cortana"), icon: "bolt.fill", accent: "violet") {
                    Toggle(isOn: $model.autoStartShift) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s("settings.autoShift")).nFont(.body).foregroundStyle(Palette.textPrimary)
                            Text(s("settings.autoShift.help")).nFont(.caption).foregroundStyle(Palette.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .toggleStyle(.switch)
                }

                section(s("settings.data"), icon: "externaldrive.fill", accent: "teal") {
                    DataSettings()
                }
            }
            .padding(Metrics.xxl)
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Palette.background)
    }

    private func section<C: View>(_ title: String, icon: String, accent: String, @ViewBuilder content: () -> C) -> some View {
        let colors = Palette.accent(named: accent)
        return VStack(alignment: .leading, spacing: Metrics.l) {
            HStack(spacing: Metrics.m) {
                IconBadge(systemName: icon, fill: colors.fill, lip: colors.lip, size: 34)
                Text(title).nFont(.title).foregroundStyle(Palette.textPrimary)
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clayCard()
    }

    private func row<C: View>(_ label: String, @ViewBuilder content: () -> C) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).nFont(.body).foregroundStyle(Palette.textPrimary).frame(width: 150, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
    }
}

private struct EngineSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var candidate = ""
    @State private var lastAttemptFailed: ModelValidation?

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: Metrics.m) {
            HStack {
                ClaudeStatusPill()
                Spacer()
                Button(s("settings.engine.refresh")) { Task { await model.refreshClaude() } }
                    .buttonStyle(ClaySecondaryButtonStyle())
                    .disabled(model.claude.state == .checking)
            }
            infoLine(s("settings.engine.path"), model.claude.executablePath ?? "—")
            infoLine(s("settings.engine.version"), model.claude.version ?? "—")
            if let auth = model.claude.auth {
                infoLine(s("settings.engine.account"), [auth.authMethod, auth.subscriptionType].compactMap { $0 }.joined(separator: " · "))
                if let exp = auth.loginExpiresAt { infoLine(s("settings.engine.expires"), s.date(exp)) }
            }

            Divider().padding(.vertical, Metrics.xs)

            Text(s("settings.engine.model")).nFont(.headline).foregroundStyle(Palette.textPrimary)
            HStack(spacing: Metrics.s) {
                Text(verbatim: model.selectedModel).nFont(.body).monospaced()
                    .environment(\.layoutDirection, .leftToRight)
                if let v = model.selectedModelValidation {
                    StatusPill(text: v.available ? s("model.available") : s("model.unavailableShort"), kind: v.available ? .good : .bad)
                }
            }
            HStack(spacing: Metrics.s) {
                TextField(s("settings.engine.modelPlaceholder"), text: $candidate)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                    .environment(\.layoutDirection, .leftToRight)
                Menu(s("settings.engine.suggestions")) {
                    ForEach(ModelCatalog.suggestions, id: \.self) { id in Button(id) { candidate = id } }
                }
                .fixedSize()
                Button(s("settings.engine.validate")) {
                    let id = candidate
                    Task {
                        let ok = await model.validate(model: id, select: true)
                        lastAttemptFailed = ok ? nil : model.modelValidations[id] ?? ModelValidation(
                            modelId: id, available: false, message: s("model.malformed"), checkedAt: .now)
                    }
                }
                .buttonStyle(ClayButtonStyle())
                .disabled(candidate.isEmpty || model.validatingModel != nil)
                if model.validatingModel != nil { ProgressView().controlSize(.small) }
            }
            if let failed = lastAttemptFailed {
                Label(s("model.keptPrevious", failed.modelId, failed.message ?? ""), systemImage: "exclamationmark.triangle.fill")
                    .nFont(.callout).foregroundStyle(Palette.coral)
            }
            Text(s("settings.engine.modelHelp")).nFont(.caption).foregroundStyle(Palette.textSecondary)

            Divider().padding(.vertical, Metrics.xs)

            Text(s("settings.engine.override")).nFont(.headline).foregroundStyle(Palette.textPrimary)
            HStack {
                TextField("~/.local/bin/claude", text: $model.claudeBinaryOverride)
                    .textFieldStyle(.roundedBorder)
                    .environment(\.layoutDirection, .leftToRight)
                Button(s("settings.engine.choose")) { chooseBinary() }
                    .buttonStyle(ClaySecondaryButtonStyle())
            }
            Text(s("settings.engine.security")).nFont(.caption).foregroundStyle(Palette.textSecondary)
        }
    }

    private func infoLine(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).nFont(.callout).foregroundStyle(Palette.textSecondary).frame(width: 130, alignment: .leading)
            Text(verbatim: value).nFont(.callout).foregroundStyle(Palette.textPrimary).textSelection(.enabled)
        }
    }

    private func chooseBinary() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            model.claudeBinaryOverride = url.path
            Task { await model.refreshClaude() }
        }
    }
}

private struct DataSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.m) {
            if let root = model.paths?.root {
                HStack {
                    Text(verbatim: root.path).nFont(.callout).foregroundStyle(Palette.textSecondary)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        .environment(\.layoutDirection, .leftToRight)
                    Spacer()
                    Button(s("settings.data.reveal")) { NSWorkspace.shared.activateFileViewerSelecting([root]) }
                        .buttonStyle(ClaySecondaryButtonStyle())
                }
            }
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(s("settings.data.backups", s.number(model.backups.count))).nFont(.body).foregroundStyle(Palette.textPrimary)
                    if let latest = model.backups.first {
                        Text(s("settings.data.latest", s.date(latest.createdAt))).nFont(.callout).foregroundStyle(Palette.textSecondary)
                    }
                }
                Spacer()
                Button(s("settings.data.backupNow")) { Task { await model.backupNow() } }
                    .buttonStyle(ClayButtonStyle(fill: Palette.teal, lip: Palette.tealLip))
            }
            if let error = model.lastError {
                Text(error).nFont(.callout).foregroundStyle(Palette.coral)
            }
            Text(s("settings.data.help")).nFont(.caption).foregroundStyle(Palette.textSecondary)
        }
    }
}
