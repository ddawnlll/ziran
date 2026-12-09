// WHY: Renders the pairing and local-adapter discovery window matching design/ziran-macos/boards/Mac-Start.dc.html.
// WHAT: StartView with left public-domain painting strip, localhost:7644 quick-connect card, remote host + code inputs, and pairing link paste.
// WHERE: Views/StartView.swift — presented on first launch or via Servers settings.
// INVARIANTS: Zero red/orange errors; local adapter skips manual host typing; never stores or logs plaintext pairing codes.

import SwiftUI

public struct StartView: View {
    @Bindable var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var serverInput: String = ""
    @State private var codeInput: String = ""
    @State private var linkInput: String = ""
    @State private var showLinkField: Bool = false
    @State private var isWorking: Bool = false
    @State private var errorMessage: String?
    @State private var didAppear: Bool = false
    @FocusState private var focusedField: StartField?

    private enum StartField { case server, code, link }

    public init(appState: AppState) {
        self.appState = appState
    }

    public var body: some View {
        ZStack {
            ZiranColor.paper.ignoresSafeArea()

            HStack(spacing: 0) {
                paintingStrip
                formArea
                    .opacity(didAppear ? 1 : 0)
                    .offset(y: didAppear || reduceMotion ? 0 : 4)
            }
        }
        .frame(minWidth: 880, minHeight: 480)
        .modifier(WindowDragBehaviorModifier())
        .onAppear {
            withAnimation(ZiranMotion.ease(ZiranMotion.threadSwitchDuration, reducedMotion: reduceMotion)) {
                didAppear = true
            }
        }
        .task {
            await appState.probeLocalAdapter()
        }
    }

    private var paintingStrip: some View {
        ZStack(alignment: .trailing) {
            if let img = SceneImageCache.shared.image(named: SceneKind.loneBoat.paintingFilename) {
                Color.clear
                    .frame(width: 270)
                    .overlay {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFill()
                    }
                    .clipped()
                    .brightness(colorScheme == .dark ? -0.18 : 0)
                    .saturation(colorScheme == .dark ? 0.85 : 1)
                    .opacity(colorScheme == .dark ? 0.65 : 0.92)
            } else {
                ZiranColor.side.frame(width: 270)
            }
            LinearGradient(
                colors: [Color.clear, ZiranColor.paper],
                startPoint: UnitPoint(x: 0.55, y: 0.5),
                endPoint: UnitPoint(x: 1.0, y: 0.5)
            )
            .frame(width: 110)
        }
        .frame(width: 270)
        .clipped()
        .ignoresSafeArea(edges: .top)
    }

    private var formArea: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("ziran")
                .font(ZiranFont.metadata)
                .foregroundStyle(ZiranColor.ink3)

            Text("Pair with your server")
                .font(ZiranFont.title)
                .foregroundStyle(ZiranColor.ink)

            Text("Start the adapter where jcode or pu runs. It prints a pairing code.")
                .font(ZiranFont.body)
                .foregroundStyle(ZiranColor.ink2)

            localAdapterBanner(endpoint: appState.localAdapterProbe?.endpoint)

            HStack(spacing: 12) {
                Rectangle().fill(ZiranColor.line).frame(height: 1)
                Text("or a server elsewhere")
                    .font(ZiranFont.status)
                    .foregroundStyle(ZiranColor.ink3)
                Rectangle().fill(ZiranColor.line).frame(height: 1)
            }

