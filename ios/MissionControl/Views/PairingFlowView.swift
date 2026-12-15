import SwiftUI
#if os(iOS)
import AVFoundation
import UIKit
import Vision
import VisionKit
#endif

/// "Connect this phone": scan the code the computer shows, or type
/// it — one reader and one flow either way. Nothing is sent anywhere
/// until the person has seen which computer and which address the
/// code names and tapped to connect. The camera is only an easier
/// way to enter the same code: where there is no camera, or its use
/// was declined, typing is right there, never a dead end.
struct PairingFlowView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = PairingFlowModel()
    @State private var typedCode = ""
    @State private var isScannerPresented = false
    @State private var cameraMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                switch model.stage {
                case .entering:
                    enteringSections
                case .confirming(let confirmation):
                    confirmingSections(confirmation)
                case .working:
                    Section {
                        HStack(spacing: 12) {
                            ProgressView()
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Waiting for approval on the computer")
                                Text("Approve this device there. The computer chooses whether it can only view or can also make changes.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Button("Cancel", role: .destructive) {
                            model.cancelWork()
                        }
                    }
                case .connected(let name, let detail):
                    Section {
                        Label("Connected to \(name)", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Done") { dismiss() }
                    }
                }
                if let problem = model.problem {
                    Section {
                        Text(problem)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(PairingFlowModel.title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .disabled(model.isWorking)
                }
            }
            .interactiveDismissDisabled(model.isWorking)
            .onDisappear { model.abandon() }
            // Unconditional sheet, guarded content: a platform check
            // inside a modifier chain is not something either target
            // should have to parse. Where there is no scanner the
            // sheet is never presented.
            .sheet(isPresented: $isScannerPresented) {
                #if os(iOS)
                NavigationStack {
                    PairingScannerView { text in
                        isScannerPresented = false
                        model.submit(text: text, existing: state.registry.environments)
                    }
                    .ignoresSafeArea()
                    .navigationTitle("Scan the code")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") { isScannerPresented = false }
                        }
                    }
                }
                #else
                EmptyView()
                #endif
            }
        }
    }

    @ViewBuilder
    private var enteringSections: some View {
        Section {
            Text("On the computer, start connecting a device. It shows a code that works for a couple of minutes. Scan it here, or type it below.")
                .font(.caption)
                .foregroundStyle(.secondary)
            #if os(iOS)
            if PairingScannerView.isSupported {
                Button {
                    openScanner()
                } label: {
                    Label("Scan the code", systemImage: "qrcode.viewfinder")
                }
                if let cameraMessage {
                    Text(cameraMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            #endif
        }
        Section("Or type the code") {
            TextEditor(text: $typedCode)
                .frame(minHeight: 90)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Button("Check the code") {
                let text = typedCode
                typedCode = ""
                model.submit(text: text, existing: state.registry.environments)
            }
            .disabled(typedCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    @ViewBuilder
    private func confirmingSections(_ confirmation: PairingConfirmation) -> some View {
        Section("Connect to this computer?") {
            LabeledContent("Computer", value: confirmation.computerName)
            LabeledContent("Address", value: confirmation.address)
            LabeledContent(
                "Code works until",
                value: confirmation.expiresAt.formatted(date: .omitted, time: .standard))
            Text("Nothing has been sent yet. The computer chooses whether this device can only view or can also make changes, when you approve there — view-only unless you allow changes on the computer. There is no number to compare, so check the name and address here, and the device name the computer shows.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Section("Name for this device") {
            TextField("Device name", text: $model.deviceLabel)
                .autocorrectionDisabled()
            Text("The computer shows this name when it asks you to approve.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Section {
            Button("Connect") {
                model.confirm(existing: state.registry.environments) { success in
                    guard let id = state.addPairedEnvironment(success) else {
                        return nil
                    }
                    state.selectEnvironment(id: id)
                    return id
                }
            }
            Button("Start over", role: .destructive) {
                model.startOver()
            }
        }
    }

    #if os(iOS)
    private func openScanner() {
        cameraMessage = nil
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            isScannerPresented = true
        case .notDetermined:
            Task {
                if await AVCaptureDevice.requestAccess(for: .video) {
                    isScannerPresented = true
                } else {
                    cameraMessage = "The camera is off for this app, so type the code below instead."
                }
            }
        default:
            cameraMessage = "The camera is off for this app, so type the code below instead."
        }
    }
    #endif
}

// MARK: - Model

@MainActor
final class PairingFlowModel: ObservableObject {
    enum Stage: Equatable {
        case entering
        case confirming(PairingConfirmation)
        case working
        case connected(name: String, detail: String)
    }

    @Published private(set) var stage: Stage = .entering
    @Published private(set) var problem: String?
    @Published var deviceLabel: String = PairingFlowModel.genericDeviceName

    private let session = PairingSession()
    private var work: Task<Void, Never>?

    var isWorking: Bool { stage == .working }

    static var title: String {
        #if os(visionOS)
        "Connect this device"
        #else
        "Connect this phone"
        #endif
    }

    /// A generic name, never the person's own device name.
    static var genericDeviceName: String {
        #if os(visionOS)
        "Vision Pro"
        #elseif os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #else
        "This device"
        #endif
    }

    func submit(text: String, existing: [EnvironmentEntry]) {
        problem = nil
        do {
            stage = .confirming(try session.submit(text: text, existing: existing))
        } catch let failure as PairingProblem {
            stage = .entering
            problem = failure.plainMessage
        } catch {
            stage = .entering
            problem = PairingProblem.codeMalformed.plainMessage
        }
    }

    func confirm(
        existing: [EnvironmentEntry],
        save: @escaping (PairingSuccess) -> String?
    ) {
        guard case .confirming(let confirmation) = stage else { return }
        problem = nil
        stage = .working
        let label = deviceLabel
        work = Task {
            do {
                let success = try await session.confirm(
                    deviceLabel: label, existing: existing)
                if save(success) != nil {
                    stage = .connected(
                        name: success.suggestedName,
                        detail: success.metadata.scope == .read
                            ? "This device can view the board. The computer approved viewing only."
                            : "The computer allowed changes too. Changes stay off here until you check the connection and allow them in Settings.")
                } else {
                    stage = .entering
                    problem = "The connection couldn't be saved on this device, so nothing was kept. Start again on the computer."
                }
            } catch let failure as PairingProblem {
                // A name the person can fix goes back to the same
                // confirmation; anything else is a clean restart.
                stage = failure == .invalidDeviceLabel
                    ? .confirming(confirmation) : .entering
                problem = failure.plainMessage
            } catch {
                stage = .entering
                problem = PairingProblem.unreachable.plainMessage
            }
            work = nil
        }
    }

    func cancelWork() {
        work?.cancel()
    }

    func startOver() {
        session.abandon()
        stage = .entering
        problem = nil
    }

    func abandon() {
        work?.cancel()
        session.abandon()
    }
}

// MARK: - Camera, where the platform has one

#if os(iOS)
/// The system code scanner. It delivers the first code it reads and
/// nothing else; the same strict reader then decides whether that
/// code is a connection code at all. Unsupported hardware and the
/// simulator simply never offer it, and typing remains.
struct PairingScannerView: UIViewControllerRepresentable {
    var onCode: (String) -> Void

    static var isSupported: Bool {
        DataScannerViewController.isSupported && DataScannerViewController.isAvailable
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onCode: onCode)
    }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isPinchToZoomEnabled: true,
            isGuidanceEnabled: true,
            isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(
        _ scanner: DataScannerViewController,
        context: Context
    ) {
        context.coordinator.onCode = onCode
    }

    static func dismantleUIViewController(
        _ scanner: DataScannerViewController,
        coordinator: Coordinator
    ) {
        scanner.stopScanning()
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var onCode: (String) -> Void
        private var delivered = false

        init(onCode: @escaping (String) -> Void) {
            self.onCode = onCode
        }

        func dataScanner(
            _ dataScanner: DataScannerViewController,
            didAdd addedItems: [RecognizedItem],
            allItems: [RecognizedItem]
        ) {
            guard !delivered else { return }
            for item in addedItems {
                if case .barcode(let barcode) = item,
                   let text = barcode.payloadStringValue {
                    delivered = true
                    // The flow it feeds is main-actor state, whatever
                    // queue the scanner calls back on.
                    let callback = onCode
                    Task { @MainActor in callback(text) }
                    return
                }
            }
        }
    }
}
#endif
