import SwiftUI
import UIKit

/// Answers one window's system screenshot with a Full Page version of the
/// Spending or account register it shows. iOS asks at every screenshot, before
/// anyone picks Full Page. Without an answer the editor offers only the screen,
/// so every doubt returns none.
@MainActor
final class RegisterScreenshotCoordinator: NSObject, UIScreenshotServiceDelegate {
    /// The register on screen when a screenshot was taken, nil when none was.
    private struct Capture {
        weak var source: RegisterScreenshotSource?
    }

    private var sources: [RegisterScreenshotSource] = []
    private weak var scene: UIWindowScene?
    /// Noted as the screenshot is taken. By the time iOS asks for the page, its
    /// editor has made the window inactive, as Control Center would have.
    private var capture: Capture?
    /// Moves on when the window goes to the background, which drops a page
    /// still being drawn even if the window is back before it is done.
    private var foreground = OperationGeneration()

    /// Two registers are mounted only while a layout change swaps them.
    private var shownSource: RegisterScreenshotSource? {
        sources.count == 1 ? sources.first : nil
    }

    func connect(to scene: UIWindowScene) {
        self.scene = scene
        scene.screenshotService?.delegate = self
        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(screenshotTaken),
            name: UIApplication.userDidTakeScreenshotNotification, object: nil
        )
        center.addObserver(
            self, selector: #selector(enteredBackground), name: UIScene.didEnterBackgroundNotification, object: scene
        )
    }

    func attach(_ source: RegisterScreenshotSource) {
        detach(source)
        sources.append(source)
    }

    func detach(_ source: RegisterScreenshotSource) {
        sources.removeAll { $0 === source }
    }

    @objc private func screenshotTaken() {
        guard let scene else { return }
        let isClear = scene.activationState == .foregroundActive && Self.isUncovered(scene)
        capture = Capture(source: isClear ? shownSource : nil)
    }

    @objc func enteredBackground() {
        foreground.begin()
        capture = nil
    }

    // The requirement is optional, so a misspelled name would compile and never run.
    func screenshotServiceGeneratePDFRepresentation(
        _ screenshotService: UIScreenshotService
    ) async -> (Data?, Int, CGRect) {
        let captured = capture
        capture = nil
        guard let scene = screenshotService.windowScene else { return (nil, 0, .zero) }
        let source = captured.map(\.source) ?? (scene.activationState == .foregroundActive ? shownSource : nil)
        // The editor makes the window inactive, so only the background counts here.
        guard let source, let page = await fullPage(of: source, isClear: {
            scene.activationState != .background && Self.isUncovered(scene)
        }) else { return (nil, 0, .zero) }
        return (page.pdf, 0, page.visibleRect)
    }

    /// The register as a one-page PDF. Drawing takes several turns, so whatever
    /// made the register the right one to hand over is checked after each, the
    /// last included. Nil once it is not.
    func fullPage(of source: RegisterScreenshotSource, isClear: () -> Bool) async -> RegisterScreenshotPage? {
        let visit = foreground.current
        guard isClear(), shownSource === source, let snapshot = source.snapshot() else { return nil }
        return await RegisterScreenshotPage.make(snapshot) {
            isClear() && foreground.isCurrent(visit, requiringNotCancelled: true)
                && shownSource === source && source.stillShows(snapshot)
        }
    }

    private static func isUncovered(_ scene: UIWindowScene) -> Bool {
        PresentedScreens.current(in: scene).depth == 0
    }
}

/// A mounted register, as its window's screenshot reads it. It keeps no rows:
/// they are read from the feed's own display state when iOS asks.
@MainActor
final class RegisterScreenshotSource {
    /// What the register is drawn with on screen.
    struct Style: Equatable {
        var width: CGFloat
        var density = ActualistDisplayDensity.comfortable
        var currency = BudgetCurrency.usd
        var colorScheme = ColorScheme.dark
        var dynamicTypeSize = DynamicTypeSize.large
        var legibilityWeight: LegibilityWeight?
        var layoutDirection = LayoutDirection.leftToRight
        var locale = Locale.current
        var minimumRowHeight: CGFloat = 0
        var displayScale: CGFloat = 1
    }

    /// The state of the screen that the feed's model does not hold.
    struct Presentation: Equatable {
        var style: Style
        /// Selecting or reconciling, which adds controls to the register.
        var isEditing = false
        /// The budget opening the screen last updated for.
        var sessionGeneration: Int
    }

