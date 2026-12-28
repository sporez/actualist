import SwiftUI

struct TransactionBatchInteractionSheet: View {
    @Bindable var presentation: TransactionBatchPresentation
    let isPrivacyModeEnabled: Bool
    let feedContext: @MainActor () -> TransactionSelectionContext?
    let repository: any TransactionBatchRepositoryProtocol
    let onCommitted: @MainActor (TransactionBatchOutcome) -> Void

    var body: some View {
        Group {
            switch presentation.sheetContent {
            case .categoryPicker:
                if let categoryPicker = presentation.categoryPicker {
                    TransactionBatchCategoryPickerView(
                        workflow: categoryPicker,
                        onSelect: { categoryID in
                            presentation.selectCategory(
                                categoryID,
                                feedContext: feedContext(),
                                repository: repository
                            )
                        },
                        onCancel: { presentation.cancelSheet() }
                    )
                }
            case .review:
                reviewContent
            case nil:
                EmptyView()
            }
        }
        .interactiveDismissDisabled(presentation.preventsSheetDismissal)
    }

    @ViewBuilder
    private var reviewContent: some View {
        switch presentation.selection.state {
        case .preparing:
            TransactionCommandProgressSheet(title: "Preparing Review", message: "Checking your selection…")
        case .reviewing(let review):
            TransactionBatchReviewSheet(
                review: review,
                isPrivacyModeEnabled: isPrivacyModeEnabled,
                onCancel: { presentation.cancelSheet() },
                onConfirm: {
                    presentation.confirm(
                        repository: repository,
                        currentFeedContext: feedContext,
                        onCommitted: onCommitted
                    )
                }
            )
        case .submitting:
            TransactionCommandProgressSheet(title: "Saving Changes", message: "Saving your changes…")
        case .inactive, .selecting, .failed:
            EmptyView()
        }
    }
}
