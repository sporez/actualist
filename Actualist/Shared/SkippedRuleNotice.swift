enum SkippedRuleNotice {
    static let message = "Actualist skipped one or more matching rules it doesn’t support. Check the transaction details."

    static func appending(to summary: String) -> String {
        "\(summary) \(message)"
    }
}
