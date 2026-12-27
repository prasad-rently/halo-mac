import SwiftUI
import AppKit

// MARK: - Onboarding  (4 steps: Welcome → Full Disk → Accessibility → Done)

struct OnboardingView: View {
    @EnvironmentObject var appState: AppState
    @State private var step = 0
    private let totalSteps = 4

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: "#080c14"), Color(hex: "#0a1020"), Color(hex: "#0d1228")],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                Spacer()
                Group {
                    switch step {
                    case 0: OnboardingStep0(onNext: { step = 1 })
                    case 1: OnboardingStep1(onNext: { step = 2 })
                    case 2: OnboardingStep2Accessibility(onNext: { step = 3 })
                    default: OnboardingStepDone(onDone: {
                        UserDefaults.standard.set(true, forKey: "hasCompletedOnboarding")
                        appState.isOnboardingComplete = true
                    })
                    }
                }
                Spacer()

                HStack(spacing: 6) {
                    ForEach(0..<totalSteps, id: \.self) { i in
                        Capsule()
                            .fill(i == step ? Color.haloAccent : Color.haloBorder2)
                            .frame(width: i == step ? 24 : 8, height: 8)
                            .animation(.easeInOut, value: step)
                    }
                }
                .padding(.bottom, 40)
            }
        }
        .frame(minWidth: 600, minHeight: 480)
        .preferredColorScheme(.dark)
    }
}

struct OnboardingStep0: View {
    let onNext: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            ZStack {
                Circle()
                    .fill(LinearGradient(colors: [Color.haloAccent.opacity(0.2), Color.haloAccent2.opacity(0.1)],
                                        startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 100, height: 100)
                    .blur(radius: 20)
                Circle()
                    .fill(LinearGradient(colors: [.haloAccent, .haloAccent2],
                                        startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 70, height: 70)
                Image(systemName: "sparkles")
                    .font(.system(size: 32, weight: .bold))
                    .foregroundColor(.white)
            }

            VStack(spacing: 8) {
                Text("Welcome to Halo")
                    .font(HaloFont.display(32, weight: .heavy))
                    .foregroundColor(.haloText)
                Text("Your Mac. Elevated.")
                    .font(HaloFont.body(16))
                    .foregroundColor(.haloText2)
            }

            VStack(spacing: 10) {
                OnboardingFeatureRow(icon: "sparkles", text: "One-tap Smart Scan")
                OnboardingFeatureRow(icon: "shield.fill", text: "Malware & privacy protection")
                OnboardingFeatureRow(icon: "doc.on.clipboard.fill", text: "Intelligent clipboard history")
                OnboardingFeatureRow(icon: "menubar.rectangle", text: "Ambient menu bar monitoring")
            }

            HaloPrimaryButton("Get Started", icon: "arrow.right", action: onNext)
        }
        .padding(48)
        .frame(maxWidth: 460)
    }
}

struct OnboardingStep1: View {
    let onNext: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "internaldrive.fill")
                .font(.system(size: 52))
                .foregroundColor(.haloAccent)

            VStack(spacing: 8) {
                Text("Grant Full Disk Access")
                    .font(HaloFont.display(24, weight: .bold))
                    .foregroundColor(.haloText)
                Text("Halo needs Full Disk Access to scan system files, caches, and logs for cleanup.\nYour data stays on-device — we never upload anything.")
                    .font(HaloFont.body(14))
                    .foregroundColor(.haloText2)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
            }

            VStack(spacing: 10) {
                Text("System Settings → Privacy & Security → Full Disk Access → Enable Halo")
                    .font(HaloFont.mono(12))
                    .foregroundColor(.haloText2)
                    .padding(12)
                    .background(Color.haloSurface2)
                    .cornerRadius(10)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.haloBorder2, lineWidth: 1))
            }

            HStack(spacing: 12) {
                Button("Open System Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                }
                .font(HaloFont.body(13, weight: .semibold))
                .foregroundColor(.haloAccent)
                .padding(.horizontal, 18).padding(.vertical, 10)
                .background(Color.haloAccent.opacity(0.1))
                .cornerRadius(10)
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.haloAccent.opacity(0.3), lineWidth: 1))
                .buttonStyle(.plain)

                HaloPrimaryButton("I've granted access", action: onNext)
            }
        }
        .padding(48)
        .frame(maxWidth: 460)
    }
}

