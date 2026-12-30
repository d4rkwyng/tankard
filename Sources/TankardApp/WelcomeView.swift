import AppKit
import SwiftUI
import TankardAppModel
import TankardCore

/// Shown instead of the main window when there is no working brew: what
/// Homebrew is, how to install it (in Terminal, never inside the app), and
/// Check Again. While it is shown it watches for Homebrew, so an install
/// that finishes in Terminal moves on by itself. Another account's Homebrew
/// gets an explanation, never an installer.
struct WelcomeView: View {
    @Bindable var store: AppStore
    var isDemo: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                BrandMark(size: 96, intelbrew: store.deps.hardware.isIntel)
                VStack(spacing: 6) {
                    Text(title).font(.system(size: 22, weight: .bold))
                        .multilineTextAlignment(.center)
                    Text(subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 560)
                }
                switch store.homebrewState {
                case .installing:
                    ProgressView().controlSize(.small)
                case .otherAccount:
                    note(AccountRunabilityCopy.lockedDontInstall)
                    checkAgain
                case .broken where !store.offersHomebrewInstaller:
                    brokenDetail
                    note(AccountRunabilityCopy.anotherAccountTitle(store.accountRunability?.tree.ownerName))
                    note(AccountRunabilityCopy.lockedDontInstall)
                    checkAgain
                default:
                    installers
                    checkAgain
                }
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.window ?? .clear)
        .task { await store.watchForHomebrew() }
    }

    /// What a brew that doesn't run said.
    @ViewBuilder private var brokenDetail: some View {
        if case .broken(let path, let detail) = store.homebrewState {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(path) is there but doesn't run. It said:")
                    .font(.system(size: 12, weight: .medium))
                Text(detail)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(theme.chip))
                if store.offersHomebrewInstaller {
                    Text("Reinstalling usually fixes this:").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 560)
        }
    }

    @ViewBuilder private var installers: some View {
        let options = HomebrewInstaller.options(for: store.deps.hardware)
        let standard = store.accountRunability?.user == .standard
        brokenDetail
        if let reason = HomebrewInstaller.intelbrewUnavailableReason(for: store.deps.hardware) { note(reason) }
        if standard { note(AccountRunabilityCopy.welcomeStandardUserNote) }
        VStack(spacing: 12) {
            ForEach(Array(options.enumerated()), id: \.element) { i, installer in
                InstallerCard(installer: installer, primary: i == 0, canRun: !standard, isDemo: isDemo) { store.installerOpened($0) }
            }
        }
        .frame(maxWidth: 560)
    }

    private var checkAgain: some View {
        VStack(spacing: 6) {
            Button {
                Task { await store.checkAgain() }
            } label: {
                if store.isRefreshing {
                    ProgressView().controlSize(.small)
                } else {
                    Label("Check Again", systemImage: "arrow.clockwise")
                }
            }
            .controlSize(.large)
            .disabled(store.isRefreshing)
            if case .missing = store.homebrewState {
                Text("Tankard checked /opt/homebrew and /usr/local for a Homebrew installed by any account on this Mac.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 560)
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 560)
    }

    private var title: String {
        switch store.homebrewState {
        case .broken: return String(localized: "Homebrew isn't working")
        case .installing: return String(localized: "Homebrew is being installed")
        case .otherAccount(let locked): return AccountRunabilityCopy.anotherAccountTitle(locked.ownerName)
        default: return String(localized: "Homebrew isn't installed")
        }
    }

    private var subtitle: String {
        switch store.homebrewState {
        case .installing: return String(localized: "Terminal is still working on it. Tankard continues by itself when Homebrew is ready.")
        case .otherAccount(let locked): return AccountRunabilityCopy.lockedDetail(locked)
        default: return String(localized: "Homebrew is the package manager for macOS: it installs command-line tools and apps and keeps them up to date. Tankard is a window onto it, so it needs Homebrew first.")
        }
    }
}

struct InstallerCard: View {
    var installer: HomebrewInstaller
    var primary: Bool
    /// False on a standard account: the installer refuses it.
    var canRun = true
    var isDemo: Bool
    /// Called with the script Terminal opened.
    var opened: (URL) -> Void
    @Environment(\.theme) private var theme
    private let failure = State<String?>(initialValue: nil)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(installer.title).font(.system(size: 14, weight: .semibold))
            Text(installer.detail)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            CommandBox(command: installer.command)
            HStack(spacing: 8) {
                if !canRun {
                    EmptyView()
                } else if primary {
                    Button("Open in Terminal", action: open)
                        .buttonStyle(.borderedProminent)
                        .modifier(OnAccentLabel(theme: theme))
                } else {
                    Button("Open in Terminal", action: open)
                }
                Button("Copy Command") { copyToPasteboard(installer.command) }
                Spacer()
                if let f = failure.wrappedValue {
                    Text(f).font(.system(size: 11)).foregroundStyle(.orange).lineLimit(2)
                }
            }
            .controlSize(.regular)
            if canRun {
                Text("Terminal opens and asks for your Mac password. Nothing shows while you type it. Press Return when the installer asks. Tankard continues by itself when Homebrew is ready.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(primary && canRun ? theme.accent.opacity(0.10) : theme.chip))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(primary && canRun ? theme.accent.opacity(0.45) : Color.clear, lineWidth: 1))
    }

    /// Writes the one-liner to a temporary .command file and opens it, which
    /// starts Terminal. Demo mode never opens anything.
    private func open() {
        if isDemo {
            failure.wrappedValue = String(localized: "Demo mode: Terminal not opened.")
            return
        }
        do {
            let url = try installer.writeScript()
            if NSWorkspace.shared.open(url) {
                opened(url)
            } else {
                failure.wrappedValue = String(localized: "Couldn't open Terminal. Copy the command instead.")
            }
        } catch {
            failure.wrappedValue = String(localized: "Couldn't write the script: \(error.localizedDescription)")
        }
    }
}
