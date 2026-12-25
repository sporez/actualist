import SwiftUI

/// Drops the entry into the app icon's envelope, then closes the log screen.
struct LogResultView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.watchPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasDropped = false
    @State private var isSealed = false
    @State private var didShowRefusal = false
    let result: WatchClient.LogResult
    let amountText: String

    var body: some View {
        if case .refused(let reason) = result {
            refused(reason)
        } else {
            VStack(spacing: 10) {
                EnvelopeView(cardProgress: hasDropped ? 1 : 0, amountText: amountText, checkProgress: isSealed && isSaved ? 1 : 0)
                    .aspectRatio(1.13, contentMode: .fit)
                    .containerRelativeFrame(.horizontal) { width, _ in width * 0.54 }
                VStack(spacing: 0) {
                    Text(isSaved ? "Saved" : "On Its Way")
                        .font(.system(.title3, design: .rounded, weight: .bold))
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(palette.secondaryText)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .opacity(isSealed ? 1 : 0)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { WatchBackdrop().ignoresSafeArea() }
            .sensoryFeedback(.success, trigger: isSealed)
            .contentShape(Rectangle())
            .onTapGesture { dismiss() }
            .task { await play() }
        }
    }

    private var isSaved: Bool {
        if case .saved = result { true } else { false }
    }

    private var detail: String {
        switch result {
        case .saved(let categoryName): categoryName ?? "In your budget"
        case .waiting: "Your iPhone will save it when it can."
        case .refused(let reason): reason
        }
    }

    private func play() async {
        do {
            try await Task.sleep(for: .milliseconds(250))
            withAnimation(reduceMotion ? nil : .spring(duration: 0.55, bounce: 0.22)) { hasDropped = true }
            try await Task.sleep(for: .milliseconds(420))
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.35)) { isSealed = true }
            // The screen closes before VoiceOver would reach the text.
            AccessibilityNotification.Announcement("\(isSaved ? "Saved" : "On its way"), \(detail)").post()
            #if DEBUG
            if WatchPreviewLaunch.isRequested { return }
            #endif
            try await Task.sleep(for: isSaved ? .seconds(1.6) : .seconds(2.6))
            dismiss()
        } catch {
            // The screen closed first.
        }
    }

    private func refused(_ reason: String) -> some View {
        ScrollView {
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(palette.danger)
                Text("Not Saved").font(.system(.title3, design: .rounded, weight: .bold))
                Text(reason).font(.footnote).foregroundStyle(palette.secondaryText).multilineTextAlignment(.center)
                Text("It stays under Spending until you retry or delete it.")
                    .font(.caption2).foregroundStyle(palette.secondaryText).multilineTextAlignment(.center)
                Button("Done") { dismiss() }.buttonStyle(.glass)
            }
            .padding(.horizontal, 6)
        }
        .sensoryFeedback(.error, trigger: didShowRefusal)
        .onAppear { didShowRefusal = true }
    }
}
