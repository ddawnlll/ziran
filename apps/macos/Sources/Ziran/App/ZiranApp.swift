// WHY: Entry point for Ziran.app wiring the main window, MenuBarExtra, Settings, keyboard Commands, and notification actions.
// WHAT: ZiranApp (@main), NotificationDelegate for Allow/Deny actions, and ZiranCommands.
// WHERE: App/ZiranApp.swift
// INVARIANTS: Closing the window or disconnecting never cancels remote work; Stop (⌘.) cancels only the active thread.

import AppKit
import SwiftUI
import UserNotifications

@main
struct ZiranApp: App {
    @State private var appState = AppState()
    @NSApplicationDelegateAdaptor(ZiranAppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup(id: "main") {
            MainWindowView(appState: appState)
                .task {
                    delegate.appState = appState
                    await appState.bootstrap()
                }
        }
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            ZiranCommands(appState: appState)
        }

        Settings {
            SettingsView(appState: appState)
        }

        MenuBarExtra {
            MenuBarView(appState: appState)
        } label: {
            Image(nsImage: MenuBarTrigramIcon.makeTemplateImage())
                .accessibilityLabel("Ziran")
        }
        .menuBarExtraStyle(.window)
    }
}

/// Global keyboard shortcuts matching Mac-Native.dc.html (`⌘O`, `⌘K`, `⇧⌘M`, `⌘N`, `⌘.`, `⌘1…⌘5`).
private struct ZiranCommands: Commands {
    @Bindable var appState: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Thread") {
                openWindow(id: "main")
                appState.beginNewThread()
            }
            .keyboardShortcut("n", modifiers: [.command])

            Button("Open Ziran") {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "main")
            }
            .keyboardShortcut("o", modifiers: [.command])
        }

        CommandMenu("Thread") {
            Button("Go to Thread or Place…") {
                appState.showGoToPalette.toggle()
            }
            .keyboardShortcut("k", modifiers: [.command])

            Button("Model & Effort…") {
                if let sid = appState.selectedSessionID,
                   appState.capabilities(forSessionID: sid).models {
                    appState.showBrushPopover.toggle()
                }
            }
            .keyboardShortcut("m", modifiers: [.shift, .command])
            .disabled(appState.selectedSessionID.map { !appState.capabilities(forSessionID: $0).models } ?? true)

            Button("Stop Active Turn") {
                if let sid = appState.selectedSessionID {
                    Task { await appState.stopTurn(sessionID: sid) }
                }
            }
            .keyboardShortcut(".", modifiers: [.command])

            Divider()

            ForEach(0..<5, id: \.self) { index in
                if appState.visibleSessions.indices.contains(index) {
                    let sess = appState.visibleSessions[index]
                    Button(sess.displayTitle) {
                        Task { await appState.openSession(sess.id) }
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command])
                }
            }
        }

        CommandMenu("View") {
            Button("Toggle Inspector") {
                appState.settings.isInspectorOpen.toggle()
            }
            .keyboardShortcut("0", modifiers: [.option, .command])

            Divider()

            Button("Bigger Text") {
                appState.settings.proseFontSize = SettingsStore.clampFontSize(appState.settings.proseFontSize + 1)
            }
            .keyboardShortcut("+", modifiers: [.command])

            Button("Smaller Text") {
                appState.settings.proseFontSize = SettingsStore.clampFontSize(appState.settings.proseFontSize - 1)
            }
            .keyboardShortcut("-", modifiers: [.command])

            Button("Default Text Size") {
                appState.settings.proseFontSize = Double(ZiranFont.conversationSize)
            }
            .keyboardShortcut("0", modifiers: [.command])
        }
    }
}

/// AppKit delegate handling macOS notification Allow/Deny actions without needing to foreground the main window.
@MainActor
final class ZiranAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    weak var appState: AppState?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" {
            UNUserNotificationCenter.current().delegate = self
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        let sessionID = userInfo["session_id"] as? String
        let requestID = userInfo["request_id"] as? String
        let actionID = response.actionIdentifier

        Task { @MainActor [weak self] in
            if let appState = self?.appState, let sessionID, let requestID {
                if actionID == "ALLOW_TOOL" {
                    await appState.respondPermission(sessionID: sessionID, requestID: requestID, allow: true)
                } else if actionID == "DENY_TOOL" {
                    await appState.respondPermission(sessionID: sessionID, requestID: requestID, allow: false)
                } else {
                    NSApp.activate(ignoringOtherApps: true)
                    await appState.openSession(sessionID)
                }
            }
            completionHandler()
        }
    }
}
