import AVFoundation
import CoreMedia
import CoreImage
import CoreVideo
import Photos
import UIKit

struct CameraLens: Identifiable, Equatable {
    let id: String
    let title: String
}

final class CameraManager: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate,
                           AVCaptureVideoDataOutputSampleBufferDelegate,
                           AVCaptureDataOutputSynchronizerDelegate {
    @Published private(set) var isSessionRunning = false
    @Published private(set) var hasCameraAccess = false
    @Published private(set) var isCapturing = false
    @Published private(set) var lastPhotoURL: URL?
    @Published private(set) var availableLenses: [CameraLens] = []
    @Published private(set) var selectedLensID: String?
    @Published private(set) var isDepthBokehAvailable = false
    @Published private(set) var depthStatus = "Checking depth support"
    @Published private(set) var isProRAWAvailable = false
    @Published private(set) var rawMegapixels = 0
    @Published private(set) var photoMegapixels = 0
    @Published private(set) var fastestShutterDuration = 1.0 / 8000.0
    @Published var errorMessage: String?

    @Published private(set) var isProRAW = true
    @Published var isManual = false
    @Published private(set) var selectedLook: ColorLook = .hasselblad
    @Published var showGrid = false
    @Published private(set) var isBokehEnabled = false
    @Published private(set) var bokehStrength: Double = 0.55

    @Published var isoValue: Int = 0
    @Published var shutterValue: Double = 0
    @Published var focusValue: Float = 0.5
    @Published var whiteBalanceValue: Int = 0

    let session = AVCaptureSession()
    let photoOutput = AVCapturePhotoOutput()
    let previewModel = CameraPreviewModel()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let depthOutput = AVCaptureDepthDataOutput()
    private var dataOutputSynchronizer: AVCaptureDataOutputSynchronizer?

    private var device: AVCaptureDevice?
    private var deviceInput: AVCaptureDeviceInput?
    private var lensDevices: [String: AVCaptureDevice] = [:]
    private var logicalWideDevice: AVCaptureDevice?
    private var isConfigured = false
    private var currentCaptureIsRAW = false
    private var currentCaptureLook: ColorLook = .hasselblad
    private var hasStarted = false
    private let previewQueue = DispatchQueue(label: "com.lumen.camera.preview")
    private let photoProcessingQueue = DispatchQueue(
        label: "com.lumen.camera.photo-processing",
        qos: .userInitiated
    )
    private let depthLock = NSLock()
    private let previewContext = ColorGrade.makeHardwareAcceleratedContext()
    private let depthBlurFilter = CIFilter(name: "CIDepthBlurEffect")
    private var latestDisparityImage: CIImage?
    private var latestDepthUpdateTime = 0.0
    private var hasReceivedDepthData = false
    private var previewLook: ColorLook = .hasselblad
    private var previewBokehEnabled = false
    private var previewBokehStrength: Double = 0.55
    private var lastPreviewRenderTime = 0.0

    private let sessionQueue = DispatchQueue(label: "com.lumen.camera.session")
    private let exposureRequestLock = NSLock()
    private var exposureRequestID = 0
    private var exposureUpdateWorkItem: DispatchWorkItem?
    private var focusUpdateWorkItem: DispatchWorkItem?
    private var whiteBalanceUpdateWorkItem: DispatchWorkItem?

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
            guard let wideAngleDevice = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
                throw CameraError.deviceUnavailable
            }
            let depthDevice = supportsDepth(on: wideAngleDevice)
                ? nil
                : depthCapableMultiCamera()
            let selectedDevice = depthDevice ?? wideAngleDevice
            try configureCaptureFormat(for: selectedDevice)
            if depthDevice != nil {
                try setZoomFactor(1.0, on: selectedDevice)
            }
            let input = try AVCaptureDeviceInput(device: selectedDevice)
            guard session.canAddInput(input) else {
                throw CameraError.cannotAddInput
            }
            session.addInput(input)
            self.device = selectedDevice
            self.deviceInput = input
            logicalWideDevice = depthDevice
            if session.canSetSessionPreset(.inputPriority) {
                session.sessionPreset = .inputPriority
            }

            guard session.canAddOutput(photoOutput) else {
                throw CameraError.cannotAddOutput
            }
            if !session.outputs.contains(photoOutput) {
                session.addOutput(photoOutput)
            }
            videoOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            ]
            videoOutput.alwaysDiscardsLateVideoFrames = true
            guard session.canAddOutput(videoOutput) else {
                throw CameraError.cannotAddVideoOutput
            }
            session.addOutput(videoOutput)
            configureDepthOutput(for: selectedDevice)
            configurePreviewOutputDelivery()
            configurePhotoOutput()
            updateAvailableLenses(position: .back, selectedDevice: wideAngleDevice)
            isConfigured = true
        } catch {
            DispatchQueue.main.async {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    private func supportsDepth(on device: AVCaptureDevice) -> Bool {
        device.formats.contains { format in
            supportsDepth(in: format)
        }
    }

    private func supportsDepth(in format: AVCaptureDevice.Format) -> Bool {
        format.supportedDepthDataFormats.contains { depthFormat in
            let type = CMFormatDescriptionGetMediaSubType(depthFormat.formatDescription)
            return type == kCVPixelFormatType_DepthFloat32
                || type == kCVPixelFormatType_DisparityFloat32
                || type == kCVPixelFormatType_DepthFloat16
                || type == kCVPixelFormatType_DisparityFloat16
        }
    }

    private func depthCapableMultiCamera() -> AVCaptureDevice? {
        let types: [AVCaptureDevice.DeviceType] = [
            .builtInTripleCamera,
            .builtInDualCamera,
            .builtInDualWideCamera
        ]
        let devices = AVCaptureDevice.DiscoverySession(
            deviceTypes: types,
            mediaType: .video,
            position: .back
        ).devices

        return devices.first { supportsDepth(on: $0) }
    }

    private func setZoomFactor(_ factor: CGFloat, on device: AVCaptureDevice) throws {
        try device.lockForConfiguration()
        device.videoZoomFactor = min(
            max(factor, device.minAvailableVideoZoomFactor),
            device.maxAvailableVideoZoomFactor
        )
        device.unlockForConfiguration()
    }

    private func configureCaptureFormat(for device: AVCaptureDevice) throws {
        let supportedFormats = device.formats.filter {
            !$0.supportedMaxPhotoDimensions.isEmpty
        }
        let depthFormats = supportedFormats.filter {
            supportsDepth(in: $0)
        }
        let captureFormats = depthFormats.isEmpty ? supportedFormats : depthFormats
        guard let format = captureFormats
            .max(by: { isLowerQualityCaptureFormat($0, than: $1) }) else {
            return
        }

        try device.lockForConfiguration()
        device.activeFormat = format
        device.unlockForConfiguration()
        let fastestShutter = minimumShutterDuration(for: device)
        DispatchQueue.main.async {
            self.fastestShutterDuration = fastestShutter
        }
    }

    private func isLowerQualityCaptureFormat(
        _ lhs: AVCaptureDevice.Format,
        than rhs: AVCaptureDevice.Format
    ) -> Bool {
        let lhsPhotoPixels = lhs.supportedMaxPhotoDimensions.map(pixelCount).max() ?? 0
        let rhsPhotoPixels = rhs.supportedMaxPhotoDimensions.map(pixelCount).max() ?? 0
        if lhsPhotoPixels != rhsPhotoPixels {
            return lhsPhotoPixels < rhsPhotoPixels
        }

        let lhsSupportsDepth = !lhs.supportedDepthDataFormats.isEmpty
        let rhsSupportsDepth = !rhs.supportedDepthDataFormats.isEmpty
        if lhsSupportsDepth != rhsSupportsDepth {
            return !lhsSupportsDepth
        }

        let lhsVideoDimensions = CMVideoFormatDescriptionGetDimensions(lhs.formatDescription)
        let rhsVideoDimensions = CMVideoFormatDescriptionGetDimensions(rhs.formatDescription)
        return Int64(lhsVideoDimensions.width) * Int64(lhsVideoDimensions.height)
            < Int64(rhsVideoDimensions.width) * Int64(rhsVideoDimensions.height)
    }

    private func configurePhotoOutput() {
        guard let device else {
            photoOutput.isAppleProRAWEnabled = false
            markProRAWUnavailable()
            return
        }
        let supportedDimensions = device.activeFormat.supportedMaxPhotoDimensions
        guard !supportedDimensions.isEmpty else {
            photoOutput.isAppleProRAWEnabled = false
            markProRAWUnavailable()
            return
        }

        let pixelCount: (CMVideoDimensions) -> Int64 = {
            Int64($0.width) * Int64($0.height)
        }
        let largestDimensions = supportedDimensions.max {
            pixelCount($0) < pixelCount($1)
        }
        guard let largestDimensions else {
            photoOutput.isAppleProRAWEnabled = false
            markProRAWUnavailable()
            return
        }

        let supportsProRAW = photoOutput.isAppleProRAWSupported
            && photoOutput.availableRawPhotoPixelFormatTypes.contains {
                AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
            }
        let useProRAW = isProRAW && supportsProRAW
        let rawPixelCount = pixelCount(largestDimensions)
        DispatchQueue.main.async {
            self.photoMegapixels = Int((Double(rawPixelCount) / 1_000_000).rounded())
            self.isProRAWAvailable = supportsProRAW
            self.rawMegapixels = supportsProRAW ? Int((Double(rawPixelCount) / 1_000_000).rounded()) : 0
        }
        photoOutput.isAppleProRAWEnabled = false
        photoOutput.maxPhotoDimensions = largestDimensions
        photoOutput.isAppleProRAWEnabled = useProRAW
    }

    private func markProRAWUnavailable() {
        DispatchQueue.main.async {
            self.isProRAWAvailable = false
            self.rawMegapixels = 0
            self.photoMegapixels = 0
        }
    }

    private func minimumShutterDuration(for device: AVCaptureDevice) -> Double {
        let duration = CMTimeGetSeconds(device.activeFormat.minExposureDuration)
        guard duration.isFinite, duration > 0 else {
            return 1.0 / 8000.0
        }
        return min(max(duration, 1.0 / 32000.0), 1.0)
    }

    private func pixelCount(_ dimensions: CMVideoDimensions) -> Int64 {
        Int64(dimensions.width) * Int64(dimensions.height)
    }

    func setProRAW(_ enabled: Bool) {
        guard !enabled || isProRAWAvailable else { return }
        isProRAW = enabled
        sessionQueue.async {
            self.configurePhotoOutput()
        }
    }

    func setLook(_ look: ColorLook) {
        selectedLook = look
        previewQueue.async {
            self.previewLook = look
        }
    }

    func setBokehEnabled(_ enabled: Bool) {
        let isEnabled = enabled && isDepthBokehAvailable
        isBokehEnabled = isEnabled
        previewQueue.async {
            self.previewBokehEnabled = isEnabled
        }
    }

    func setBokehStrength(_ strength: Double) {
        let value = min(max(strength, 0), 1)
        bokehStrength = value
        previewQueue.async {
            self.previewBokehStrength = value
        }
    }

    private func configureDepthOutput(for device: AVCaptureDevice) {
        let supportedDepthFormats = device.activeFormat.supportedDepthDataFormats.filter { depthFormat in
            let type = CMFormatDescriptionGetMediaSubType(depthFormat.formatDescription)
            return type == kCVPixelFormatType_DepthFloat32
                || type == kCVPixelFormatType_DisparityFloat32
                || type == kCVPixelFormatType_DepthFloat16
                || type == kCVPixelFormatType_DisparityFloat16
        }
        guard let depthFormat = supportedDepthFormats.max(by: {
            let left = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
            let right = CMVideoFormatDescriptionGetDimensions($1.formatDescription)
            return Int64(left.width) * Int64(left.height) < Int64(right.width) * Int64(right.height)
        }) else {
            setDepthStatus("Depth unavailable on this lens")
            disableDepthBokeh()
            return
        }

        do {
            try device.lockForConfiguration()
            device.activeDepthDataFormat = depthFormat
            device.unlockForConfiguration()
        } catch {
            setDepthStatus("Could not configure camera depth")
            disableDepthBokeh()
            return
        }

        if !session.outputs.contains(depthOutput) {
            guard session.canAddOutput(depthOutput) else {
                setDepthStatus("Camera depth output unavailable")
                disableDepthBokeh()
                return
            }
            session.addOutput(depthOutput)
        }
        depthOutput.isFilteringEnabled = true
        DispatchQueue.main.async {
            self.isDepthBokehAvailable = true
            self.depthStatus = "Waiting for depth"
        }
    }

    private func setDepthStatus(_ status: String) {
        DispatchQueue.main.async {
            self.depthStatus = status
        }
    }

    private func configurePreviewOutputDelivery() {
        dataOutputSynchronizer?.setDelegate(nil, queue: nil)
        dataOutputSynchronizer = nil
        videoOutput.setSampleBufferDelegate(nil, queue: nil)
        depthOutput.setDelegate(nil, callbackQueue: nil)

        if session.outputs.contains(depthOutput) {
            let synchronizer = AVCaptureDataOutputSynchronizer(dataOutputs: [videoOutput, depthOutput])
            synchronizer.setDelegate(self, queue: previewQueue)
            dataOutputSynchronizer = synchronizer
        } else {
            dataOutputSynchronizer = nil
            videoOutput.setSampleBufferDelegate(self, queue: previewQueue)
        }
    }

    private func disableDepthBokeh() {
        depthLock.lock()
        latestDisparityImage = nil
        latestDepthUpdateTime = 0
        hasReceivedDepthData = false
        depthLock.unlock()
        DispatchQueue.main.async {
            self.isDepthBokehAvailable = false
            self.isBokehEnabled = false
        }
        previewQueue.async {
            self.previewBokehEnabled = false
        }
        if session.outputs.contains(depthOutput) {
            session.removeOutput(depthOutput)
        }
    }

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard shouldRenderPreview() else { return }
        renderPreview(from: sampleBuffer)
    }

    func dataOutputSynchronizer(
        _ synchronizer: AVCaptureDataOutputSynchronizer,
        didOutput synchronizedDataCollection: AVCaptureSynchronizedDataCollection
    ) {
        let synchronizedVideo = synchronizedDataCollection.synchronizedData(for: videoOutput)
        guard let videoData = synchronizedVideo as? AVCaptureSynchronizedSampleBufferData,
              !videoData.sampleBufferWasDropped,
              shouldRenderPreview() else { return }

        let synchronizedDepth = synchronizedDataCollection.synchronizedData(for: depthOutput)
        if let depthData = synchronizedDepth as? AVCaptureSynchronizedDepthData,
           !depthData.depthDataWasDropped {
            let disparity = depthData.depthData.converting(
                toDepthDataType: kCVPixelFormatType_DisparityFloat32
            )
            let disparityImage = CIImage(cvPixelBuffer: disparity.depthDataMap).oriented(.right)
            depthLock.lock()
            latestDisparityImage = disparityImage
            latestDepthUpdateTime = ProcessInfo.processInfo.systemUptime
            let shouldReportDepthReady = !hasReceivedDepthData
            hasReceivedDepthData = true
            depthLock.unlock()
            if shouldReportDepthReady {
                DispatchQueue.main.async {
                    self.depthStatus = "Depth ready"
                }
            }
        }

        renderPreview(from: videoData.sampleBuffer)
    }

    private func renderPreview(from sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        var image = CIImage(cvPixelBuffer: pixelBuffer).oriented(.right)
        let maxPreviewDimension: CGFloat = 1280
        let extent = image.extent
        let scale = min(1, maxPreviewDimension / max(extent.width, extent.height))
        if scale < 1 {
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }

        if previewBokehEnabled {
            let now = ProcessInfo.processInfo.systemUptime
            depthLock.lock()
            let disparityImage = now - latestDepthUpdateTime < 0.25 ? latestDisparityImage : nil
            depthLock.unlock()
            if let disparityImage {
                image = applyBokeh(to: image, disparityImage: disparityImage)
            }
        }

        image = ColorGrade.apply(previewLook, to: image, context: previewContext)
        guard let cgImage = previewContext.createCGImage(image, from: image.extent.integral) else { return }
        let previewImage = UIImage(cgImage: cgImage)
        DispatchQueue.main.async {
            self.previewModel.image = previewImage
        }
    }

    private func shouldRenderPreview() -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastPreviewRenderTime >= 1.0 / 30.0 else { return false }
        lastPreviewRenderTime = now
        return true
    }

    private func applyBokeh(to image: CIImage, disparityImage: CIImage) -> CIImage {
        let scale = max(
            image.extent.width / disparityImage.extent.width,
            image.extent.height / disparityImage.extent.height
        )
        let scaledDepth = disparityImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let alignedDepth = scaledDepth
            .transformed(by: CGAffineTransform(
                translationX: image.extent.midX - scaledDepth.extent.midX,
                y: image.extent.midY - scaledDepth.extent.midY
            ))
            .cropped(to: image.extent)
        guard let filter = depthBlurFilter else { return image }
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(alignedDepth, forKey: "inputDisparityImage")
        filter.setValue(NSNumber(value: 0.8), forKey: "inputAperture")
        filter.setValue(NSNumber(value: previewBokehStrength * 2), forKey: "inputScaleFactor")
        return filter.outputImage?.cropped(to: image.extent) ?? image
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
            if !enabled {
                self.invalidatePendingCameraControlUpdates()
            }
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

        exposureRequestLock.lock()
        exposureRequestID += 1
        let requestID = exposureRequestID
        exposureRequestLock.unlock()

        if Thread.isMainThread {
            isoValue = iso
            shutterValue = shutter
        } else {
            DispatchQueue.main.async {
                guard self.isCurrentExposureRequest(requestID) else { return }
                self.isoValue = iso
                self.shutterValue = shutter
            }
        }

        sessionQueue.async {
            self.exposureUpdateWorkItem?.cancel()
            let workItem = DispatchWorkItem { [weak self] in
                guard let self,
                      self.isCurrentExposureRequest(requestID),
                      let device = self.device else { return }
                do {
                    try device.lockForConfiguration()
                    if device.isExposureModeSupported(.custom) {
                        let minimumShutter = self.minimumShutterDuration(for: device)
                        let boundedShutter = min(max(shutter, minimumShutter), 1.0)
                        let requestedDuration = CMTimeMakeWithSeconds(
                            boundedShutter,
                            preferredTimescale: 1_000_000_000
                        )
                        let minDuration = device.activeFormat.minExposureDuration
                        let formatMaxDuration = device.activeFormat.maxExposureDuration
                        let oneSecond = CMTimeMakeWithSeconds(1, preferredTimescale: 1_000_000_000)
                        let maxDuration = CMTimeCompare(formatMaxDuration, oneSecond) > 0
                            ? oneSecond
                            : formatMaxDuration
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
                            guard self.isCurrentExposureRequest(requestID) else { return }
                            let actualSeconds = CMTimeGetSeconds(actualDuration)
                            let displayedShutter = actualSeconds.isFinite
                                && actualSeconds >= minimumShutter
                                && actualSeconds <= 1.0
                                ? actualSeconds
                                : boundedShutter
                            DispatchQueue.main.async {
                                guard self.isCurrentExposureRequest(requestID) else { return }
                                self.isoValue = Int(boundedISO)
                                self.shutterValue = displayedShutter
                            }
                        }
                    }
                    device.unlockForConfiguration()
                } catch {
                    // Ignore invalid manual values for this lens/format.
                }
            }
            self.exposureUpdateWorkItem = workItem
            self.sessionQueue.asyncAfter(deadline: .now() + 0.016, execute: workItem)
        }
    }

    private func isCurrentExposureRequest(_ requestID: Int) -> Bool {
        exposureRequestLock.lock()
        defer { exposureRequestLock.unlock() }
        return exposureRequestID == requestID
    }

    private func invalidatePendingCameraControlUpdates() {
        exposureRequestLock.lock()
        exposureRequestID += 1
        exposureRequestLock.unlock()
        exposureUpdateWorkItem?.cancel()
        exposureUpdateWorkItem = nil
        focusUpdateWorkItem?.cancel()
        focusUpdateWorkItem = nil
        whiteBalanceUpdateWorkItem?.cancel()
        whiteBalanceUpdateWorkItem = nil
    }

    func setFocus(_ value: Float) {
        let boundedValue = min(max(value, 0), 1)
        focusValue = boundedValue
        sessionQueue.async {
            self.focusUpdateWorkItem?.cancel()
            let workItem = DispatchWorkItem { [weak self] in
                guard let self,
                      let device = self.device,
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
            self.focusUpdateWorkItem = workItem
            self.sessionQueue.asyncAfter(deadline: .now() + 0.016, execute: workItem)
        }
    }

    func setWhiteBalance(temperature: Int, tint: Int = 0) {
        whiteBalanceValue = temperature
        sessionQueue.async {
            self.whiteBalanceUpdateWorkItem?.cancel()
            let workItem = DispatchWorkItem { [weak self] in
                guard let self,
                      let device = self.device,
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
            self.whiteBalanceUpdateWorkItem = workItem
            self.sessionQueue.asyncAfter(deadline: .now() + 0.016, execute: workItem)
        }
    }

    func switchLens(to lensID: String) {
        sessionQueue.async {
            do {
                guard let newDevice = self.lensDevices[lensID] else {
                    throw CameraError.lensUnavailable
                }
                guard newDevice.uniqueID != self.device?.uniqueID else { return }
                self.invalidatePendingCameraControlUpdates()
                try self.configureCaptureFormat(for: newDevice)
                if newDevice.uniqueID == self.logicalWideDevice?.uniqueID {
                    try self.setZoomFactor(1.0, on: newDevice)
                }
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
                self.configureDepthOutput(for: newDevice)
                self.configurePhotoOutput()
                self.session.commitConfiguration()
                self.configurePreviewOutputDelivery()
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
        if let logicalWideDevice,
           let wideAngleDevice = sortedDevices.first(where: { $0.deviceType == .builtInWideAngleCamera }) {
            lensDevices[wideAngleDevice.uniqueID] = logicalWideDevice
        }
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
        let captureIsRAW = currentCaptureIsRAW
        let captureLook = currentCaptureLook
        photoProcessingQueue.async { [weak self] in
            self?.processCapturedPhoto(
                photo,
                error: error,
                captureIsRAW: captureIsRAW,
                captureLook: captureLook
            )
        }
    }

    private func processCapturedPhoto(
        _ photo: AVCapturePhoto,
        error: Error?,
        captureIsRAW: Bool,
        captureLook: ColorLook
    ) {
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

        if !isRaw && captureIsRAW {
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
                    guard let jpeg = ColorGrade.jpegData(captureLook, from: data) else {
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
        guard let error else { return }
        DispatchQueue.main.async {
            self.isCapturing = false
            self.errorMessage = error.localizedDescription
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
    case cannotAddVideoOutput
    case lensUnavailable
    case cannotProcessPhoto

    var errorDescription: String? {
        switch self {
        case .deviceUnavailable: return "No rear camera is available."
        case .cannotAddInput: return "The camera input could not be added."
        case .cannotAddOutput: return "The photo output could not be added."
        case .cannotAddVideoOutput: return "The live preview output could not be added."
        case .lensUnavailable: return "The selected lens is no longer available."
        case .cannotProcessPhoto: return "The selected color look could not be rendered."
        }
    }
}