            VStack(alignment: .leading, spacing: 14) {
                labeledField(label: "server", placeholder: "http://studio-vps:7644", text: $serverInput, field: .server)
                labeledField(label: "code", placeholder: "ziran-pair", text: $codeInput, field: .code)

                if showLinkField {
                    labeledField(label: "pairing link", placeholder: "ziran://pair?server=…&code=…", text: $linkInput, field: .link)
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(ZiranFont.body)
                    .foregroundStyle(ZiranColor.seal)
            }

            HStack(spacing: 14) {
                Button(showLinkField ? "hide pairing link" : "paste a pairing link") {
                    showLinkField.toggle()
                }
                .buttonStyle(.plain)
                .font(ZiranFont.metadata)
                .foregroundStyle(ZiranColor.ink2)
                .underline()

                Spacer()

                if !appState.settings.servers.isEmpty {
                    Button("Cancel") {
                        appState.showStartSheet = false
                        dismiss()
                    }
                    .buttonStyle(.plain)
                    .font(ZiranFont.body)
                    .foregroundStyle(ZiranColor.ink3)
                }

                Button {
                    Task { await submitRemotePair() }
                } label: {
                    Text(isWorking ? "Pairing…" : "Pair & connect")
                        .font(ZiranFont.navigation)
                        .foregroundStyle(ZiranColor.onSeal)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(ZiranColor.seal, in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(WuPressButtonStyle())
                .disabled(isWorking)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 6)
        }
        .padding(.horizontal, 44)
        .padding(.vertical, 36)
        .frame(maxWidth: 620, alignment: .leading)
    }

    private func localAdapterBanner(endpoint: ServerEndpoint?) -> some View {
        let detected = endpoint != nil
        let target = endpoint ?? ServerEndpoint(id: "local-default", name: "localhost", host: "localhost", httpPort: 7644, quicPort: 7645, useTLS: false, isLocal: true)
        let detectedBackends = appState.localAdapterProbe?.health.backends?.filter { !$0.isEmpty } ?? []
        let backendSummary = detectedBackends.isEmpty ? "ziran-adapter-v5" : detectedBackends.joined(separator: " & ")
        let jcodeUnavailable = detectedBackends.contains("jcode") && appState.localAdapterProbe?.health.jcodeConnected == false
        return HStack(spacing: 12) {
            Circle()
                .fill(detected ? ZiranColor.green : ZiranColor.seal.opacity(0.55))
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(detected ? "The Ziran adapter is running on this Mac" : "Local adapter on this Mac")
                    .font(ZiranFont.body)
                    .foregroundStyle(ZiranColor.ink)
                Text(detected ? "\(target.displayAddress) · \(backendSummary)" : "\(target.displayAddress) · start and pair local ziran-adapter-v5")
                    .font(ZiranFont.metadata)
                    .foregroundStyle(ZiranColor.ink3)
                if jcodeUnavailable {
                    Text("JCode is not connected. Start its daemon or check the socket configuration.")
                        .font(ZiranFont.metadata)
                        .foregroundStyle(ZiranColor.seal)
                }
            }
            Spacer()
            Button {
                Task { await connectLocal() }
            } label: {
                Text(appState.localLaunchStatus ?? (isWorking ? "Starting & pairing…" : (detected ? "Use local ↩" : "Use local")))
                    .font(ZiranFont.metadata)
                    .foregroundStyle(ZiranColor.seal)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(ZiranColor.panel, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(ZiranColor.line, lineWidth: 1))
            }
            .buttonStyle(WuPressButtonStyle())
            .disabled(isWorking)
        }
        .padding(14)
        .background(ZiranColor.paper2.opacity(0.6), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(ZiranColor.line, lineWidth: 1))
    }

    private func labeledField(label: String, placeholder: String, text: Binding<String>, field: StartField) -> some View {
        let isFocused = focusedField == field
        return VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(ZiranFont.status)
                .foregroundStyle(isFocused ? ZiranColor.seal : ZiranColor.ink3)
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(ZiranFont.metadata)
                .foregroundStyle(ZiranColor.ink)
                .focused($focusedField, equals: field)
                .padding(.vertical, 6)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(isFocused ? ZiranColor.seal : ZiranColor.line)
                        .frame(height: isFocused ? 1.5 : 1)
                        .animation(ZiranMotion.ease(ZiranMotion.hoverDuration, reducedMotion: reduceMotion), value: isFocused)
                }
        }
    }

    private func connectLocal() async {
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            let code = codeInput.trimmingCharacters(in: .whitespacesAndNewlines)
            try await appState.connectLocalAdapter(codeOverride: code.isEmpty ? nil : code)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func submitRemotePair() async {
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }

        if showLinkField, !linkInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let parsed = PairingClient.parsePairingLink(linkInput) else {
                errorMessage = "could not parse pairing link"
                return
            }
            do {
                try await appState.pairAndConnect(endpoint: parsed.endpoint, code: parsed.code.isEmpty ? codeInput : parsed.code)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
            return
        }

        guard let endpoint = PairingClient.parseEndpoint(input: serverInput) else {
            errorMessage = "enter a valid server address such as http://host:7644"
            return
        }
        let code = codeInput.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await appState.pairAndConnect(endpoint: endpoint, code: code.isEmpty ? "ziran-pair" : code)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
