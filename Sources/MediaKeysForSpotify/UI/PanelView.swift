import AppKit
import SwiftUI

/// The panel: where the media keys go, the permissions while one is missing,
/// open at login and a quiet footer.
struct PanelView: View {
    let model: AppModel
    /// True for a moment after the last permission is allowed with the panel open,
    /// so the setup rows stay long enough to show "All set" and both ticks.
    @State private var setupLingers = false

    var shortcuts = PanelShortcuts()

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if model.needsPermission || setupLingers {
                Group {
                    SetupSection(model: model)
                    Rule()
                }
                .transition(.opacity)
            }
            RouteSection(model: model)
            Rule()
            LoginItemRow(model: model)
                .padding(.horizontal, 10)
                .padding(.vertical, 2)
            Rule()
            PanelFooter(appName: "MediaKeys for Spotify") {
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                Text(version.map { "MediaKeys \($0)" } ?? "MediaKeys")
            }
        }
        .padding(PanelMetrics.inset)
        .frame(width: PanelMetrics.width)
        // The panel takes key focus without activating the app; without this its
        // controls would draw in the inactive (grey) style.
        .environment(\.controlActiveState, .key)
        .environment(shortcuts)
        // A nonactivating window must accept the first click on a row or switch.
        .allowsWindowActivationEvents(true)
        .onChange(of: model.needsPermission) { _, needsPermission in
            setupLingers = !needsPermission && model.isPanelVisible && model.isSpotifyInstalled
        }
        .onChange(of: model.isPanelVisible) { _, isVisible in
            if !isVisible { setupLingers = false }
        }
        .task(id: setupLingers) {
            guard setupLingers else { return }
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            withAnimation(Motion.glide) { setupLingers = false }
        }
    }
}

// MARK: Motion

enum Motion {
    /// Keep route changes and the end of setup still with Reduce Motion.
    static var glide: Animation? {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .snappy(duration: 0.2)
    }
}

// MARK: Colours

extension Color {
    /// The green badge and check name the active route, even on dark glass.
    static let spotifyGreen = dynamic(light: 0x17964A, dark: 0x1AA34A)
    /// The badge for the macOS default route.
    static let graphite = dynamic(light: 0x5F646E, dark: 0x878D99)

    private static func dynamic(light: Int, dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1
            )
        })
    }
}

// MARK: Sections

/// The two permissions as rows. They show only while one is missing.
private struct SetupSection: View {
    let model: AppModel

    var body: some View {
        let needsSpotify = model.isSpotifyInstalled && model.automation != .granted
        let missing = (model.isAccessibilityGranted ? 0 : 1) + (needsSpotify ? 1 : 0)
        VStack(alignment: .leading, spacing: PanelMetrics.rowGap) {
            SectionHeader(title: "Finish setup") {
                Text(missing == 0 ? "All set" : missing == 1 ? "1 permission left" : "2 permissions left")
            }
            PanelRow(glyph: .symbol("keyboard"), title: "Accessibility", detail: "Listen for media keys") {
                if model.isAccessibilityGranted {
                    Allowed(name: "Accessibility")
                } else {
                    // The pills look alike, so each says what it is for when spoken or hovered.
                    let purpose = model.hasRequestedAccessibility ? "Open Accessibility in System Settings" : "Allow Accessibility"
                    Button(model.hasRequestedAccessibility ? "Open Settings" : "Allow…", action: model.requestAccessibility)
                        .buttonStyle(PillButtonStyle())
                        .accessibilityLabel(purpose)
                        .help(purpose)
                }
            }
            if model.isSpotifyInstalled {
                PanelRow(
                    glyph: .spotify, title: "Spotify",
                    detail: model.automationRequestFailed ? "Open Spotify, then try again." : "Play, pause and skip"
                ) {
                    if model.automation == .granted {
                        Allowed(name: "Spotify")
                    } else if model.isRequestingAutomation {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel("Asking Spotify")
                    } else if model.automation == .denied {
                        Button("Open Settings") { Task { await model.openAutomationSettings() } }
                            .buttonStyle(PillButtonStyle())
                            .accessibilityLabel("Open Automation in System Settings")
                            .help("Open Automation in System Settings")
                    } else {
                        Button("Allow…") { Task { await model.requestAutomation() } }
                            .buttonStyle(PillButtonStyle())
                            .accessibilityLabel("Allow control of Spotify")
                            .help("Allow MediaKeys to control Spotify")
                    }
                }
            }
            if model.hasRequestedAccessibility, !model.isAccessibilityGranted {
                PanelNote(text: "Turn on MediaKeys for Spotify in Accessibility. If it’s already on, remove it with −, then use + to add it again from Applications.", symbol: "info.circle")
                    .padding(.top, 5)
            }
        }
    }
}

