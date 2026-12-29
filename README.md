# Lumen — stills camera for iPhone

A focused, stills-only camera app built with SwiftUI and AVFoundation. Working title: **Lumen**.

This is the first implementation scaffold: full-screen viewfinder, JPEG capture with a color look, ProRAW capture on supported iPhone 17 Pro configurations, manual exposure/focus/white balance, grid overlay, and saving to Photos plus app documents.

## What is implemented

- Full-screen live camera preview with the selected color look rendered on preview frames.
- Depth-aware live bokeh selects a depth-capable active format (and falls back to a logical rear multi-camera at an explicit 1× zoom when the physical wide camera has no depth format), synchronizes depth and video frames, and applies Core Image's `CIDepthBlurEffect` with an aspect-preserved disparity map.
- Photo-only capture with `AVCapturePhotoOutput`.
- JPEG output with one of three Core Image looks:
  - **Lumen** — neutral, clean
  - **Hasselblad-inspired** — warm highlights, slightly reduced saturation, gentle clarity/vignette
  - **Mono** — monochrome with contrast and vignette
- The capture-mode menu explicitly selects JPEG or ProRAW. Both use the largest still dimensions AVFoundation reports for the selected lens/format (48MP when supported); JPEG remains selectable when ProRAW is unavailable.
- Live color-look and bokeh effects are preview-only; JPEG captures continue to receive the selected color look during export, while ProRAW remains ungraded.
- Grouped manual Exposure, Focus, and Color controls for faster access; shutter steps extend to the selected camera format's fastest supported exposure.
- Rear ultra-wide, wide, and telephoto lens selection uses distinct physical cameras; when a logical multi-camera is used for depth, its wide selection is explicitly set to 1×. The preview fits the full camera frame instead of cropping its sides.
- Tap-to-focus is not wired into the preview yet; manual focus uses a lens-position slider when the device supports custom locked focus.
- Grid overlay.
- Saves captures atomically to `Documents/Lumen/` and reports failures when exporting to Photos.
- Applies full-resolution JPEG looks through a reused Core Image context and JPEG encoder to avoid materializing full-resolution bitmap copies; if grading fails, the original capture is still saved.
- Preview and export Core Image contexts use Metal when available. Slider readouts update immediately, while camera-control requests are coalesced on the session queue to avoid stale work piling up.
- The manual controls panel has an explicit close button in its header.

## What is intentionally not in this first pass

- No focus peaking, false color, zebras, histogram, or tap-to-focus AE/AF.
- No Bayer RAW mode yet. This pass focuses on JPEG + Apple ProRAW.
- ProRAW DNGs are saved ungraded; the color look is applied to JPEG exports. This preserves editing latitude.
- No in-app gallery or editing screen yet.

## Build it

You need a Mac with Xcode to build/run an iOS app. This scaffold was written on Windows, so it has not been compiled here.

1. Open Xcode.
2. **File > New > Project > App**.
3. Choose **SwiftUI**, **iPhone**, and name it `Lumen`.
4. Replace the generated `ContentView.swift` with the `ContentView.swift` here.
5. Add `CameraManager.swift`, `CameraPreview.swift`, `ColorGrade.swift`, `ManualControlsView.swift`, and `LumenCameraApp.swift` to the app target.
6. Set the deployment target to iOS 17.0 or later. iPhone 17 Pro / current iOS is recommended for 48MP ProRAW.
7. Add these keys to `Info.plist` if they are not already present:

```xml
<key>NSCameraUsageDescription</key>
<string>Lumen uses the camera to capture photos.</string>
<key>NSPhotoLibraryAddUsageDescription</key>
<string>Lumen saves captured photos to your library.</string>
```

8. Run on a physical iPhone 17 Pro. The simulator does not provide a real camera.

## Important camera facts

- The iPhone 17 Pro camera system supports 48MP capture modes; the selected lens and active camera mode determine the actual maximum still dimensions.
- ProRAW dimensions can be more restricted than JPEG dimensions on some lenses and camera modes; Lumen uses the largest dimensions AVFoundation reports for the active configuration.
- Apple ProRAW is raw capture with Apple's processing/fusion, not a completely unprocessed sensor dump.
- Bayer RAW via AVFoundation exists, but on 48MP quad-pixel sensors it is typically binned; full sensor resolution is available as ProRAW.
- Third-party apps can use manual controls and ProRAW through AVFoundation, but cannot access every proprietary Apple camera pipeline.

## Color processing

The look is implemented with Core Image (`CIColorControls`, `CIColorMatrix`, `CIUnsharpMask`, `CIVignette`). It is an original, subjective "Hasselblad-inspired" grade, not Apple's or Hasselblad's proprietary color science. Tune the parameters in `ColorLook.params` to taste.

## Next steps

1. Wire tap-to-focus/exposure and a focus-peaking overlay.
2. Add selectable digital zoom levels between the available optical lenses.
3. Add histogram and zebra/false-color monitoring from video frames.
4. Add an in-app gallery and non-destructive look adjustment for JPEG; for ProRAW, add a DNG processing/export step.
5. Test capture latency, file sizes, thermal behavior, and storage pressure on a real device.