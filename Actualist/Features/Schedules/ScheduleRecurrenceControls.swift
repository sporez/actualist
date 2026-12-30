import SwiftUI

/// The repeating-date controls of the schedule editor, shared with a rule's recurring date
/// condition. Every edit goes through `ScheduleEditorDraft`.
struct ScheduleRecurrenceControls: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Binding var draft: ScheduleEditorDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DatePicker("Starts", selection: Binding(
                get: { ScheduleEditorDraft.date(from: draft.recurrenceStartDayID) },
                set: { draft.setRecurrenceStart($0) }
            ), displayedComponents: .date)
                .datePickerStyle(.compact)
            ScheduleFormRow("Repeats every") {
                TextField("Every", text: Binding(
                    get: { draft.intervalText },
                    set: { draft.setIntervalText($0) }
                ))
                .keyboardType(.numberPad)
                .multilineTextAlignment(.center)
                .frame(width: 54)
                .accessibilityLabel("Repeat interval")
                .reviewSheetFieldStyle()
                Picker("Repeats", selection: Binding(
                    get: { draft.frequency },
                    set: { draft.selectFrequency($0) }
                )) {
                    Text("Day").tag(ActualScheduleFrequency.daily)
                    Text("Week").tag(ActualScheduleFrequency.weekly)
                    Text("Month").tag(ActualScheduleFrequency.monthly)
                    Text("Year").tag(ActualScheduleFrequency.yearly)
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }
            if draft.frequency == .monthly { monthlyPatternControls }
            Toggle("Move weekend dates", isOn: Binding(
                get: { draft.skipWeekend },
                set: { draft.setSkipWeekend($0) }
            ))
            .accessibilityIdentifier("schedule-editor-skip-weekend")
            if draft.skipWeekend {
                ScheduleFormRow("Move to") {
                    Picker("Weekend adjustment", selection: Binding(
                        get: { draft.weekendAdjustment },
                        set: { draft.setWeekendAdjustment($0) }
                    )) {
                        Text("Before weekend").tag(ActualScheduleWeekendAdjustment.before)
                        Text("After weekend").tag(ActualScheduleWeekendAdjustment.after)
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                }
            }
            ScheduleFormRow("Ends") {
                Picker("Ends", selection: Binding(
                    get: { draft.endingMode },
                    set: { draft.selectEndingMode($0) }
                )) {
                    ForEach(ScheduleEditorEndingMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }
            if draft.endingMode == .afterOccurrences {
                ScheduleFormRow("Occurrences") {
                    TextField("Number of occurrences", text: Binding(
                        get: { draft.endingCountText },
                        set: { draft.setEndingCountText($0) }
                    ))
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.center)
                    .frame(width: 70)
                    .reviewSheetFieldStyle()
                }
            } else if draft.endingMode == .onDate {
                DatePicker("End date", selection: Binding(
                    get: { ScheduleEditorDraft.date(from: draft.endingDayID) },
                    set: { draft.setEndingDay($0) }
                ), displayedComponents: .date)
                    .datePickerStyle(.compact)
            }
        }
    }

    private var monthlyPatternControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            ReviewSheetFootnote(draft.patterns.isEmpty
                ? "By default, this repeats on the same day of the month as the start date."
                : "Monthly date patterns")
            ForEach(Array(draft.patterns.enumerated()), id: \.offset) { index, pattern in
                monthlyPatternRow(pattern, at: index)
                    .padding(.vertical, 3)
            }
            Menu {
                Button("Day of month", systemImage: "calendar") {
                    draft.addMonthlyDayPattern()
                }
                Button("Nth weekday", systemImage: "calendar.badge.clock") {
                    draft.addMonthlyWeekdayPattern()
                }
            } label: {
                Label("Add date pattern", systemImage: "plus.circle")
                    .font(.subheadline.weight(.semibold))
            }
            .accessibilityIdentifier("schedule-pattern-add")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func monthlyPatternRow(_ pattern: ActualSchedulePattern, at index: Int) -> some View {
        let patternLayout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 8))
        patternLayout {
            Text(Self.patternRowLabel(pattern)).foregroundStyle(ActualistTheme.primaryText)
            Spacer(minLength: 12)
            switch pattern {
            case .dayOfMonth(let day):
                Picker("Day of month", selection: Binding(
                    get: { day },
                    set: { draft.replacePattern(at: index, with: .dayOfMonth($0)) }
                )) {
                    ForEach(Self.monthDays, id: \.self) { value in
                        Text(Self.dayOfMonthLabel(value)).tag(value)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .accessibilityIdentifier("schedule-pattern-day-\(index)")
            case .weekday(let weekday, let ordinal):
                Picker("Occurrence", selection: Binding(
                    get: { ordinal },
                    set: { draft.replacePattern(at: index, with: .weekday(weekday, ordinal: $0)) }
                )) {
                    ForEach(Self.weekdayOrdinals, id: \.self) { value in
                        Text(Self.ordinalLabel(value)).tag(value)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .accessibilityIdentifier("schedule-pattern-ordinal-\(index)")
                Picker("Weekday", selection: Binding(
                    get: { weekday },
                    set: { draft.replacePattern(at: index, with: .weekday($0, ordinal: ordinal)) }
                )) {
                    ForEach(ActualScheduleWeekday.allCases, id: \.self) { value in
                        Text(String(value.fullName.prefix(3))).tag(value)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .accessibilityIdentifier("schedule-pattern-weekday-\(index)")
            }
            Button(role: .destructive) {
                draft.removePattern(at: index)
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove date pattern")
            .accessibilityIdentifier("schedule-pattern-remove-\(index)")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static func patternRowLabel(_ pattern: ActualSchedulePattern) -> String {
        if case .dayOfMonth = pattern { return "Day" }
        return "On the"
    }

    private static let weekdayOrdinals: [Int] = [1, 2, 3, 4, 5, -1, -2, -3, -4, -5]
    private static let monthDays: [Int] = Array(1...31) + Array((-31)...(-1))

    private static func dayOfMonthLabel(_ day: Int) -> String {
        if day == -1 { return "Last day of month" }
        if day < 0 { return "\(-day) days from month end" }
        return "Day \(day)"
    }

    private static func ordinalLabel(_ ordinal: Int) -> String {
        if ordinal == -1 { return "Last" }
        if ordinal < 0 { return "\(-ordinal) from last" }
        return switch ordinal {
        case 1: "First"
        case 2: "Second"
        case 3: "Third"
        case 4: "Fourth"
        default: "Fifth"
        }
    }
}

/// A descriptor on the left with its control on the right.
struct ScheduleFormRow<Control: View>: View {
    private let title: String
    private let control: Control

    init(_ title: String, @ViewBuilder control: () -> Control) {
        self.title = title
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title).foregroundStyle(ActualistTheme.primaryText)
            Spacer(minLength: 12)
            control
        }
    }
}
