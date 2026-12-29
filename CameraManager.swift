import AVFoundation
import CoreMedia
import Photos
import UIKit

struct CameraLens: Identifiable, Equatable {
    let id: String
    let title: String
}

final class CameraManager: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate {
    @Published private(set) var isSessionRunning = false
    @Published private(set) var hasCameraAccess = false
    @Published private(set) var isCapturing = false
    @Published private(set) var lastPhotoURL: URL?
    @Published private(set) var availableLenses: [CameraLens] = []
    @Published private(set) var selectedLensID: String?
    @Published var errorMessage: String?

    @Published var isProRAW = false
    @Published var isManual = false
    @Published var selectedLook: ColorLook = .hasselblad
    @Published var showGrid = false

    @Published var isoValue: Int = 0
    @Published var shutterValue: Double = 0
    @Published var focusValue: Float = 0.5
    @Published var whiteBalanceValue: Int = 0

    let session = AVCaptureSession()
    let photoOutput = AVCapturePhotoOutput()

    private var device: AVCaptureDevice?
    private var deviceInput: AVCaptureDeviceInput?
    private var lensDevices: [String: AVCaptureDevice] = [:]
    private var isConfigured = false
    private var currentCaptureIsRAW = false
    private var currentCaptureLook: ColorLook = .hasselblad
    private var hasStarted = false

    private let sessionQueue = DispatchQueue(label: "com.lumen.camera.session")

    override init() {
        super.init()
    }

