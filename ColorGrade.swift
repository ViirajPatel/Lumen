import CoreImage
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
    static func apply(_ look: ColorLook, to image: CIImage, context: CIContext) -> CIImage {
        var current = image
        let p = look.params

        let controls = CIFilter.colorControls()
        controls.image = current
        controls.contrast = p.contrast
        controls.brightness = p.brightness
        controls.saturation = p.saturation
        if let output = controls.outputImage { current = output }

        if abs(p.warmth) > 0.0001 {
            let matrix = CIFilter.colorMatrix()
            matrix.image = current
            let w = p.warmth
            matrix.rVector = CIVector(x: 1 + w, y: 1, z: 1 - w, w: 0)
            matrix.gVector = CIVector(x: 0, y: 1, z: 0, w: 0)
            matrix.bVector = CIVector(x: 0, y: 0, z: 1 + w, w: 0)
            matrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
            if let output = matrix.outputImage { current = output }
        }

        if p.clarity > 0 {
            let sharpen = CIFilter.unsharpMask()
            sharpen.image = current
            sharpen.radius = 2.0
            sharpen.intensity = p.clarity
            if let output = sharpen.outputImage { current = output }
        }

        if p.vignette > 0 {
            let vignette = CIFilter.vignette()
            vignette.image = current
            vignette.intensity = p.vignette
            vignette.radius = 0.0
            if let output = vignette.outputImage { current = output }
        }

        return current
    }

    static func apply(_ look: ColorLook, to image: CIImage) -> CIImage {
        apply(look, to: image, context: CIContext())
    }

    static func cgImage(_ look: ColorLook, from image: CIImage, context: CIContext) -> CGImage? {
        let graded = apply(look, to: image, context: context)
        return context.createCGImage(graded, from: graded.extent)
    }

    static func cgImage(_ look: ColorLook, from data: Data) -> CGImage? {
        guard let image = UIImage(data: data), let cgImage = image.cgImage else { return nil }
        return cgImage(look, from: cgImage)
    }

    static func apply(_ look: ColorLook, to data: Data) -> CGImage? {
        cgImage(look, from: data)
    }

    static func jpegData(_ look: ColorLook, from data: Data) throws -> Data? {
        guard let image = CIImage(data: data, options: [.applyOrientationProperty: true]) else {
            return nil
        }

        let context = CIContext(options: [.cacheIntermediates: false])
        let graded = apply(look, to: image, context: context)
        return try context.jpegRepresentation(
            of: graded,
            colorSpace: CGColorSpaceCreateDeviceRGB(),
            options: [:]
        )
    }

    static func cgImage(_ look: ColorLook, from cgImage: CGImage) -> CGImage? {
        let context = CIContext()
        let image = CIImage(cgImage: cgImage)
        return cgImage(look, from: image, context: context)
    }
}