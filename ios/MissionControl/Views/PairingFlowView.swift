import SwiftUI
#if os(iOS) && canImport(AVFoundation) && canImport(VisionKit) && canImport(UIKit)
import AVFoundation
import UIKit
import VisionKit
#endif

struct PairingFlowView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var inputText = ""
    @State private var deviceLabel = "My phone"
    @State private var parsed: PairingPayload?
    @State private var step: Step = .entry
    @State private var errorMessage: String?
    @State private var statusMessage = "Waiting for approval on the computer."
    @State private var connectionTask: Task<Void, Never>?
    @State private var pairingTransport = URLSessionPairingTransport()
    @State private var isScannerPresented = false
    @State private var scannerMessage: String?

    private enum Step {
        case entry
        case confirmation
        case waiting
        case complete
    }

    var body: some View {
        NavigationStack {
            Group {
                switch step {
                case .entry:
                    entryContent
                case .confirmation:
                    confirmationContent
                case .waiting:
                    waitingContent
                case .complete:
                    completionContent
                }
            }
            .navigationTitle("Connect this phone")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(step == .waiting ? "Cancel" : "Close") {
                        if step == .waiting {
                            cancelFlow()
                        } else {
                            clearSensitiveState()
                            dismiss()
                        }
                    }
                }
            }
            .sheet(isPresented: $isScannerPresented) {
                scannerSheet
            }
            .onDisappear {
                connectionTask?.cancel()
                clearSensitiveState()
            }
        }
    }

    private var entryContent: some View {
        Form {
            Section {
                Text("Scan a code from your computer, or paste or type the pairing text.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
#if os(iOS) && canImport(AVFoundation) && canImport(VisionKit) && canImport(UIKit)
                Button {
                    requestCameraAndScan()
                } label: {
                    Label("Scan a code", systemImage: "qrcode.viewfinder")
                }
                if let scannerMessage {
                    Text(scannerMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
#endif
                TextField("Paste or type pairing text", text: $inputText, axis: .vertical)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .lineLimit(3...6)
                    .accessibilityLabel("Pairing text")
            }

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                    Button("Start again") {
                        resetEntry()
                    }
                }
            }

            Section {
                Button("Continue") {
                    prepareConfirmation()
                }
                .disabled(inputText.isEmpty)
            }
        }
    }

    private var confirmationContent: some View {
        Form {
            if let parsed {
                Section("Computer") {
                    LabeledContent("Name", value: parsed.displayName)
                    LabeledContent("Address", value: parsed.baseURL)
                }
                Section("Your phone") {
                    TextField("Device name", text: $deviceLabel)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .onChange(of: deviceLabel) { _, updated in
                            guard updated.unicodeScalars.count > 64 else { return }
                            deviceLabel = PairingPayloadParser.boundedDeviceLabel(updated)
                        }
                    Text("The computer chooses whether this phone can only view or can make changes when it approves. It starts with view-only unless the computer explicitly allows changes.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                }
                Section {
                    Button("Connect this phone") {
                        beginConnection()
                    }
                    .disabled(PairingPayloadParser.validateDeviceLabel(deviceLabel) == nil)
                }
            }
        }
    }

    private var waitingContent: some View {
        VStack(spacing: 18) {
            ProgressView()
            Text(statusMessage)
                .font(.headline)
                .multilineTextAlignment(.center)
            Text("Keep this screen open. You can cancel at any time.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Cancel", role: .cancel) {
                cancelFlow()
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var completionContent: some View {
        VStack(spacing: 18) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(.green)
            Text("This phone is connected.")
                .font(.headline)
            Button("Done") {
                dismiss()
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func prepareConfirmation() {
        errorMessage = nil
        do {
            let existing = state.registry.environments.map {
                ExistingPairingConnection(
                    bridgeURL: $0.bridgeUrl,
                    environmentID: $0.identity?.id)
            }
            let value = try PairingFlowRunner(transport: pairingTransport)
                .prepare(inputText, existing: existing)
            parsed = value
            inputText = ""
            step = .confirmation
        } catch let error as PairingFlowError {
            errorMessage = error.localizedDescription
        } catch {
            errorMessage = PairingFlowError.malformed.localizedDescription
        }
    }

    private func beginConnection() {
        guard let parsed,
              let cleanLabel = PairingPayloadParser.validateDeviceLabel(deviceLabel) else {
            errorMessage = PairingFlowError.invalidDeviceLabel.localizedDescription
            return
        }
        errorMessage = nil
        step = .waiting
        statusMessage = "Waiting for approval on the computer."
        let runner = PairingFlowRunner(transport: pairingTransport)
        connectionTask = Task { @MainActor in
            do {
                let completion = try await runner.run(
                    payload: parsed,
                    deviceLabel: cleanLabel,
                    onWaiting: {
                        statusMessage = "Waiting for approval on the computer."
                    })
                try Task.checkCancellation()
                let saved = state.addPairedEnvironment(
                    bridgeURL: parsed.baseURL,
                    identity: completion.identity,
                    deviceID: completion.deviceID,
                    deviceLabel: completion.deviceLabel,
                    scope: completion.scope,
                    deviceCredential: completion.deviceCredential)
                guard saved else {
                    fail(PairingFlowError.requestFailed)
                    return
                }
                clearSensitiveState()
                step = .complete
            } catch is CancellationError {
                resetEntry()
            } catch let error as PairingFlowError {
                fail(error)
            } catch {
                fail(.requestFailed)
            }
        }
    }

    private func fail(_ error: PairingFlowError) {
        connectionTask = nil
        clearSensitiveState()
        step = .entry
        inputText = ""
        deviceLabel = "My phone"
        errorMessage = error.localizedDescription
    }

    private func cancelFlow() {
        connectionTask?.cancel()
        connectionTask = nil
        resetEntry()
    }

    private func resetEntry() {
        connectionTask?.cancel()
        connectionTask = nil
        clearSensitiveState()
        inputText = ""
        deviceLabel = "My phone"
        errorMessage = nil
        step = .entry
    }

    private func clearSensitiveState() {
        parsed = nil
        inputText = ""
        deviceLabel = ""
    }

#if os(iOS) && canImport(AVFoundation) && canImport(VisionKit) && canImport(UIKit)
    private var scannerSheet: some View {
        NavigationStack {
            Group {
                if DataScannerViewController.isSupported
                    && DataScannerViewController.isAvailable {
                    PairingQRScanner(onScan: { value in
                        inputText = value
                        isScannerPresented = false
                        prepareConfirmation()
                    }, onUnavailable: {
                        isScannerPresented = false
                        scannerMessage = "Camera scanning isn’t available. Paste or type the text instead."
                    })
                    .ignoresSafeArea()
                } else {
                    ContentUnavailableView(
                        "Camera scanning isn’t available",
                        systemImage: "camera",
                        description: Text("Paste or type the text instead."))
                }
            }
            .navigationTitle("Scan a code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { isScannerPresented = false }
                }
            }
            .presentationDetents([.large])
        }
    }

    private func requestCameraAndScan() {
        guard DataScannerViewController.isSupported else {
            scannerMessage = "Camera scanning isn’t available. Paste or type the text instead."
            return
        }
        AVCaptureDevice.requestAccess(for: .video) { authorized in
            DispatchQueue.main.async {
                guard authorized, DataScannerViewController.isAvailable else {
                    scannerMessage = "Camera access is off. Paste or type the text instead."
                    return
                }
                scannerMessage = nil
                isScannerPresented = true
            }
        }
    }
#else
    private var scannerSheet: some View {
        Text("Paste or type the text instead.")
    }
#endif
}

#if os(iOS) && canImport(AVFoundation) && canImport(VisionKit) && canImport(UIKit)
private struct PairingQRScanner: UIViewControllerRepresentable {
    var onScan: (String) -> Void
    var onUnavailable: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onScan: onScan)
    }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isPinchToZoomEnabled: false,
            isGuidanceEnabled: true,
            isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        do {
            try scanner.startScanning()
        } catch {
            DispatchQueue.main.async { onUnavailable() }
        }
        return scanner
    }

    func updateUIViewController(_ uiViewController: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(
        _ uiViewController: DataScannerViewController,
        coordinator: Coordinator
    ) {
        uiViewController.stopScanning()
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        private let onScan: (String) -> Void
        private var delivered = false

        init(onScan: @escaping (String) -> Void) {
            self.onScan = onScan
        }

        func dataScanner(
            _ dataScanner: DataScannerViewController,
            didAdd addedItems: [RecognizedItem],
            allItems: [RecognizedItem]
        ) {
            guard !delivered,
                  let text = addedItems.compactMap({ item -> String? in
                      guard case .barcode(let barcode) = item else { return nil }
                      return barcode.payloadStringValue
                  }).first else {
                return
            }
            delivered = true
            DispatchQueue.main.async { onScan(text) }
        }
    }
}
#endif