// MARK: - Step 2: Accessibility permission (global clipboard shortcut)

struct OnboardingStep2Accessibility: View {
    let onNext: () -> Void
    @State private var isGranted = AXIsProcessTrusted()
    @State private var pollTimer: Timer?

    var body: some View {
        VStack(spacing: 24) {
            ZStack {
                Circle()
                    .fill(Color.haloAccent.opacity(0.15))
                    .frame(width: 90, height: 90)
                    .blur(radius: 16)
                Image(systemName: "keyboard.fill")
                    .font(.system(size: 38))
                    .foregroundColor(.haloAccent)
            }

            VStack(spacing: 8) {
                Text("Enable Global Shortcut")
                    .font(HaloFont.display(24, weight: .bold))
                    .foregroundColor(.haloText)
                Text("Grant Accessibility access so ⌘⇧V opens your clipboard\npicker from any app — Safari, Xcode, Terminal, anywhere.")
                    .font(HaloFont.body(14))
                    .foregroundColor(.haloText2)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
            }

            // Path hint
            Text("System Settings → Privacy & Security → Accessibility → Enable Halo")
                .font(HaloFont.mono(11))
                .foregroundColor(.haloText2)
                .padding(12)
                .background(Color.haloSurface2)
                .cornerRadius(10)
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.haloBorder2, lineWidth: 1))

            // Live status badge
            HStack(spacing: 6) {
                Image(systemName: isGranted ? "checkmark.circle.fill" : "circle.dotted")
                    .foregroundColor(isGranted ? .haloGreen : .haloText3)
                Text(isGranted ? "Accessibility granted" : "Waiting for permission…")
                    .font(HaloFont.body(13))
                    .foregroundColor(isGranted ? .haloGreen : .haloText3)
            }
            .animation(.easeInOut, value: isGranted)

            HStack(spacing: 12) {
                Button("Open System Settings") {
                    NSWorkspace.shared.open(
                        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                    // Prompt the system dialog too
                    let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
                    AXIsProcessTrustedWithOptions(opts as CFDictionary)
                }
                .font(HaloFont.body(13, weight: .semibold))
                .foregroundColor(.haloAccent)
                .padding(.horizontal, 18).padding(.vertical, 10)
                .background(Color.haloAccent.opacity(0.1))
                .cornerRadius(10)
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.haloAccent.opacity(0.3), lineWidth: 1))
                .buttonStyle(.plain)

                HaloPrimaryButton(isGranted ? "Continue" : "Skip for now", action: {
                    pollTimer?.invalidate()
                    onNext()
                })
            }
        }
        .padding(48)
        .frame(maxWidth: 460)
        .onAppear {
            pollTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                let trusted = AXIsProcessTrusted()
                if trusted != isGranted { isGranted = trusted }
            }
        }
        .onDisappear { pollTimer?.invalidate() }
    }
}

// MARK: - Step 3: All done

struct OnboardingStepDone: View {
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 52))
                .foregroundColor(.haloGreen)
                .shadow(color: Color.haloGreen.opacity(0.4), radius: 16)

            VStack(spacing: 8) {
                Text("You're all set!")
                    .font(HaloFont.display(24, weight: .bold))
                    .foregroundColor(.haloText)
                Text("Halo is ready to keep your Mac in perfect shape.\nRun your first Smart Scan to see what we find.")
                    .font(HaloFont.body(14))
                    .foregroundColor(.haloText2)
                    .multilineTextAlignment(.center)
            }

            HaloPrimaryButton("Launch Halo", icon: "sparkles", action: onDone)
        }
        .padding(48)
        .frame(maxWidth: 460)
    }
}

