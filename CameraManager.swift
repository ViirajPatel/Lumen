import AVFoundation
import Photos
import UIKit

final class CameraManager: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate {
    @Published private(set) var isSessionRunning = false
    @Published private(set) var hasCameraAccess = false
    @Published private(set) var isCapturing = false
    @Published private(set) var lastPhotoURL: URL?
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
    private var isConfigured = false
    private var currentCaptureIsRAW = false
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
            guard let device = try AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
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
            isConfigured = true
        } catch {
            DispatchQueue.main.async {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    private func configurePhotoOutput() {
        let supports48 = device?.activeFormat.supportedMaxPhotoDimensions.contains(where: {
            $0.width == 8064 && $0.height == 6048
        }) ?? false

        if isProRAW && photoOutput.isAppleProRAWSupported && supports48 {
            photoOutput.isAppleProRAWEnabled = true
            photoOutput.maxPhotoDimensions = CGImagePropertyDimensions(width: 8064, height: 6048)
        } else {
            photoOutput.isAppleProRAWEnabled = false
            if let device {
                let max = device.activeFormat.supportedMaxPhotoDimensions.max(by: {
                    ($0.width * $0.height) < ($1.width * $1.height)
                })
                if let max {
                    photoOutput.maxPhotoDimensions = max
                }
            }
        }
    }

    func setProRAW(_ enabled: Bool) {
        isProRAW = enabled
        sessionQueue.async {
            self.configurePhotoOutput()
        }
    }

    func capture() {
        guard !isCapturing, isSessionRunning else { return }
        isCapturing = true
        currentCaptureIsRAW = false
        errorMessage = nil

        let settings: AVCapturePhotoSettings
        if isProRAW,
           photoOutput.isAppleProRAWEnabled,
           let rawFormat = photoOutput.availableRawPhotoPixelFormatTypes.first(where: {
               AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
           }) {
            settings = AVCapturePhotoSettings(rawPixelFormatType: rawFormat)
            settings.maxPhotoDimensions = CGImagePropertyDimensions(width: 8064, height: 6048)
            currentCaptureIsRAW = true
        } else {
            settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
            settings.maxPhotoDimensions = photoOutput.maxPhotoDimensions
        }

        settings.photoQualityPrioritization = .quality
        settings.flashMode = .off
        photoOutput.capturePhoto(with: settings, delegate: self)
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
                    if device.isExposureModeSupported(.auto) {
                        device.exposureMode = .auto
                    }
                    if device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }
                    if device.isWhiteBalanceModeSupported(.auto) {
                        device.whiteBalanceMode = .auto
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
        isoValue = iso
        shutterValue = shutter

        sessionQueue.async {
            guard let device = self.device else { return }
            do {
                try device.lockForConfiguration()
                if device.isExposureModeSupported(.locked) {
                    device.exposureMode = .locked
                    let duration = min(max(shutter, device.activeFormat.minExposureDuration),
                                      device.activeFormat.maxExposureDuration)
                    device.exposureDuration = duration
                    device.iso = NSNumber(value: iso)
                }
                device.unlockForConfiguration()
            } catch {
                // Ignore invalid manual values for this lens/format.
            }
        }
    }

    func setFocus(_ value: Float) {
        focusValue = value
        sessionQueue.async {
            guard let device = self.device,
                  device.isLockingFocusWithCustomLensPositionSupported else { return }
            do {
                try device.lockForConfiguration()
                if device.isFocusModeSupported(.locked) {
                    device.setFocusModeLocked(lensPosition: value)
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

    func switchLens(position: AVCaptureDevice.Position) {
        sessionQueue.async {
            do {
                let devices = AVCaptureDevice.DiscoverySession(
                    deviceTypes: [.builtInWideAngleCamera],
                    mediaType: .video,
                    position: position
                ).devices
                guard let newDevice = devices.first,
                      newDevice.deviceID != self.device?.deviceID else { return }

                guard let newInput = try? AVCaptureDeviceInput(device: newDevice),
                      self.session.canAddInput(newInput) else { return }

                self.session.beginConfiguration()
                if let oldInput = self.deviceInput {
                    self.session.removeInput(oldInput)
                }
                self.session.addInput(newInput)
                self.device = newDevice
                self.deviceInput = newInput
                self.configurePhotoOutput()
                self.session.commitConfiguration()
            } catch {
                DispatchQueue.main.async {
                    self.errorMessage = "Could not switch cameras."
                }
            }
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

        guard let data = photo.fileDataRepresentation() else { return }
        let isRaw = photo.isRawPhoto

        if !isRaw && currentCaptureIsRAW {
            // Processed duplicate of a RAW/ProRAW capture; the DNG is the deliverable.
            return
        }

        let ext = isRaw ? "dng" : "jpg"
        let filename = "Lumen-\(Int(Date().timeIntervalSince1970)).\(ext)"
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userPersistentMask).first
            ?? FileManager.default.temporaryDirectory
        let folder = documents.appendingPathComponent("Lumen", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sourceURL = folder.appendingPathComponent(filename)
        let outputData: Data
        let outputURL: URL

        do {
            if isRaw {
                try data.write(to: sourceURL)
                outputData = data
                outputURL = sourceURL
            } else {
                guard let gradedCG = ColorGrade.apply(selectedLook, to: data),
                      let jpeg = UIImage(cgImage: gradedCG).jpegData(compressionQuality: 1.0) else {
                    DispatchQueue.main.async {
                        self.isCapturing = false
                        self.errorMessage = "Could not apply color processing."
                    }
                    return
                }
                try jpeg.write(to: sourceURL)
                outputData = jpeg
                outputURL = sourceURL
            }

            DispatchQueue.main.async {
                self.lastPhotoURL = outputURL
                self.isCapturing = false
                self.saveToPhotos(data: outputData)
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

    private func saveToPhotos(data: Data) {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        switch status {
        case .authorized, .limited:
            PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, data: data, options: nil)
            }
        case .notDetermined:
            PHPhotoLibrary.requestAuthorization { [weak self] status in
                guard status == .authorized || status == .limited else { return }
                self?.saveToPhotos(data: data)
            }
        default:
            break
        }
    }
}

enum CameraError: LocalizedError {
    case deviceUnavailable
    case cannotAddInput
    case cannotAddOutput

    var errorDescription: String? {
        switch self {
        case .deviceUnavailable: return "No rear camera is available."
        case .cannotAddInput: return "The camera input could not be added."
        case .cannotAddOutput: return "The photo output could not be added."
        }
    }
}