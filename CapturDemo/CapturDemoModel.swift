//
//  CapturDemoModel.swift
//  CapturDemo
//

import AVFoundation
import CapturSDK
import Combine

/// Owns the entire CapturSDK lifecycle for one capture flow:
/// prepare a session → prepare the camera → receive events → retake or reset.
/// Everything the SDK reports flows out through the published properties below.
@MainActor
final class CapturDemoModel: ObservableObject {
    // One Captur instance for the lifetime of the app, set by `initialise()`.
    // Initialisation is async and networked: it fetches the SDK configuration
    // from Captur, so the device must be online the first time it succeeds in
    // each app launch.
    private var captur: Captur?

    // Chosen when the session is prepared; the camera reuses its location.
    // The SDK never reads GPS — the app supplies every coordinate.
    private var useCase: UseCase = .eBikeParking

    @Published private(set) var session: CapturSession?
    @Published private(set) var cameraController: CapturCameraController?

    /// Latest prediction — refreshed on every camera frame while capturing.
    @Published private(set) var latestPrediction: CapturPrediction?

    /// The capture outcome: image data, decision, and what triggered it.
    /// Non-nil means a capture finished.
    @Published private(set) var finalDecision: CapturFinalDecision?

    @Published private(set) var errorMessage: String?

    /// True when the current attempt ended without an image. The shutter then
    /// starts a new attempt instead of capturing.
    @Published private(set) var attemptFailed = false

    /// True while `prepareSession` runs — the heaviest call (it downloads
    /// the policy model), so the UI shows a spinner for it.
    @Published private(set) var isPreparingSession = false

    /// When true, the camera is prepared with auto-capture disabled
    /// (`CapturCameraConfiguration.disableAuto`): consecutive good frames no
    /// longer finish the capture automatically. The manual shutter and the
    /// SDK-managed timeout still do.
    @Published var isAutoCaptureDisabled = false

    /// Whether the camera screen is on screen. Separate from
    /// `cameraController`: dismissing the camera keeps the controller alive
    /// so the same camera can be resumed later.
    @Published private(set) var isCameraPresented = false

    /// True while `Captur.initialise` runs — the UI shows a startup spinner.
    @Published private(set) var isInitialising = false

    /// True once the SDK is ready; sessions can be prepared.
    @Published private(set) var isInitialised = false