/// Where the keys go. Choosing a row is the app's on and off.
///
/// A row is filled when it is both chosen and true: Spotify once it really has the keys,
/// the other row once the person has given them back. Chosen but not yet working (a
/// permission missing, Spotify not installed, the tap down) fills neither, so the row
/// that looks chosen is never one a click would quietly switch off.
private struct RouteSection: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: PanelMetrics.rowGap) {
            HStack(spacing: 6) {
                Text("Media keys go to")
                    .font(.system(size: 12, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if model.status == .active {
                    PlaybackControls(model: model)
                } else if model.status == .paused, !model.needsPermission {
                    Text("Play, pause and skip")
                        .font(.system(size: 11))
                        .foregroundStyle(.primary.opacity(0.7))
                }
            }
            .frame(height: 28)
            .padding(.horizontal, PanelMetrics.inset)
            .padding(.bottom, 2)
            PanelRow(
                glyph: .spotify, title: "Spotify", detail: model.spotifyDetail,
                isCurrent: model.status == .active, isDimmed: !model.canChooseSpotify, shortcut: 1,
                // An unavailable row already says why in its second line.
                help: model.canChooseSpotify ? "Send play, next and previous to Spotify" : nil,
                action: model.canChooseSpotify ? { model.isEnabled = true } : nil
            ) {
                if !model.isSpotifyInstalled {
                    Button("Get Spotify") {
                        if let url = URL(string: "https://www.spotify.com/download") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(PillButtonStyle())
                    .help("Open the Spotify download page")
                }
            }
            PanelRow(
                glyph: .symbol("macwindow"), title: "The app that played last", detail: "macOS default",
                isCurrent: !model.isEnabled, fill: .graphite, shortcut: 2,
                help: "Leave the keys to macOS",
                action: { model.isEnabled = false }
            ) { EmptyView() }
        }
    }
}

/// Controls appear only when Spotify has the keys. They remain individual
/// buttons for keyboard navigation and VoiceOver, outside the route rows.
private struct PlaybackControls: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 0) {
            control(.previous, symbol: "backward.end.fill", label: "Previous track")
            control(
                .playPause, symbol: model.isSpotifyRunning ? "playpause.fill" : "play.fill",
                label: model.isSpotifyRunning ? "Play or pause Spotify" : "Open Spotify and play"
            )
            control(.next, symbol: "forward.end.fill", label: "Next track")
        }
        .padding(2)
        .background(.primary.opacity(0.06), in: Capsule())
        .overlay(Capsule().strokeBorder(.primary.opacity(0.09), lineWidth: 0.5).allowsHitTesting(false))
    }

    private func control(_ key: MediaKey, symbol: String, label: String) -> some View {
        Button { model.sendFromPanel(key) } label: {
            Image(systemName: symbol)
                .font(.system(size: key == .playPause ? 11 : 10, weight: .semibold))
                .frame(width: key == .playPause ? 34 : 28, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(PlaybackButtonStyle(highlighted: model.highlightedKey == key))
        .disabled(!model.canSend(key))
        .accessibilityLabel(label)
        .help(model.canSend(key) ? label : "Available while Spotify is open")
    }
}

private struct PlaybackButtonStyle: ButtonStyle {
    let highlighted: Bool
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.primary.opacity(enabled ? 0.9 : 0.32))
            .background {
                Capsule().fill(.primary.opacity(configuration.isPressed ? 0.16 : hovering && enabled ? 0.09 : 0))
                Capsule().fill(Color.spotifyGreen.opacity(highlighted ? 0.26 : 0))
                    .animation(highlighted ? nil : Motion.glide, value: highlighted)
            }
            .onHover { hovering = $0 }
    }
}