    func start() {
        guard !hasStarted else { return }
        hasStarted = true

        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            guard let self else { return }
            DispatchQueue.main.async {
                self.hasCameraAccess = granted
                if !granted {
                    self.errorMessage = "Camera access is needed to capture photos."
                }
            }
            guard granted else { return }

            self.sessionQueue.async {
                self.configureSession()
                if !self.session.isRunning {
                    self.session.startRunning()
                }
                DispatchQueue.main.async {
                    self.isSessionRunning = self.session.isRunning
                }
            }
        }
    }

    private func configureSession() {
        guard !isConfigured else { return }
        session.beginConfiguration()
        session.sessionPreset = .photo
        defer { session.commitConfiguration() }

        do {
            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
                throw CameraError.deviceUnavailable
            }
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else {
                throw CameraError.cannotAddInput
            }
            session.addInput(input)
            self.device = device
            self.deviceInput = input

            guard session.canAddOutput(photoOutput) else {
                throw CameraError.cannotAddOutput
            }
            if !session.outputs.contains(photoOutput) {
                session.addOutput(photoOutput)
            }
            configurePhotoOutput()
            updateAvailableLenses(position: .back, selectedDevice: device)
            isConfigured = true
        } catch {
            DispatchQueue.main.async {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    private func configurePhotoOutput() {
        guard let device else {
            photoOutput.isAppleProRAWEnabled = false
            return
        }
        let supportedDimensions = device.activeFormat.supportedMaxPhotoDimensions
        guard !supportedDimensions.isEmpty else {
            photoOutput.isAppleProRAWEnabled = false
            return
        }

        let pixelCount: (CMVideoDimensions) -> Int64 = {
            Int64($0.width) * Int64($0.height)
        }
        let largestDimensions = supportedDimensions.max {
            pixelCount($0) < pixelCount($1)
        }
        let jpegDimensions = supportedDimensions
            .filter { pixelCount($0) <= 12_000_000 }
            .max { pixelCount($0) < pixelCount($1) } ?? supportedDimensions.min {
                pixelCount($0) < pixelCount($1)
            }
        guard let largestDimensions, let jpegDimensions else {
            photoOutput.isAppleProRAWEnabled = false
            return
        }

        let supportsProRAW = photoOutput.isAppleProRAWSupported
            && photoOutput.availableRawPhotoPixelFormatTypes.contains {
                AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
            }
        let useProRAW = isProRAW && supportsProRAW
        photoOutput.isAppleProRAWEnabled = false
        photoOutput.maxPhotoDimensions = useProRAW ? largestDimensions : jpegDimensions
        photoOutput.isAppleProRAWEnabled = useProRAW
    }

    func setProRAW(_ enabled: Bool) {
        isProRAW = enabled
        sessionQueue.async {
            self.configurePhotoOutput()
        }
    }

    func capture() {
        guard !isCapturing else { return }
        guard isSessionRunning else {
            errorMessage = "The camera is still starting. Try capturing again in a moment."
            return
        }
        isCapturing = true
        currentCaptureIsRAW = false
        currentCaptureLook = selectedLook
        lastPhotoURL = nil
        errorMessage = nil

        sessionQueue.async {
            guard self.session.isRunning else {
                DispatchQueue.main.async {
                    self.isCapturing = false
                    self.errorMessage = "The camera stopped before the photo could be captured."
                }
                return
            }

            let rawFormat = self.photoOutput.availableRawPhotoPixelFormatTypes.first {
                AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
            }
            let settings: AVCapturePhotoSettings
            if self.isProRAW,
               self.photoOutput.isAppleProRAWEnabled,
               let rawFormat {
                settings = AVCapturePhotoSettings(rawPixelFormatType: rawFormat)
                self.currentCaptureIsRAW = true
            } else {
                settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
            }

            settings.maxPhotoDimensions = self.photoOutput.maxPhotoDimensions
            settings.photoQualityPrioritization = self.photoOutput.maxPhotoQualityPrioritization
            settings.flashMode = .off
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    func setManual(_ enabled: Bool) {
        isManual = enabled
        sessionQueue.async {
            guard let device = self.device else { return }
            do {
                try device.lockForConfiguration()
                if enabled {
                    if device.isExposureModeSupported(.locked) {
                        device.exposureMode = .locked
                    }
                    if device.isFocusModeSupported(.locked) {
                        device.focusMode = .locked
                    }
                    if device.isWhiteBalanceModeSupported(.locked) {
                        device.whiteBalanceMode = .locked
                    }
                } else {
                    if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                    }
                    if device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }
                    if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                        device.whiteBalanceMode = .continuousAutoWhiteBalance
                    }
                }
                device.unlockForConfiguration()
            } catch {
                // The device may be busy; the next change will retry.
            }
        }
    }

    func setExposure(iso: Int, shutter: Double) {
        guard iso > 0, shutter > 0 else { return }

        sessionQueue.async {
            guard let device = self.device else { return }
            do {
                try device.lockForConfiguration()
                if device.isExposureModeSupported(.custom) {
                    let requestedDuration = CMTimeMakeWithSeconds(
                        shutter,
                        preferredTimescale: 1_000_000_000
                    )
                    let minDuration = device.activeFormat.minExposureDuration
                    let maxDuration = device.activeFormat.maxExposureDuration
                    let duration: CMTime
                    if CMTimeCompare(requestedDuration, minDuration) < 0 {
                        duration = minDuration
                    } else if CMTimeCompare(requestedDuration, maxDuration) > 0 {
                        duration = maxDuration
                    } else {
                        duration = requestedDuration
                    }
                    let boundedISO = min(max(Float(iso), device.activeFormat.minISO),
                                         device.activeFormat.maxISO)
                    device.setExposureModeCustom(duration: duration, iso: boundedISO) { actualDuration in
                        DispatchQueue.main.async {
                            self.isoValue = Int(boundedISO)
                            self.shutterValue = CMTimeGetSeconds(actualDuration)
                        }
                    }
                }
                device.unlockForConfiguration()
            } catch {
                // Ignore invalid manual values for this lens/format.
            }
        }
    }

    func setFocus(_ value: Float) {
        let boundedValue = min(max(value, 0), 1)
        focusValue = boundedValue
        sessionQueue.async {
            guard let device = self.device,
                  device.isLockingFocusWithCustomLensPositionSupported else { return }
            do {
                try device.lockForConfiguration()
                if device.isFocusModeSupported(.locked) {
                    device.setFocusModeLocked(lensPosition: boundedValue)
                }
                device.unlockForConfiguration()
            } catch {
                // Ignore unsupported lens positions.
            }
        }
    }

    func setWhiteBalance(temperature: Int, tint: Int = 0) {
        whiteBalanceValue = temperature
        sessionQueue.async {
            guard let device = self.device,
                  device.isWhiteBalanceModeSupported(.locked) else { return }
            do {
                try device.lockForConfiguration()
                let values = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(
                    temperature: Float(temperature),
                    tint: Float(tint)
                )
                let gains = device.deviceWhiteBalanceGains(for: values)
                device.setWhiteBalanceModeLocked(with: gains)
                device.unlockForConfiguration()
            } catch {
                // Ignore white-balance values outside the lens range.
            }
        }
    }

    func switchLens(to lensID: String) {
        sessionQueue.async {
            do {
                guard let newDevice = self.lensDevices[lensID] else {
                    throw CameraError.lensUnavailable
                }
                guard newDevice.uniqueID != self.device?.uniqueID else { return }
                let newInput = try AVCaptureDeviceInput(device: newDevice)
                let oldInput = self.deviceInput
                self.session.beginConfiguration()
                if let oldInput {
                    self.session.removeInput(oldInput)
                }
                guard self.session.canAddInput(newInput) else {
                    if let oldInput, self.session.canAddInput(oldInput) {
                        self.session.addInput(oldInput)
                    }
                    self.session.commitConfiguration()
                    throw CameraError.cannotAddInput
                }
                self.session.addInput(newInput)
                self.device = newDevice
                self.deviceInput = newInput
                self.configurePhotoOutput()
                self.session.commitConfiguration()
                DispatchQueue.main.async {
                    self.selectedLensID = lensID
                }
            } catch {
                DispatchQueue.main.async {
                    self.errorMessage = "Could not switch lenses: \(error.localizedDescription)"
                }
            }
        }
    }

    private func updateAvailableLenses(
        position: AVCaptureDevice.Position,
        selectedDevice: AVCaptureDevice
    ) {
        let devices = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTelephotoCamera],
            mediaType: .video,
            position: position
        ).devices

        let sortedDevices = devices.sorted {
            lensOrder(for: $0.deviceType) < lensOrder(for: $1.deviceType)
        }
        lensDevices = Dictionary(uniqueKeysWithValues: sortedDevices.map { ($0.uniqueID, $0) })
        let lenses = sortedDevices.map {
            CameraLens(id: $0.uniqueID, title: lensTitle(for: $0.deviceType))
        }
        DispatchQueue.main.async {
            self.availableLenses = lenses
            self.selectedLensID = selectedDevice.uniqueID
        }
    }

    private func lensOrder(for deviceType: AVCaptureDevice.DeviceType) -> Int {
        switch deviceType {
        case .builtInUltraWideCamera: return 0
        case .builtInWideAngleCamera: return 1
        case .builtInTelephotoCamera: return 2
        default: return 3
        }
    }

    private func lensTitle(for deviceType: AVCaptureDevice.DeviceType) -> String {
        switch deviceType {
        case .builtInUltraWideCamera: return "0.5×"
        case .builtInWideAngleCamera: return "1×"
        case .builtInTelephotoCamera: return "Tele"
        default: return "Lens"
        }
    }
}

