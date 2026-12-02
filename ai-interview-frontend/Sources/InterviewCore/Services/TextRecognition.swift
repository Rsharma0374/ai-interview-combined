import CoreGraphics
import Foundation
import Vision

/// One recognised line. `boundingBox` is normalised with a top-left origin.
public struct OCRLine: Equatable, Sendable {
    public var text: String
    public var boundingBox: CGRect
    public var confidence: Float

    public init(text: String, boundingBox: CGRect, confidence: Float = 1) {
        self.text = text
        self.boundingBox = boundingBox
        self.confidence = confidence
    }
}

public protocol TextRecognizer: Sendable {
    func recognizeText(in image: CGImage) async throws -> [OCRLine]
}

/// On-device OCR with Apple Vision. Images never leave the Mac for this step.
public struct VisionTextRecognizer: TextRecognizer {
    public var minimumConfidence: Float

    public init(minimumConfidence: Float = 0.3) { self.minimumConfidence = minimumConfidence }

    public func recognizeText(in image: CGImage) async throws -> [OCRLine] {
        let minimum = minimumConfidence
        return try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            return (request.results ?? []).compactMap { observation -> OCRLine? in
                guard let candidate = observation.topCandidates(1).first, candidate.confidence >= minimum else { return nil }
                let box = observation.boundingBox // bottom-left origin
                return OCRLine(text: candidate.string,
                               boundingBox: CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height),
                               confidence: candidate.confidence)
            }
        }.value
    }
}

/// Turns OCR lines into text blocks and likely questions, including questions that wrap over several lines.
public enum ScreenQuestionExtractor {
    public struct Result: Equatable, Sendable {
        /// All recognised text in reading order, for review and change detection.
        public var fullText: String
        /// Likely questions, top to bottom.
        public var candidates: [String]
    }

    public static let maxCandidateLength = 700

    public static func extract(from lines: [OCRLine]) -> Result {
        let blocks = group(lines)
        let fullText = blocks.joined(separator: "\n\n")
        var seen = Set<String>()
        var candidates: [String] = []
        for block in blocks {
            for candidate in questions(in: block) {
                let key = QuestionDeduplicator.normalize(candidate)
                if !key.isEmpty, seen.insert(key).inserted { candidates.append(candidate) }
            }
        }
        return Result(fullText: fullText, candidates: candidates)
    }

    /// Groups lines into paragraphs: a line joins the previous block when it starts close below it
    /// and overlaps horizontally.
    static func group(_ lines: [OCRLine]) -> [String] {
        let sorted = lines
            .filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            .sorted { abs($0.boundingBox.minY - $1.boundingBox.minY) > 0.005 ? $0.boundingBox.minY < $1.boundingBox.minY : $0.boundingBox.minX < $1.boundingBox.minX }
        var blocks: [[OCRLine]] = []
        for line in sorted {
            if let last = blocks.last?.last {
                let gap = line.boundingBox.minY - last.boundingBox.maxY
                let lineHeight = max(last.boundingBox.height, line.boundingBox.height)
                let overlapsX = line.boundingBox.minX < last.boundingBox.maxX && line.boundingBox.maxX > last.boundingBox.minX
                if gap >= -lineHeight * 0.5 && gap < lineHeight * 0.9 && overlapsX {
                    blocks[blocks.count - 1].append(line)
                    continue
                }
            }
            blocks.append([line])
        }
        return blocks.map { joinLines($0.map(\.text)) }
    }

    static func joinLines(_ lines: [String]) -> String {
        var result = ""
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if result.hasSuffix("-") && line.first?.isLowercase == true {
                result.removeLast() // de-hyphenate words split across lines
                result += line
            } else {
                result += result.isEmpty ? line : " " + line
            }
        }
        return result
    }

    /// Splits a block into sentences and keeps the ones that read as questions. A question that
    /// follows a short lead-in sentence in the same block (e.g. "Consider X. How would you…?") keeps it.
    static func questions(in block: String) -> [String] {
        let sentences = splitSentences(block)
        var result: [String] = []
        for (index, sentence) in sentences.enumerated() where QuestionDetector.isQuestion(sentence) {
            var question = sentence
            if index > 0, !QuestionDetector.isQuestion(sentences[index - 1]), sentences[index - 1].count < 200, sentence.hasSuffix("?") {
                question = sentences[index - 1] + " " + sentence
            }
            result.append(String(question.prefix(maxCandidateLength)))
        }
        return result
    }

    static func splitSentences(_ text: String) -> [String] {
        var sentences: [String] = []
        var current = ""
        for character in text {
            current.append(character)
            if "?.!".contains(character) {
                let trimmed = current.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty { sentences.append(trimmed) }
                current = ""
            }
        }
        let rest = current.trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty { sentences.append(rest) }
        return sentences
    }
}