    private weak var model: AccountTransactionsViewModel?
    private weak var visit: NotificationTransactionVisit?
    private weak var appState: AppState?
    private var presentation: Presentation?
    /// The part of the list on screen, in the list's own coordinates.
    var visibleRect = CGRect.zero

    func update(
        _ presentation: Presentation,
        model: AccountTransactionsViewModel,
        visit: NotificationTransactionVisit,
        appState: AppState
    ) {
        self.presentation = presentation
        self.model = model
        self.visit = visit
        self.appState = appState
    }

    func snapshot() -> RegisterScreenshotSnapshot? {
        guard let model, let visit, let appState, let presentation,
              !presentation.isEditing, presentation.style.width > 0,
              model.scope.categoryDetails == nil,
              let opening = currentOpening else { return nil }
        let display = model.displayState(in: appState, visit: visit, currency: presentation.style.currency)
        guard display.transactionCount > 0 else { return nil }
        return RegisterScreenshotSnapshot(
            opening: opening,
            scope: model.scope,
            display: display,
            highlightsIncomeAmounts: appState.settings.greenIncomeTransactionAmountsEnabled,
            style: presentation.style,
            visibleRect: visibleRect
        )
    }

    /// False once the budget was switched or reopened, Sample Values changed or
    /// the register began selecting or reconciling.
    func stillShows(_ snapshot: RegisterScreenshotSnapshot) -> Bool {
        presentation?.isEditing == false && currentOpening == snapshot.opening
    }

    /// Nil while the budget the screen was drawn for is not the open one.
    private var currentOpening: RegisterScreenshotSnapshot.Opening? {
        guard let appState, appState.isReadyForMainTabs,
              let budgetID = appState.settings.selectedBudgetID,
              !appState.budgetSessionTransitions.isReplacingSession(of: budgetID),
              presentation?.sessionGeneration == appState.localFirstStore.budgetSessionGeneration else { return nil }
        return .init(
            budgetID: budgetID,
            sessionGeneration: appState.localFirstStore.budgetSessionGeneration,
            showsSampleValues: appState.settings.randomizedDisplayValuesEnabled
        )
    }
}

/// Everything one Full Page render draws. It lives only as long as the render.
struct RegisterScreenshotSnapshot {
    struct Opening: Equatable {
        let budgetID: String
        let sessionGeneration: Int
        let showsSampleValues: Bool
    }

    let opening: Opening
    let scope: TransactionFeedScope
    let display: AccountTransactionsDisplayState
    let highlightsIncomeAmounts: Bool
    let style: RegisterScreenshotSource.Style
    let visibleRect: CGRect
}

extension View {
    /// Offers the register for its window's Full Page screenshot while it is on
    /// screen. A category's transactions are never offered.
    func registerScreenshotSource(
        model: AccountTransactionsViewModel,
        visit: NotificationTransactionVisit,
        isEditing: Bool
    ) -> some View {
        modifier(RegisterScreenshotSourceModifier(model: model, visit: visit, isEditing: isEditing))
    }
}

private struct RegisterScreenshotSourceModifier: ViewModifier {
    @Environment(ActualistSceneDelegate.self) private var window: ActualistSceneDelegate?
    @Environment(AppState.self) private var appState
    @Environment(\.actualistDensity) private var density
    @Environment(\.budgetCurrency) private var currency
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.locale) private var locale
    @Environment(\.defaultMinListRowHeight) private var minimumRowHeight
    @Environment(\.displayScale) private var displayScale
    @State private var source = RegisterScreenshotSource()
    @State private var width: CGFloat = 0

    let model: AccountTransactionsViewModel
    let visit: NotificationTransactionVisit
    let isEditing: Bool

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { source.visibleRect = $1 }
            .onChange(of: presentation, initial: true) { _, presentation in
                source.update(presentation, model: model, visit: visit, appState: appState)
            }
            .onAppear {
                guard model.scope.categoryDetails == nil else { return }
                window?.registerScreenshots.attach(source)
            }
            .onDisappear { window?.registerScreenshots.detach(source) }
    }

    private var presentation: RegisterScreenshotSource.Presentation {
        .init(
            style: .init(
                width: width, density: density, currency: currency, colorScheme: colorScheme,
                dynamicTypeSize: dynamicTypeSize, legibilityWeight: legibilityWeight,
                layoutDirection: layoutDirection, locale: locale,
                minimumRowHeight: minimumRowHeight, displayScale: displayScale
            ),
            isEditing: isEditing,
            sessionGeneration: appState.localFirstStore.budgetSessionGeneration
        )
    }
}