    /// Before everything — `Captur.initialise(apiKey:)`, once per app launch.
    /// Failures (no connectivity, server errors) are retryable: just call
    /// this again. A same-key retry shares the SDK's single initialisation.
    func initialise() async {
        guard !isInitialised, !isInitialising else { return }

        errorMessage = nil
        isInitialising = true
        defer { isInitialising = false }

        do {
            captur = try await Captur.initialise(
                apiKey: "<YOUR_CAPTUR_API_KEY>"
            )
            isInitialised = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Step 1 — `captur.prepareSession`. Authenticates with the API key and
    /// downloads the policy model for the use case, so call it ahead of
    /// capture. A session is single-use: once its camera closes, prepare a
    /// new one.
    func prepareSession(for useCase: UseCase) async {
        guard let captur else { return }

        self.useCase = useCase
        errorMessage = nil
        isPreparingSession = true
        defer { isPreparingSession = false }

        do {
            session = try await captur.prepareSession(
                policyType: useCase.policyType,
                location: useCase.demoLocation,
                reference: "ios-demo-"+UUID().uuidString
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Step 2 — `session.prepareCamera`. Loads the downloaded models and
    /// returns the controller that `CapturCameraScreen` renders. Live
    /// predictions arrive through `onPrediction`, and the end of each capture
    /// attempt through `onAttemptFinished`.
    func prepareCamera() async {
        guard let session else { return }

        errorMessage = nil
        latestPrediction = nil
        finalDecision = nil
        attemptFailed = false

        // The SDK checks camera permission but never prompts for it;
        // without this request it would throw .cameraPermissionMissing.
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            errorMessage = "Camera access is required."
            return
        }

        do {
            cameraController = try await session.prepareCamera(
                location: useCase.demoLocation,
                configuration: CapturCameraConfiguration(disableAuto: isAutoCaptureDisabled),
                onPrediction: { [weak self] result in
                    self?.handlePrediction(result)
                },
                onAttemptFinished: { [weak self] result in
                    self?.handleAttemptFinished(result)
                }
            )
            isCameraPresented = true
        } catch {
            errorMessage = error.localizedDescription
            // These errors end the session; Prepare Session starts a new one.
            switch error as? CapturCameraControllerError {
            case .sessionClosed?, .sessionExpired?, .invalidModel?, .modelLoadFailed?:
                self.session = nil
            default:
                break
            }
        }
    }

    /// Re-presents the camera screen with the existing controller. A session
    /// allows one camera at a time — preparing a second one throws
    /// `.cameraAlreadyActive` — so resuming means remounting the same one.
    func resumeCamera() {
        guard cameraController != nil else { return }

        errorMessage = nil
        latestPrediction = nil
        isCameraPresented = true
    }

    /// Discards the captured result and resumes the still-open camera —
    /// valid only while `CapturCameraScreen` remains mounted.
    func retake() {
        guard let cameraController else { return }

        errorMessage = nil

        do {
            try cameraController.retake()
            latestPrediction = nil
            finalDecision = nil
            attemptFailed = false
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Manual shutter. The final image and decision arrive through
    /// `onAttemptFinished`, not as a return value.
    func captureImage() async {
        guard let cameraController else { return }

        // After a failed attempt, the shutter starts a new one.
        if attemptFailed {
            retake()
            return
        }

        errorMessage = nil

        do {
            try await cameraController.captureImage()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // Camera hardware controls. Unsupported combinations (e.g. torch on the
    // front camera) throw; the message is surfaced like any other error.

    func toggleTorch() async {
        guard let cameraController else { return }

        errorMessage = nil

        do {
            try await cameraController.toggleTorch()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func togglePosition() async {
        guard let cameraController else { return }

        errorMessage = nil

        do {
            try await cameraController.togglePosition()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func toggleLens() async {
        guard let cameraController else { return }

        errorMessage = nil

        do {
            try await cameraController.toggleLens()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func toggleZoom() async {
        guard let cameraController else { return }

        errorMessage = nil

        do {
            try await cameraController.toggleZoom()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Hides the camera without ending anything: the controller stays alive
    /// and the session still counts it as its active camera, so the same
    /// camera can be resumed with `resumeCamera()`.
    func dismissCamera() {
        isCameraPresented = false
        latestPrediction = nil
        errorMessage = nil
    }

    /// Ends the flow for good — only the review screen offers this. Clearing
    /// `cameraController` unmounts `CapturCameraScreen`, and the app must
    /// also call `close()` on the controller, which closes the session with
    /// it. The next attempt starts over with a fresh one.
    func closeSession() async {
        let controller = cameraController
        isCameraPresented = false
        session = nil
        cameraController = nil
        latestPrediction = nil
        finalDecision = nil
        errorMessage = nil
        attemptFailed = false
        await controller?.close()
    }

    /// Live predictions, delivered on the main actor while the camera runs.
    private func handlePrediction(_ result: Result<CapturPrediction, CapturPredictionError>) {
        switch result {
        case .success(let prediction):
            latestPrediction = prediction

        case .failure(.imageCaptureFailed):
            // A manual capture failed; the attempt continues.
            errorMessage = CapturPredictionError.imageCaptureFailed.localizedDescription

        case .failure:
            // A frame couldn't be analysed; analysis continues.
            break
        }
    }

    /// The end of each capture attempt, delivered on the main actor.
    private func handleAttemptFinished(_ result: Result<CapturFinalDecision, CapturCameraError>) {
        switch result {
        case .success(let decision):
            // Capture complete — manual shutter, timeout, or a run of
            // consistently good frames (see decision.trigger).
            finalDecision = decision

        case .failure(let error):
            errorMessage = error.localizedDescription
            attemptFailed = true
        }
    }
}