struct OnboardingFeatureRow: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14))
                .foregroundColor(.haloAccent)
                .frame(width: 20)
            Text(text)
                .font(HaloFont.body(14))
                .foregroundColor(.haloText2)
            Spacer()
        }
    }
}

// MARK: - Settings

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, clipboard, alerts, menuBar, actions, focus, cleanup, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general:   return "General"
        case .clipboard: return "Clipboard"
        case .alerts:    return "Alerts"
        case .menuBar:   return "Menu Bar"
        case .actions:   return "Quick Actions"
        case .focus:     return "Focus"
        case .cleanup:   return "Cleanup"
        case .about:     return "About"
        }
    }

    var icon: String {
        switch self {
        case .general:   return "gearshape"
        case .clipboard: return "doc.on.clipboard"
        case .alerts:    return "bell.fill"
        case .menuBar:   return "menubar.rectangle"
        case .actions:   return "bolt.circle.fill"
        case .focus:     return "moon.stars.fill"
        case .cleanup:   return "shippingbox.fill"
        case .about:     return "info.circle"
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var appState: AppState
    @AppStorage("launchAtLogin") private var launchAtLogin = false
    @AppStorage("enableMenuBar") private var enableMenuBar = true
    @AppStorage("scanFrequency") private var scanFrequency = "weekly"
    @AppStorage("enableAnalytics") private var enableAnalytics = false
    // F-021: off by default (matches enableAnalytics convention) — privacy-respecting opt-in
    @AppStorage(AppUsageTracker.enabledDefaultsKey) private var enableAppUsageTracking = false
    /// Why a "Share Weekly Report" attempt produced nothing on screen. These
    /// paths used to fail silently — the PDF was written and then no sheet
    /// appeared, with no error anywhere.
    @State private var shareFailure: String?
    @AppStorage(MemoryTrendTracker.persistenceEnabledKey) private var memoryTrendPersistence = false
    @AppStorage(ClipboardHistoryStore.limitKey) private var clipboardLimit = ClipboardHistoryStore.maxLimit
    @State private var confirmClearClipboard = false
    // P3-12: thresholds
    @AppStorage("alertCPUThreshold")    private var alertCPUThreshold: Double = 0.85
    @AppStorage("alertRAMThreshold")    private var alertRAMThreshold: Double = 0.85
    @AppStorage("alertDiskFreeGB")      private var alertDiskFreeGB: Double = 5.0
    @AppStorage("alertBatteryLow")      private var alertBatteryLow: Int = 20
    @AppStorage("alertBatteryCritical") private var alertBatteryCritical: Int = 10
    @AppStorage("temperatureUnit")      private var useFahrenheit = false
    // P3-09: menu bar module visibility
    @AppStorage("menuBarShowCPU")     private var showCPU     = true
    @AppStorage("menuBarShowRAM")     private var showRAM     = true
    @AppStorage("menuBarShowNet")     private var showNet     = true
    @AppStorage("menuBarShowBattery") private var showBattery = true
    @AppStorage("menuBarShowDisk")    private var showDisk    = false
    // F-008: display style
    @AppStorage("menuBarDisplayStyle") private var displayStyle = MenuBarDisplayStyle.icon.rawValue
    // F-015: scan schedule preferences
    @AppStorage("scanPreferredWeekday") private var scanWeekday: Int = 2  // 1=Sun … 7=Sat (Calendar.Component)
    @AppStorage("scanPreferredHour")    private var scanHour: Int = 3      // 0–23
    // F-029: weekly digest preferences
    @AppStorage("weeklyDigestEnabled")   private var weeklyDigestEnabled = false
    @AppStorage("weeklyDigestFrequency") private var weeklyDigestFrequency = "weekly"
    @AppStorage("weeklyDigestWeekday")   private var weeklyDigestWeekday: Int = 2
    @AppStorage("weeklyDigestHour")      private var weeklyDigestHour: Int = 9

    @State private var tab = SettingsTab.general

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider().background(Color.haloBorder)
            VStack(alignment: .leading, spacing: 0) {
                Text(tab.title)
                    .font(HaloFont.display(20, weight: .bold))
                    .foregroundColor(.haloText)
                    .padding(.horizontal, 24)
                    .padding(.top, 18)
                    .padding(.bottom, 4)
                content
                    .formStyle(.grouped)
                    .scrollContentBackground(.hidden)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .frame(width: 780, height: 580)
        .background(Color.haloBackground)
        .tint(.haloAccent)
        .preferredColorScheme(.dark)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(SettingsTab.allCases) { item in
                Button { tab = item } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.icon).frame(width: 18)
                        Text(item.title).font(HaloFont.body(13, weight: tab == item ? .semibold : .regular))
                        Spacer(minLength: 0)
                    }
                    .foregroundColor(tab == item ? .haloText : .haloText2)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(tab == item ? Color.haloAccent.opacity(0.18) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.tab.\(item.rawValue)")
                .accessibilityAddTraits(tab == item ? .isSelected : [])
            }
            Spacer()
        }
        .padding(12)
        .frame(width: 188)
        .background(Color.haloSurface)
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .general:   generalTab
        case .clipboard: clipboardTab
        case .alerts:    alertsTab
        case .menuBar:   menuBarTab
        case .actions:   ActionSettingsTab()
        case .focus:     FocusSessionSettingsTab()
        case .cleanup:   CleanupSettingsTab()
        case .about:     aboutTab
        }
    }

    private var generalTab: some View {
        Form {
            Section("Startup") {
                // F-009: real SMAppService toggle; fallback to AppStorage on older OS
                Toggle("Launch Halo at login", isOn: Binding(
                    get: { LaunchAtLoginManager.isEnabled || launchAtLogin },
                    set: { newValue in
                        launchAtLogin = newValue
                        LaunchAtLoginManager.setEnabled(newValue)
                    }
                ))
                Toggle("Enable menu bar agent", isOn: $enableMenuBar)
            }
            // F-015: rich scan schedule UI
            Section("Scheduled Scans") {
                Picker("Frequency", selection: $scanFrequency) {
                    Text("Daily").tag("daily")
                    Text("Weekly").tag("weekly")
                    Text("Monthly").tag("monthly")
                    Text("Off").tag("off")
                }
                if scanFrequency != "off" {
                    if scanFrequency == "weekly" || scanFrequency == "monthly" {
                        Picker("Day", selection: $scanWeekday) {
                            Text("Sunday").tag(1)
                            Text("Monday").tag(2)
                            Text("Tuesday").tag(3)
                            Text("Wednesday").tag(4)
                            Text("Thursday").tag(5)
                            Text("Friday").tag(6)
                            Text("Saturday").tag(7)
                        }
                    }
                    Picker("Time", selection: $scanHour) {
                        ForEach(0..<24, id: \.self) { h in
                            Text(String(format: "%02d:00", h)).tag(h)
                        }
                    }
                    if let next = ScanScheduler.shared.nextScanDate(
                        frequency: scanFrequency,
                        weekday: scanWeekday,
                        hour: scanHour
                    ) {
                        let rel = RelativeDateTimeFormatter().localizedString(for: next, relativeTo: Date())
                        Text("Next scan: \(rel)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
            // F-029: Weekly Digest — reuses the same day/hour picker pattern as
            // "Scheduled Scans" above, backed by WeeklyDigestScheduler.
            Section("Weekly Digest") {
                Toggle("Send Weekly Digest", isOn: $weeklyDigestEnabled)
                    .accessibilityIdentifier("settings.weeklyDigest.toggle")
                if weeklyDigestEnabled {
                    Picker("Frequency", selection: $weeklyDigestFrequency) {
                        Text("Weekly").tag("weekly")
                        Text("Daily").tag("daily")
                    }
                    .accessibilityIdentifier("settings.weeklyDigest.frequency.picker")
                    if weeklyDigestFrequency == "weekly" {
                        Picker("Day", selection: $weeklyDigestWeekday) {
                            Text("Sunday").tag(1)
                            Text("Monday").tag(2)
                            Text("Tuesday").tag(3)
                            Text("Wednesday").tag(4)
                            Text("Thursday").tag(5)
                            Text("Friday").tag(6)
                            Text("Saturday").tag(7)
                        }
                    }
                    Picker("Time", selection: $weeklyDigestHour) {
                        ForEach(0..<24, id: \.self) { h in
                            Text(String(format: "%02d:00", h)).tag(h)
                        }
                    }
                    .accessibilityIdentifier("settings.weeklyDigest.hour.picker")
                    if let next = WeeklyDigestScheduler.shared.nextDigestDate(
                        frequency: weeklyDigestFrequency,
                        weekday: weeklyDigestWeekday,
                        hour: weeklyDigestHour
                    ) {
                        let rel = RelativeDateTimeFormatter().localizedString(for: next, relativeTo: Date())
                        Text("Next digest: \(rel)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Text("Summarises the past 7 days: health score trend, disk space change, scans completed, and threats flagged. Tap “View Report” on the notification to export the full PDF.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    HStack {
                        Button("Share Weekly Report Now…") {
                            shareFailure = nil
                            WeeklyDigestGenerator.shareReportPDF(appState: appState) { message in
                                shareFailure = message
                            }
                        }
                        .accessibilityIdentifier("settings.weeklyDigest.shareNow.button")
                        Spacer()
                        Button("Send Test Digest Now") {
                            WeeklyDigestScheduler.shared.sendNow()
                        }
                        .foregroundColor(.secondary)
                        .accessibilityIdentifier("settings.weeklyDigest.sendTestNow.button")
                    }
                    .font(.caption)
                    // Previously these failures were silent: the PDF was
                    // generated and written, and then nothing appeared.
                    if let failure = shareFailure {
                        Text(failure)
                            .font(.caption)
                            .foregroundColor(.orange)
                            .accessibilityIdentifier("settings.weeklyDigest.shareError")
                    }
                }
            }
            Section("Units") {
                Toggle("Show temperatures in Fahrenheit (°F)", isOn: $useFahrenheit)
            }
            Section("Privacy") {
                Toggle("Share anonymous analytics to improve Halo", isOn: $enableAnalytics)
                // F-021: off by default, same opt-in convention as enableAnalytics.
                // Only tracks foreground time while Halo itself is running — see
                // AppUsageTracker.swift for why that's a hard OS limitation, not a choice.
                Toggle("Track app usage & screen time insights", isOn: Binding(
                    get: { enableAppUsageTracking },
                    set: { newValue in
                        enableAppUsageTracking = newValue
                        AppUsageTracker.shared.setTrackingEnabled(newValue)
                    }
                ))
                .accessibilityIdentifier("settings.appUsageTracking.toggle")
                Text("Only counts time Halo itself is running — not a full Screen Time replacement.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                if enableAppUsageTracking {
                    Button("Clear Usage History", role: .destructive) {
                        AppUsageTracker.shared.clearHistory()
                    }
                    .accessibilityIdentifier("settings.appUsageTracking.clearHistory.button")
                }
                Toggle("Remember app memory history between launches", isOn: $memoryTrendPersistence)
                Text("Memory trends always work while Halo is open. This also keeps the per-app history on disk, which records which apps you run and when.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Button("Clear Memory History Now", role: .destructive) {
                    MemoryTrendTracker.shared.clearHistory()
                }
            }
        }
    }

    private var clipboardTab: some View {
        Form {
            Section("History") {
                Stepper("Keep \(clipboardLimit) items", value: $clipboardLimit, in: 50...500, step: 50)
                Text("Older unpinned items are removed as new ones are copied. Pinned items are always kept.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Clear All History Now", role: .destructive) { confirmClearClipboard = true }
                    .confirmationDialog("Clear all clipboard history?", isPresented: $confirmClearClipboard) {
                        Button("Clear History", role: .destructive) { appState.clearAllClipboard() }
                    } message: {
                        Text("This removes every saved item, including pinned ones. It can't be undone.")
                    }
            }
            Section("Quick Picker Shortcut") {
                HStack {
                    Text("Open clipboard picker")
                    Spacer()
                    ShortcutRecorderView(
                        keyCode: appState.shortcutKeyCode,
                        modifiers: appState.shortcutModifiers
                    ) { newKeyCode, newModifiers in
                        appState.updateShortcut(keyCode: newKeyCode, modifiers: newModifiers)
                    }
                }
                Text("Works from any app when Accessibility is granted.")
                    .font(.caption).foregroundColor(.secondary)
            }
            Section("Privacy") {
                Text("Clipboard items are stored only on this device and never synced to iCloud.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
    }

    private var alertsTab: some View {
        Form {
            Section("CPU Alerts") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("CPU sustained high: \(Int(alertCPUThreshold * 100))%")
                    Slider(value: $alertCPUThreshold, in: 0.50...0.99, step: 0.05)
                        .tint(.haloAccent)
                        .labelsHidden()
                    Text("Alert fires when CPU stays above this threshold for 10+ seconds.")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            Section("Memory Alerts") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("RAM pressure: \(Int(alertRAMThreshold * 100))%")
                    Slider(value: $alertRAMThreshold, in: 0.50...0.99, step: 0.05)
                        .tint(.haloPurple)
                        .labelsHidden()
                }
            }
            Section("Disk Alerts") {
                Picker("Alert when free space is below", selection: $alertDiskFreeGB) {
                    Text("1 GB").tag(1.0)
                    Text("2 GB").tag(2.0)
                    Text("5 GB").tag(5.0)
                    Text("10 GB").tag(10.0)
                }
            }
            Section("Battery Alerts") {
                Stepper("Low battery warning: \(alertBatteryLow)%",
                        value: $alertBatteryLow, in: 10...40, step: 5)
                Stepper("Critical battery alert: \(alertBatteryCritical)%",
                        value: $alertBatteryCritical, in: 5...20, step: 5)
                Text("You'll also get a notification when charging is complete.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
    }

    private var menuBarTab: some View {
        Form {
            Section("Visible Modules") {
                Toggle("CPU usage", isOn: $showCPU)
                Toggle("RAM pressure", isOn: $showRAM)
                Toggle("Network ↑↓", isOn: $showNet)
                Toggle("Battery %", isOn: $showBattery)
                Toggle("Disk I/O", isOn: $showDisk)
            }
            Section("Display") {
                // F-008: icon style picker
                Picker("Status Item Style", selection: $displayStyle) {
                    ForEach(MenuBarDisplayStyle.selectable) { style in
                        Text(style.label).tag(style.rawValue)
                    }
                }
                .pickerStyle(.menu)
            }
        }
    }

    private var aboutTab: some View {
        VStack(spacing: 16) {
            Image(systemName: "sparkles")
                .font(.system(size: 48))
                .foregroundColor(.haloAccent)
            Text("Halo").font(HaloFont.display(24, weight: .heavy))
            // Read from the bundle, never a literal: this said "Version 2.2"
            // while the app shipped as 2.3, and showed a git SHA in the
            // "Build" slot where CFBundleVersion belongs.
            Text("Version \(Build.version) (Build \(Build.buildNumber))")
                .foregroundColor(.secondary)
            // Dev-only, and gated on the bundle id rather than #if DEBUG —
            // shipped releases are cut from the Debug configuration, so this
            // line rendered on every release build too. See Build.isDevBuild.
            if Build.isDevBuild {
                Text("dev · \(Build.token) · \(Build.commit)")
                    .font(.caption2).foregroundColor(.secondary)
            }
            Divider()
            Link("Check for Updates", destination: URL(string: "https://github.com/prasad-rently/halo-mac/releases")!)
            Link("Send Feedback", destination: URL(string: "https://github.com/prasad-rently/halo-mac/issues")!)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Shortcut Recorder

struct ShortcutRecorderView: View {
    let keyCode: Int
    let modifiers: Int
    let onCapture: (Int, Int) -> Void

    @State private var isRecording = false
    @State private var monitor: Any?

    var displayLabel: String {
        isRecording ? "⏺  Press shortcut…" : HotkeyManager.displayString(keyCode: keyCode, modifiers: modifiers)
    }

    var body: some View {
        Button(displayLabel) {
            isRecording ? stopRecording() : startRecording()
        }
        .font(isRecording ? HaloFont.body(12) : HaloFont.mono(13))
        .foregroundColor(isRecording ? .haloAmber : .haloAccent)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(isRecording ? Color.haloAmber.opacity(0.1) : Color.haloAccent.opacity(0.08))
        .cornerRadius(8)
        .overlay(RoundedRectangle(cornerRadius: 8)
            .stroke(isRecording ? Color.haloAmber.opacity(0.5) : Color.haloAccent.opacity(0.3), lineWidth: 1))
        .buttonStyle(.plain)
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if event.keyCode == 53 { // Escape → cancel
                self.stopRecording()
                return nil
            }
            guard !flags.isEmpty else { return event }
            self.onCapture(Int(event.keyCode), Int(flags.rawValue))
            self.stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        isRecording = false
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
    }
}

// MARK: - Focus Session Settings (F-028)
//
// Configures the list of apps FocusSessionManager hides (never quits) when a
// session starts. Backed by FocusSessionSettingsStore, the same singleton the
// Dashboard's FocusSessionCard reads before showing its confirmation dialog.

struct FocusSessionSettingsTab: View {
    @ObservedObject private var store = FocusSessionSettingsStore.shared
    @State private var candidates: [FocusAppConfig] = []
    @State private var selectedCandidate: FocusAppConfig?

    var body: some View {
        Form {
            Section("Apps to Hide During a Session") {
                if store.apps.isEmpty {
                    Text("No apps configured yet. Add a currently running app below — Halo will hide it (never quit it) whenever you start a Focus Session, and restore it automatically when the session ends.")
                        .font(.caption).foregroundColor(.secondary)
                } else {
                    ForEach(store.apps) { app in
                        HStack {
                            Text(app.name)
                            Spacer()
                            Button("Remove") {
                                store.remove(app)
                                refreshCandidates()
                            }
                            .buttonStyle(.plain)
                            .foregroundColor(.haloRed)
                        }
                    }
                }
            }

            Section("Add App") {
                if candidates.isEmpty {
                    Text("No other running apps available to add right now.")
                        .font(.caption).foregroundColor(.secondary)
                } else {
                    Picker("Running app", selection: $selectedCandidate) {
                        Text("Choose…").tag(FocusAppConfig?.none)
                        ForEach(candidates) { app in
                            Text(app.name).tag(FocusAppConfig?.some(app))
                        }
                    }
                    Button("Add") {
                        guard let app = selectedCandidate else { return }
                        store.add(app)
                        selectedCandidate = nil
                        refreshCandidates()
                    }
                    .disabled(selectedCandidate == nil)
                }
            }

            Section("How it works") {
                Text("Halo hides the selected apps (NSRunningApplication.hide()) when a session starts and restores them automatically when it ends or is stopped early — it never quits or force-closes anything.")
                    .font(.caption).foregroundColor(.secondary)
                Text("Halo cannot silence other apps' notifications on your behalf — no third-party app can toggle macOS Focus / Do Not Disturb system-wide. During a session, use the \"Turn on Focus Mode\" button to do that yourself in System Settings.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        .onAppear { refreshCandidates() }
    }

    private func refreshCandidates() {
        candidates = store.candidateRunningApps()
    }
}

// MARK: - Commands

struct HaloCommands: Commands {
    let appState: AppState

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Run Smart Scan") {
                appState.selectedModule = .dashboard
                Task { await appState.runSmartScan() }
            }
                .keyboardShortcut("r", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .newItem) {}
    }
}
