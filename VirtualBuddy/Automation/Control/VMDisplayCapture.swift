import AppKit
import AVFoundation
import ScreenCaptureKit
import UniformTypeIdentifiers
import VirtualUI
import Virtualization

@available(macOS 14.4, *)
enum VMDisplayCapture {
    /// Restrict the capture to our own window, including when another app is in front.
    @MainActor
    static func configuration(for session: VirtualMachineSessionUI, geometry: DisplayGeometry,
                              output: CGSize) async throws -> (SCContentFilter, SCStreamConfiguration) {
        let content = try await SCShareableContent.currentProcess
        guard geometry.matches(session), let view = session.displayView(),
              let window = view.window,
              let target = content.windows.first(where: { $0.windowID == window.windowNumber }),
              let display = view.virtualMachine?.graphicsDevices.first?.displays.first,
              display.sizeInPixels.width > 0, display.sizeInPixels.height > 0, !view.bounds.isEmpty else {
            throw ControlError(.invalidState, "The virtual machine’s window must be open and ready for capture.")
        }

        let filter = SCContentFilter(desktopIndependentWindow: target)
        let size = display.sizeInPixels
        let frame = view.convert(AVMakeRect(aspectRatio: size, insideRect: view.bounds), to: nil)
        let config = SCStreamConfiguration()
        config.ignoreShadowsSingleWindow = true
        config.showsCursor = false
        config.includeChildWindows = false
        // Fill the requested raster even when the window is smaller than the guest display.
        config.scalesToFit = true
        config.sourceRect = CGRect(x: frame.minX, y: window.frame.height - frame.maxY, width: frame.width, height: frame.height)
        config.width = Int(output.width)
        config.height = Int(output.height)
        return (filter, config)
    }

    @MainActor
    static func frame(of session: VirtualMachineSessionUI, geometry: DisplayGeometry, output: CGSize,
                      validate: () throws -> Void = {}) async throws -> CGImage {
        let (filter, config) = try await configuration(for: session, geometry: geometry, output: output)
        try Task.checkCancellation()
        try validate()
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        try Task.checkCancellation()
        guard image.width == config.width, image.height == config.height, geometry.matches(session) else {
            throw ControlError(.invalidState, "The display changed during capture. Try again.")
        }
        return image
    }

    static func encode(_ image: CGImage) async throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw ControlError(.failure, "Couldn't create the screenshot.")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ControlError(.failure, "Couldn't encode the screenshot.") }
        guard data.length <= ControlProtocol.screenshotByteLimit else {
            throw ControlError(.unsupported, "The screenshot is too large. Lower the virtual machine’s display resolution.")
        }
        return data as Data
    }
}