extension CameraManager {
    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        guard error == nil else {
            DispatchQueue.main.async {
                self.isCapturing = false
                self.errorMessage = error?.localizedDescription ?? "Capture failed."
            }
            return
        }

        guard let data = photo.fileDataRepresentation() else {
            DispatchQueue.main.async {
                self.isCapturing = false
                self.errorMessage = "Could not read the captured photo."
            }
            return
        }
        let isRaw = photo.isRawPhoto

        if !isRaw && currentCaptureIsRAW {
            // Processed duplicate of a RAW/ProRAW capture; the DNG is the deliverable.
            return
        }

        let ext = isRaw ? "dng" : "jpg"
        let filename = "Lumen-\(UUID().uuidString).\(ext)"
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folder = documents.appendingPathComponent("Lumen", isDirectory: true)
        let outputData: Data
        let outputURL = folder.appendingPathComponent(filename)
        var processingWarning: String?

        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if isRaw {
                try data.write(to: outputURL, options: .atomic)
                outputData = data
            } else {
                try data.write(to: outputURL, options: .atomic)
                do {
                    guard let jpeg = ColorGrade.jpegData(currentCaptureLook, from: data) else {
                        throw CameraError.cannotProcessPhoto
                    }
                    try jpeg.write(to: outputURL, options: .atomic)
                    outputData = jpeg
                } catch {
                    outputData = data
                    processingWarning = "Photo saved without the selected look: \(error.localizedDescription)"
                }
            }

            let warning = processingWarning
            DispatchQueue.main.async {
                self.lastPhotoURL = outputURL
                self.isCapturing = false
                self.errorMessage = warning
                self.saveToPhotos(data: outputData, filename: filename)
            }
        } catch {
            DispatchQueue.main.async {
                self.isCapturing = false
                self.errorMessage = "Could not save photo: \(error.localizedDescription)"
            }
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        DispatchQueue.main.async {
            self.isCapturing = false
            if let error {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    private func saveToPhotos(data: Data, filename: String) {
        guard let usageDescription = Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryAddUsageDescription") as? String,
              !usageDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            reportPhotoSaveError(
                "The photo is saved in Lumen, but Photos export needs NSPhotoLibraryAddUsageDescription in Info.plist."
            )
            return
        }

        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        switch status {
        case .authorized, .limited:
            createPhotoAsset(data: data, filename: filename)
        case .notDetermined:
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] status in
                guard let self else { return }
                guard status == .authorized || status == .limited else {
                    self.reportPhotoSaveError("Photo library access was denied. The photo is saved in Lumen's Documents folder.")
                    return
                }
                self.createPhotoAsset(data: data, filename: filename)
            }
        default:
            reportPhotoSaveError("Photo library access is disabled. The photo is saved in Lumen's Documents folder.")
        }
    }

    private func createPhotoAsset(data: Data, filename: String) {
        PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = filename
            request.addResource(with: .photo, data: data, options: options)
        } completionHandler: { [weak self] success, error in
            guard !success else { return }
            self?.reportPhotoSaveError(
                "Could not save photo to your library: \(error?.localizedDescription ?? "Unknown error")"
            )
        }
    }

    private func reportPhotoSaveError(_ message: String) {
        DispatchQueue.main.async {
            self.errorMessage = message
        }
    }
}

enum CameraError: LocalizedError {
    case deviceUnavailable
    case cannotAddInput
    case cannotAddOutput
    case lensUnavailable
    case cannotProcessPhoto

    var errorDescription: String? {
        switch self {
        case .deviceUnavailable: return "No rear camera is available."
        case .cannotAddInput: return "The camera input could not be added."
        case .cannotAddOutput: return "The photo output could not be added."
        case .lensUnavailable: return "The selected lens is no longer available."
        case .cannotProcessPhoto: return "The selected color look could not be rendered."
        }
    }
}