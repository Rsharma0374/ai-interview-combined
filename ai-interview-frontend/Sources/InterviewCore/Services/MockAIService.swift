import Foundation

/// Offline provider so the whole UI works without an API key or network.
/// Output is template-based and clearly labelled as mock; it never invents résumé facts —
/// it only quotes lines that are actually present in the résumé text.
public struct MockAIService: AIResponseService {
    public var displayName: String { "Mock (offline)" }
    public var sendsDataExternally: Bool { false }

    /// Delay between streamed words, to exercise the streaming UI.
    public var tokenDelay: Duration

    public init(tokenDelay: Duration = .milliseconds(25)) {
        self.tokenDelay = tokenDelay
    }

    public func stream(_ request: AIRequest) -> AsyncThrowingStream<String, Error> {
        let text = Self.response(for: request.metadata)
        let delay = tokenDelay
        return makeCancellableStream { continuation in
            for chunk in Self.chunks(of: text) {
                try Task.checkCancellation()
                continuation.yield(chunk)
                if delay > .zero { try await Task.sleep(for: delay) }
            }
        }
    }

    static func chunks(of text: String) -> [String] {
        var result: [String] = []
        var current = ""
        for character in text {
            current.append(character)
            if character == " " || character == "\n" {
                result.append(current)
                current = ""
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    // MARK: - Templates

    public static func response(for metadata: AIRequestMetadata) -> String {
        switch metadata.kind {
        case .answerSuggestion(let category):
            let text = metadata.style.format == .candidateAnswer
                ? candidateAnswer(question: metadata.question, category: category, context: metadata.context)
                : answer(question: metadata.question, category: category, context: metadata.context)
            return limitWords(text, to: metadata.style.length.maxWords)
        case .practiceQuestion(let type, let previous):
            return practiceQuestion(type: type, previous: previous)
        case .practiceFeedback(let type):
            return feedback(question: metadata.question, answer: metadata.answer, type: type, context: metadata.context)
        }
    }

    /// Keeps the mock label plus whole lines of the body until the word limit is reached.
    static func limitWords(_ text: String, to maxWords: Int) -> String {
        var lines = text.components(separatedBy: "\n")
        var header: [String] = []
        if let first = lines.first, first.hasPrefix("_Mock") {
            header = [lines.removeFirst()]
            if lines.first?.isEmpty == true { header.append(lines.removeFirst()) }
        }
        var kept: [String] = []
        var count = 0
        for line in lines {
            let words = line.split(whereSeparator: \.isWhitespace).count
            if count + words > maxWords {
                if kept.isEmpty { kept.append(trimSentences(line, to: maxWords)) } // one long paragraph
                break
            }
            kept.append(line)
            count += words
        }
        return (header + kept).joined(separator: "\n")
    }

    /// Keeps whole sentences up to the word limit (at least the first sentence).
    static func trimSentences(_ text: String, to maxWords: Int) -> String {
        var result = ""
        var count = 0
        var sentence = ""
        for character in text {
            sentence.append(character)
            if ".!?".contains(character) {
                let words = sentence.split(whereSeparator: \.isWhitespace).count
                if count + words > maxWords && !result.isEmpty { break }
                result += sentence
                count += words
                sentence = ""
            }
        }
        return result.isEmpty ? text : result.trimmingCharacters(in: .whitespaces)
    }

    static func resumeHighlights(_ resume: String) -> [String] {
        resume
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "-•*")) .trimmingCharacters(in: .whitespaces) }
            .filter { $0.count >= 12 }
            .prefix(3)
            .map { String($0.prefix(120)) }
    }

