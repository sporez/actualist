import SwiftUI

/// A register drawn as one tall PDF page. It lays out the feed's own row views
/// a few at a time and yields in between, so a long register neither blocks the
/// app nor needs a bitmap of its full height. It never builds the live `List`,
/// whose rows report what was seen and whose footer loads older transactions.
@MainActor
struct RegisterScreenshotPage {
    let pdf: Data
    /// The part that was on screen, in PDF coordinates. The editor opens there.
    let visibleRect: CGRect

    /// Rows laid out in one turn of the main actor.
    private static let sectionSize = 20

    /// Nil when `isCurrent` turns false or the page cannot be made, never a
    /// page with rows missing.
    static func make(_ snapshot: RegisterScreenshotSnapshot, isCurrent: () -> Bool) async -> RegisterScreenshotPage? {
        let style = snapshot.style
        var sections: [(renderer: ImageRenderer<RegisterScreenshotSection>, height: CGFloat)] = []
        var page = CGRect(x: 0, y: 0, width: style.width, height: 0)
        let items = items(of: snapshot)
        for start in stride(from: 0, to: items.count, by: sectionSize) {
            let renderer = ImageRenderer(content: RegisterScreenshotSection(
                snapshot: snapshot, items: Array(items[start..<min(start + sectionSize, items.count)])
            ))
            renderer.proposedSize = ProposedViewSize(width: style.width, height: nil)
            renderer.scale = style.displayScale
            var height: CGFloat = 0
            // The page needs its height before anything is drawn on it.
            renderer.render { size, _ in height = size.height }
            guard height > 0 else { return nil }
            sections.append((renderer, height))
            page.size.height += height
            await Task.yield()
            guard isCurrent() else { return nil }
        }

        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &page, nil) else { return nil }
        context.beginPDFPage(nil)
        var environment = EnvironmentValues()
        environment.colorScheme = style.colorScheme
        context.setFillColor(ActualistTheme.background.resolve(in: environment).cgColor)
        context.fill(page)
        var top = page.height
        for section in sections {
            top -= section.height
            section.renderer.render { _, draw in
                context.saveGState()
                context.translateBy(x: 0, y: top)
                draw(context)
                context.restoreGState()
            }
            await Task.yield()
            guard isCurrent() else { return nil }
        }
        context.endPDFPage()
        context.closePDF()
        let visibleHeight = min(snapshot.visibleRect.height, page.height)
        let visibleTop = min(max(snapshot.visibleRect.minY, 0), page.height - visibleHeight)
        return RegisterScreenshotPage(pdf: data as Data, visibleRect: CGRect(
            x: 0, y: page.height - visibleTop - visibleHeight, width: page.width, height: visibleHeight
        ))
    }

    private static func items(of snapshot: RegisterScreenshotSnapshot) -> [RegisterScreenshotSection.Item] {
        [.title] + snapshot.display.groups.flatMap { group in
            [.heading(group.title)] + group.rows.enumerated().map { index, row in
                .row(row, GroupedRowPosition(index: index, count: group.rows.count))
            }
        } + [.end]
    }
}

/// Consecutive pieces of the register, stacked as its list stacks them.
private struct RegisterScreenshotSection: View {
    enum Item {
        case title
        case heading(String)
        case row(AccountTransactionRowPresentation, GroupedRowPosition)
        case end
    }

    let snapshot: RegisterScreenshotSnapshot
    let items: [Item]

    var body: some View {
        let style = snapshot.style
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items.indices, id: \.self) { index in
                view(for: items[index])
            }
        }
        .frame(width: style.width)
        .environment(\.actualistDensity, style.density)
        .environment(\.budgetCurrency, style.currency)
        .environment(\.colorScheme, style.colorScheme)
        .environment(\.dynamicTypeSize, style.dynamicTypeSize)
        .environment(\.legibilityWeight, style.legibilityWeight)
        .environment(\.layoutDirection, style.layoutDirection)
        .environment(\.locale, style.locale)
    }

    @ViewBuilder
    private func view(for item: Item) -> some View {
        switch item {
        case .title:
            title
        case .heading(let title):
            AccountTransactionGroupHeading(title: title)
                .frame(minHeight: snapshot.style.minimumRowHeight)
        case .row(let row, let position):
            TransactionRow(
                row: row,
                isPrivacyModeEnabled: snapshot.opening.showsSampleValues,
                highlightsIncomeAmounts: snapshot.highlightsIncomeAmounts,
                showsBottomSeparator: position.showsSeparator
            )
            .frame(minHeight: snapshot.style.minimumRowHeight)
            .background(ActualistTheme.surface)
            .clipShape(position.shape)
            .padding(.horizontal, AccountTransactionFeedRows.cardMargin)
        case .end:
            Color.clear.frame(height: AccountTransactionFeedRows.cardMargin)
        }
    }

    /// The navigation bar's title, and the account's balance under it.
    private var title: some View {
        VStack(spacing: 0) {
            Text(snapshot.display.title)
                .font(.headline)
                .foregroundStyle(ActualistTheme.primaryText)
            if snapshot.opening.showsSampleValues {
                Text(SampleValuesNotice.subtitle)
                    .font(.caption)
                    .foregroundStyle(ActualistTheme.secondaryText)
            }
            if snapshot.scope.showsSummaryHeader {
                AccountTransactionsSummaryView(
                    scope: snapshot.scope,
                    displayState: snapshot.display,
                    categoryCarryoverIsEnabled: nil,
                    categoryNotePresentation: nil,
                    categoryCarryoverIsUpdating: false,
                    categoryCarryoverErrorMessage: nil,
                    onCategoryCarryoverChanged: { _ in }
                )
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 16)
    }
}
