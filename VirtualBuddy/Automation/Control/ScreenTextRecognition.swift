import Vision

enum ScreenTextRecognition {
    /// The crop, if any, is expressed in normalized, top-left display coordinates.
    static func displayBounds(_ box: CGRect, crop: CGRect) -> CGRect {
        CGRect(x: crop.minX + box.minX * crop.width, y: crop.minY + (1 - box.maxY) * crop.height,
               width: box.width * crop.width, height: box.height * crop.height)
    }

    @concurrent static func recognize(_ image: CGImage, languages: [String], regions: [CGRect]) async throws -> [ScreenText] {
        let size = CGSize(width: image.width, height: image.height)
        return try regions.flatMap { region -> [ScreenText] in
            let rect = region.integral
            guard CGRect(origin: .zero, size: size).contains(rect), let part = image.cropping(to: rect) else {
                throw ControlError(.invalidState, "Couldn’t read the requested area of the guest display.")
            }
            let crop = CGRect(x: rect.minX / size.width, y: rect.minY / size.height,
                              width: rect.width / size.width, height: rect.height / size.height)
            return try recognize(part, languages: languages, crop: crop)
        }
    }

    private static func recognize(_ image: CGImage, languages: [String], crop: CGRect) throws -> [ScreenText] {
        try Task.checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = languages
        request.minimumTextHeight = 0.004
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        try Task.checkCancellation()
        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            return ScreenText(candidate.string, confidence: candidate.confidence,
                              bounds: displayBounds(observation.boundingBox, crop: crop))
        }
    }
}