    /// First-person answer as the candidate would say it. Uses only résumé lines that exist;
    /// without a résumé it stays general instead of inventing experience.
    static func candidateAnswer(question: String, category: InterviewType, context: InterviewContext) -> String {
        let header = "_Mock answer — connect an AI provider for real answers._\n\n"
        let highlight = resumeHighlights(context.resume).first.map { $0.prefix(1).lowercased() + $0.dropFirst() }
        let role = context.jobDescription.split(whereSeparator: \.isNewline).first.map { String($0.prefix(80)) }

        switch category {
        case .behavioral:
            let story = highlight.map {
                "A good example is when I \($0). The situation was that the team needed it done well and on time, and I was responsible for making that happen. I broke the work into clear steps, kept everyone updated, and dealt with problems as soon as they came up. In the end we delivered it, and I learned how much early communication matters."
            } ?? "When I face a situation like that, I start by making sure I understand what is expected and who is affected. Then I plan the work in small steps, communicate early and often, and deal with problems as soon as they appear. That approach has helped me deliver even when things got difficult."
            return header + story
        case .technical:
            return header + "I'd start by clarifying the inputs, the scale and any edge cases. A simple first version would be the straightforward approach, and then I'd look at where it becomes slow and improve that part, for example by adding a cache or a better data structure. The main trade-off is usually memory against speed, so I'd choose based on the constraints and walk through an example to check it."
        case .general:
            var answer = "That's a good question. "
            if let role { answer += "What draws me to this role, \(role), is the chance to do work I care about. " }
            if let highlight { answer += "In my experience I \(highlight), and I'd bring that same approach here. " }
            else { answer += "I like solving real problems, learning quickly and working closely with a team. " }
            answer += "I think that makes me a good fit, and I'm excited about what I could contribute."
            return header + answer
        }
    }

    static func answer(question: String, category: InterviewType, context: InterviewContext) -> String {
        let highlights = resumeHighlights(context.resume)
        let anchor = highlights.first.map { "“\($0)”" }
        let header = "_Mock suggestion — connect an AI provider in Settings for real answers._\n\n"

        switch category {
        case .behavioral:
            let situation = anchor.map { "Pick the résumé item \($0) and set the scene in one sentence." }
                ?? "Hypothetical example: a project where a deadline was at risk. Replace it with a real one."
            var text = header + """
            **Situation:** \(situation)
            **Task:** State what you were responsible for and why it mattered.
            **Action:** Two or three concrete steps *you* took; say “I”, not “we”.
            **Result:** A measurable outcome, then what you learned.
            """
            if highlights.isEmpty {
                text += "\n\nMissing detail: add your résumé so suggestions can reference your real experience."
            } else {
                text += "\n\nMissing detail: the résumé does not state a metric for this result. Add one only if it is true."
            }
            return text + "\nDelivery tip: aim for about 90 seconds."

        case .technical:
            return header + """
            **Explanation:** Restate the problem in your own words before solving it: “\(question.prefix(90))”.
            **Assumptions:**
            - Input size and constraints are moderate unless the interviewer says otherwise.
            - Correctness first, then optimise.
            **Suggested approach:**
            1. Clarify inputs, outputs and edge cases.
            2. Describe a straightforward solution and its time/space complexity.
            3. Improve it, naming the trade-off (memory vs. speed, consistency vs. availability).
            4. Walk through one example and one edge case.
            """

        case .general:
            let roleLine = context.jobDescription.split(whereSeparator: \.isNewline).first.map { String($0.prefix(100)) }
            var bullets = [
                "Lead with a one-sentence answer, then support it.",
                roleLine.map { "Connect it to the role: “\($0)”." } ?? "Connect it to the role. Missing detail: add the job description.",
            ]
            if let anchor { bullets.append("Use real evidence from your résumé: \(anchor).") }
            else { bullets.append("Missing detail: add your résumé for grounded examples.") }
            bullets.append("Close by saying why this matters for the team.")
            return header + bullets.map { "- " + $0 }.joined(separator: "\n") + "\nDelivery tip: keep it under a minute."
        }
    }