// MARK: Rows

private enum RowGlyph {
    case spotify
    case symbol(String)
}

/// One row, in Audio Priority's shape: a glyph in a circle, a name and a line under it.
/// The row in use is filled; a row with an action can be clicked or chosen with Return.
private struct PanelRow<Trailing: View>: View {
    let glyph: RowGlyph
    let title: String
    let detail: String
    var isCurrent = false
    var fill: Color = .spotifyGreen
    var isDimmed = false
    var shortcut: Int?
    var help: String?
    var action: (() -> Void)?
    @ViewBuilder var trailing: Trailing
    @Environment(PanelShortcuts.self) private var shortcuts

    @State private var isHovering = false
    @FocusState private var isFocused: Bool

    var body: some View {
        let row = HStack(spacing: 8) {
            Group {
                switch glyph {
                case .spotify: SpotifyLogo().frame(width: 14, height: 14)
                case .symbol(let name): Image(systemName: name).font(.system(size: 10, weight: .semibold))
                }
            }
            .panelBadge(isCurrent ? fill : nil)
            .opacity(isDimmed ? 0.6 : 1)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: isCurrent ? .semibold : .medium))
                    .foregroundStyle(.primary.opacity(isDimmed ? 0.67 : 1))
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.primary.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
            // Read as one thing, apart from any button beside it. A row that can be
            // chosen replaces this with its own label and value below.
            .accessibilityElement(children: .combine)
            .accessibilityLabel(isDimmed ? "\(title), unavailable, \(detail)" : "\(title), \(detail)")

            Spacer(minLength: 2)
            if shortcuts.isShowing, action != nil, let shortcut {
                PanelKeycap(key: String(shortcut), selected: isCurrent).frame(width: 16)
            } else if isCurrent {
                SelectionMark(tint: fill)
            }
            trailing
        }
        .padding(.leading, 8)
        .padding(.trailing, PanelMetrics.inset)
        .panelRow(selection: isCurrent ? fill : nil, hovered: action != nil && isHovering, focused: isFocused)
        .animation(Motion.glide, value: isCurrent)
        .help(help ?? "")

        if let action {
            row
                .onHover { isHovering = $0 }
                .onTapGesture {
                    // A click focuses the row; let go, so its fill does not outstay the pointer.
                    isFocused = false
                    action()
                }
                .focusable()
                .focused($isFocused)
                .focusEffectDisabled()
                .onKeyPress(keys: [.return, .space]) { _ in
                    action()
                    return .handled
                }
                // The name, then its second line as the value, so "Running" is still read once
                // the row is in use. The selected trait says which row that is.
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
                .accessibilityValue(detail)
                .panelShortcut(shortcut)
                .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { action() }
        } else {
            row
        }
    }
}

private struct Allowed: View {
    let name: String

    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 14))
            .foregroundStyle(Color.spotifyGreen)
            .accessibilityLabel("\(name) allowed")
    }
}

/// Open at Login, with the reason under it when macOS has not simply turned it on.
private struct LoginItemRow: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SwitchRow(title: "Open at Login", isOn: Binding(get: { model.opensAtLogin }, set: model.setOpensAtLogin))
            if let issue = model.loginItemIssue {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(issue.message)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if issue == .needsApproval {
                        Button("Open Login Items", action: model.openLoginItems)
                            .buttonStyle(.link)
                    }
                }
                .font(.system(size: 11))
            }
        }
    }
}
