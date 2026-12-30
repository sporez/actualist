import SwiftUI

/// Opaque review surfaces use the same palette and border as Apply Template.
/// Native navigation and action buttons provide their own Liquid Glass.
extension View {
    func actualistReviewCard(padding: CGFloat = 14) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .actualistCardSurface()
    }
}

struct ReviewSheetContent<Content: View>: View {
    var alignment: HorizontalAlignment = .leading
    var spacing: CGFloat = 14
    var appliesAccentTint = true
    @ViewBuilder let content: Content

    var body: some View {
        ReviewSheetScroll(appliesAccentTint: appliesAccentTint) {
            VStack(alignment: alignment, spacing: spacing) {
                content
            }
        }
    }
}

/// Use directly when the caller needs its own stack, such as lazy drag rows.
struct ReviewSheetScroll<Content: View>: View {
    var appliesAccentTint = true
    @ViewBuilder let content: Content

    @ViewBuilder var body: some View {
        let scroll = ScrollView {
            content.reviewSheetColumn()
        }
        .background(ActualistTheme.background)
        .foregroundStyle(ActualistTheme.primaryText)

        if appliesAccentTint {
            scroll.tint(ActualistTheme.accent)
        } else {
            scroll
        }
    }
}

extension View {
    func reviewSheetColumn(topPadding: CGFloat = 12) -> some View {
        padding(.horizontal, 22)
            .padding(EdgeInsets(top: topPadding, leading: 0, bottom: 12, trailing: 0))
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
    }
}

/// Floats the review actions over the scroll content exactly like the
/// `BudgetTemplateConfirmationSheet` master: no bar background, the system
/// scroll-edge effect softens content passing under the buttons.
extension View {
    func reviewSheetBottomBar<Actions: View>(
        @ViewBuilder actions: @escaping () -> Actions
    ) -> some View {
        safeAreaBar(edge: .bottom, spacing: 0) {
            ReviewSheetActions { actions() }
        }
    }
}

/// Input-surface treatment for plain text fields on review sheets so they
/// read as editable inputs. Matches the app's rounded control-surface
/// precedent (the search field in `TransactionBatchCategoryPickerView`).
struct ReviewSheetFieldStyle: ViewModifier {
    @Environment(\.actualistDensity) private var density

    func body(content: Content) -> some View {
        content
            .font(ActualistTypography.body(for: density))
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(ActualistTheme.control, in: RoundedRectangle(cornerRadius: ActualistTheme.Radius.control, style: .continuous))
    }
}

extension View {
    func reviewSheetFieldStyle() -> some View {
        modifier(ReviewSheetFieldStyle())
    }
}

struct ReviewSheetHeader: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(spacing: 6) {
            Text(title)
                .font(.title2.weight(.bold))
                .foregroundStyle(ActualistTheme.primaryText)
            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(ActualistTheme.secondaryText)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
    }
}

struct ReviewSheetActions<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ViewBuilder let content: Content

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            content
        }
        .font(.subheadline.weight(.semibold))
        .controlSize(.small)
        .frame(maxWidth: 520)
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }
}

/// The secondary (cancel/back) action of a review sheet's bottom bar. The
/// native glass button style supplies the chrome; there is no wrapper surface.
struct ReviewSheetSecondaryButton: View {
    var title = "Cancel"
    var role: ButtonRole? = .cancel
    /// A lone action that fills the bar, such as "Cancel Sync", wraps like the primary button.
    var fillsWidth = false
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            if fillsWidth {
                Text(title)
                    .reviewSheetActionLabel()
            } else {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 32)
                    .padding(.horizontal, 12)
            }
        }
        .buttonStyle(.glass)
    }
}

/// The "…" menu at the end of a review sheet's bottom bar, for actions beside the primary one.
struct ReviewSheetMoreMenu<Items: View>: View {
    let accessibilityLabel: String
    @ViewBuilder let items: Items

    var body: some View {
        Menu {
            items
        } label: {
            Image(systemName: "ellipsis")
                .frame(minWidth: 20, minHeight: 32)
        }
        .buttonStyle(.glass)
        .accessibilityLabel(accessibilityLabel)
    }
}

extension View {
    /// The label of a review sheet's full-width action: it wraps and centers
    /// at accessibility text sizes instead of truncating.
    func reviewSheetActionLabel() -> some View {
        font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 32)
    }

    /// The chrome of a review sheet's confirming action, for a control that is
    /// not a `Button` (a `ShareLink`). A `Button` uses `ReviewSheetPrimaryButton`.
    func reviewSheetPrimaryStyle(tint: Color = ActualistTheme.accent) -> some View {
        buttonStyle(.glassProminent).tint(tint)
    }
}

/// The confirming action of a review sheet's bottom bar.
struct ReviewSheetPrimaryButton<Label: View>: View {
    var role: ButtonRole? = nil
    var tint: Color = ActualistTheme.accent
    let action: () -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Button(role: role, action: action) {
            label
                .reviewSheetActionLabel()
        }
        .reviewSheetPrimaryStyle(tint: tint)
    }
}

struct ReviewSummaryRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let title: String
    let value: String
    let symbol: String
    var valueColor: Color? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                // Fixed: the glyph sits in a fixed 24 pt tile.
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ActualistTheme.secondaryText)
                .frame(width: 24, height: 24)
                .background(ActualistTheme.control, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)

            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
            layout {
                Text(title)
                    .foregroundStyle(ActualistTheme.secondaryText)
                if !dynamicTypeSize.isAccessibilitySize {
                    Spacer(minLength: 8)
                }
                Text(value)
                    .monospacedDigit()
                    .foregroundStyle(valueColor ?? ActualistTheme.primaryText)
                    .multilineTextAlignment(dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 2)
        }
        .font(.subheadline)
        .accessibilityElement(children: .contain)
    }
}