    static let questionBank: [InterviewType: [String]] = [
        .behavioral: [
            "Tell me about a time you had to deliver under a tight deadline.",
            "Describe a situation where you disagreed with a teammate. How did you resolve it?",
            "Give me an example of a mistake you made and what you learned from it.",
            "Tell me about a project you are most proud of.",
        ],
        .technical: [
            "How would you design a URL shortening service?",
            "Explain the difference between a process and a thread.",
            "How would you find duplicate entries in a very large list?",
            "Walk me through how you would debug a slow API endpoint.",
        ],
        .general: [
            "Why are you interested in this role?",
            "What are your main strengths for this position?",
            "Where would you like to grow in the next two years?",
            "Walk me through your background.",
        ],
    ]

    static func practiceQuestion(type: InterviewType, previous: [String]) -> String {
        let bank = questionBank[type] ?? []
        return bank.first { !previous.contains($0) } ?? "Is there anything else about your experience you would like to highlight?"
    }

    // MARK: Heuristic feedback (deterministic, offline)

    struct Scores: Equatable { var clarity: Int; var relevance: Int; var completeness: Int }

    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    static func scores(question: String, answer: String, type: InterviewType, context: InterviewContext) -> Scores {
        let answerWords = words(answer)
        guard !answerWords.isEmpty else { return Scores(clarity: 1, relevance: 1, completeness: 1) }

        let sentences = answer.split { ".!?".contains($0) }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let averageSentence = Double(answerWords.count) / Double(max(sentences.count, 1))
        let clarity = averageSentence <= 22 ? 4 : (averageSentence <= 35 ? 3 : 2)

        let stop: Set<String> = ["the", "a", "an", "and", "or", "to", "of", "in", "you", "your", "me", "i", "is", "are", "was", "how", "what", "why", "tell", "about", "time", "did", "do", "would", "with", "for", "on", "that", "this", "it"]
        let questionTerms = Set(words(question + " " + context.jobDescription)).subtracting(stop)
        let overlap = Set(answerWords).intersection(questionTerms).count
        let relevance = min(5, 1 + overlap)

        var completeness: Int
        if type == .behavioral {
            let cues = [["situation", "when", "while", "at"], ["task", "responsible", "goal", "needed"], ["i", "built", "led", "decided", "implemented"], ["result", "outcome", "reduced", "increased", "improved", "learned"]]
            let set = Set(answerWords)
            completeness = 1 + cues.filter { !set.isDisjoint(with: $0) }.count
        } else {
            completeness = answerWords.count >= 120 ? 5 : (answerWords.count >= 60 ? 4 : (answerWords.count >= 25 ? 3 : 2))
        }
        completeness = min(5, completeness)
        return Scores(clarity: clarity, relevance: relevance, completeness: completeness)
    }

    static func feedback(question: String, answer: String, type: InterviewType, context: InterviewContext) -> String {
        let s = scores(question: question, answer: answer, type: type, context: context)
        let wordCount = words(answer).count
        var tips: [String] = []
        if s.clarity < 4 { tips.append("Use shorter sentences; lead with the main point.") }
        if s.relevance < 3 { tips.append("Echo the question's key terms and tie back to the role.") }
        if s.completeness < 4 {
            tips.append(type == .behavioral ? "Cover all four STAR parts, ending with a concrete result." : "Add one more level of detail: trade-offs, an example, or an edge case.")
        }
        if wordCount < 40 { tips.append("Expand a little; this answer is \(wordCount) words.") }
        if tips.isEmpty { tips.append("Solid structure. Practise saying it aloud within 90 seconds.") }

        return """
        _Mock feedback — heuristic scoring, not an AI review._

        **Clarity:** \(s.clarity)/5 — based on sentence length and structure.
        **Relevance:** \(s.relevance)/5 — based on overlap with the question and job description.
        **Completeness:** \(s.completeness)/5 — \(type == .behavioral ? "based on STAR coverage." : "based on depth and length.")
        **Improve next time:**
        \(tips.prefix(3).map { "- " + $0 }.joined(separator: "\n"))
        """
    }
}
