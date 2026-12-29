import CoreImage
import Metal
import UIKit

enum ColorLook: String, CaseIterable, Identifiable {
    case lumen
    case hasselblad
    case mono

    var id: String { rawValue }

    var name: String {
        switch self {
        case .lumen: return "Lumen"
        case .hasselblad: return "Hasselblad-inspired"
        case .mono: return "Mono"
        }
    }

    struct Params {
        var contrast: Float
        var brightness: Float
        var saturation: Float
        var warmth: Float
        var clarity: Float
        var vignette: Float
    }

    var params: Params {
        switch self {
        case .lumen:
            return Params(contrast: 1.03, brightness: 0.00, saturation: 1.00, warmth: 0.00, clarity: 0.12, vignette: 0.10)
        case .hasselblad:
            return Params(contrast: 1.10, brightness: -0.01, saturation: 0.92, warmth: 0.035, clarity: 0.22, vignette: 0.18)
        case .mono:
            return Params(contrast: 1.09, brightness: 0.00, saturation: 0.00, warmth: 0.00, clarity: 0.18, vignette: 0.22)
        }
    }
}

enum ColorGrade {
    private static let exportContext = makeHardwareAcceleratedContext()

    static func makeHardwareAcceleratedContext() -> CIContext {
        let options: [CIContextOption: Any] = [.cacheIntermediates: false]
        guard let device = MTLCreateSystemDefaultDevice() else {
            return CIContext(options: options)
        }
        return CIContext(mtlDevice: device, options: options)
    }

    static func apply(_ look: ColorLook, to image: CIImage, context: CIContext) -> CIImage {
        var current = image
        let p = look.params

        if let controls = CIFilter(name: "CIColorControls") {
            controls.setValue(current, forKey: kCIInputImageKey)
            controls.setValue(NSNumber(value: p.contrast), forKey: kCIInputContrastKey)
            controls.setValue(NSNumber(value: p.brightness), forKey: kCIInputBrightnessKey)
            controls.setValue(NSNumber(value: p.saturation), forKey: kCIInputSaturationKey)
            if let output = controls.outputImage { current = output }
        }

        if abs(p.warmth) > 0.0001 {
            if let matrix = CIFilter(name: "CIColorMatrix") {
                let warmth = CGFloat(p.warmth)
                matrix.setValue(current, forKey: kCIInputImageKey)
                matrix.setValue(CIVector(x: 1 + warmth, y: 1, z: 1 - warmth, w: 0),
                                forKey: "inputRVector")
                matrix.setValue(CIVector(x: 0, y: 1, z: 0, w: 0),
                                forKey: "inputGVector")
                matrix.setValue(CIVector(x: 0, y: 0, z: 1 + warmth, w: 0),
                                forKey: "inputBVector")
                matrix.setValue(CIVector(x: 0, y: 0, z: 0, w: 1),
                                forKey: "inputAVector")
                if let output = matrix.outputImage { current = output }
            }
        }

        if p.clarity > 0 {
            if let sharpen = CIFilter(name: "CIUnsharpMask") {
                sharpen.setValue(current, forKey: kCIInputImageKey)
                sharpen.setValue(2.0, forKey: kCIInputRadiusKey)
                sharpen.setValue(NSNumber(value: p.clarity), forKey: kCIInputIntensityKey)
                if let output = sharpen.outputImage { current = output }
            }
        }

        if p.vignette > 0 {
            if let vignette = CIFilter(name: "CIVignette") {
                vignette.setValue(current, forKey: kCIInputImageKey)
                vignette.setValue(NSNumber(value: p.vignette), forKey: kCIInputIntensityKey)
                vignette.setValue(0.0, forKey: kCIInputRadiusKey)
                if let output = vignette.outputImage { current = output }
            }
        }

        return current
    }

    static func apply(_ look: ColorLook, to image: CIImage) -> CIImage {
        apply(look, to: image, context: exportContext)
    }

    static func cgImage(_ look: ColorLook, from image: CIImage, context: CIContext) -> CGImage? {
        let graded = apply(look, to: image, context: context)
        return context.createCGImage(graded, from: graded.extent)
    }

    static func cgImage(_ look: ColorLook, from data: Data) -> CGImage? {
        guard let image = UIImage(data: data), let sourceCGImage = image.cgImage else { return nil }
        return Self.cgImage(look, from: sourceCGImage)
    }

    static func apply(_ look: ColorLook, to data: Data) -> CGImage? {
        cgImage(look, from: data)
    }

    static func jpegData(_ look: ColorLook, from data: Data) -> Data? {
        guard let image = CIImage(data: data, options: [.applyOrientationProperty: true]) else {
            return nil
        }

        let graded = apply(look, to: image, context: exportContext)
        return exportContext.jpegRepresentation(
            of: graded,
            colorSpace: CGColorSpaceCreateDeviceRGB(),
            options: [:]
        )
    }

    static func cgImage(_ look: ColorLook, from sourceCGImage: CGImage) -> CGImage? {
        let image = CIImage(cgImage: sourceCGImage)
        return Self.cgImage(look, from: image, context: exportContext)
    }
}
