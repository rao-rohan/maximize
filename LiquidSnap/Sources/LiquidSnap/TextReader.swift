import Vision

/// Reads the words in pictures.
enum TextReader {
    struct Line {
        let text: String
        /// Where part of the line is, in fractions of the picture from its bottom-left corner.
        let box: (Range<String.Index>) -> CGRect?
    }

    /// Not every Mac can tell languages apart, or has the slower reader: macOS 27 in a virtual
    /// machine fails at it. A plainer reading beats none. Throws if no way works, so that nobody
    /// takes "couldn't look" for "nothing there".
    static func lines(in image: CGImage, quickly: Bool = false) throws -> [Line] {
        if !quickly {
            for anyLanguage in [true, false] {
                do { return try read(image, .accurate, anyLanguage) } catch { Log.note("reading text again, more simply: \(error)") }
            }
        }
        return try read(image, .fast, false)
    }

    private static func read(_ image: CGImage, _ level: VNRequestTextRecognitionLevel, _ anyLanguage: Bool) throws -> [Line] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.automaticallyDetectsLanguage = anyLanguage
        request.minimumTextHeight = 0.006
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first }.map { best in
            Line(text: best.string, box: { (try? best.boundingBox(for: $0))?.boundingBox })
        }
    }
}
