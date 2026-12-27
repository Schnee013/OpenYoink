import AppKit
import SwiftUI

enum IslandTimerMinutesParser {
    static let minimum = 1
    static let maximum = 360

    /// Extracts up to three decimal digits (accepting full-width CJK digits too)
    /// and clamps values strictly above `maximum` so the display stays valid.
    static func sanitize(_ raw: String) -> String {
        var digits = ""
        digits.reserveCapacity(3)
        for scalar in raw.unicodeScalars {
            let ascii: Character?
            if (0x30...0x39).contains(scalar.value) {
                ascii = Character(scalar)
            } else if (0xFF10...0xFF19).contains(scalar.value),
                      let mapped = UnicodeScalar(scalar.value - 0xFF10 + 0x30) {
                ascii = Character(mapped)
            } else {
                ascii = nil
            }
            if let ascii {
                digits.append(ascii)
                if digits.count == 3 { break }
            }
        }
        if let value = Int(digits), value > maximum {
            return "\(maximum)"
        }
        return digits
    }

    static func parsed(_ text: String, fallback: Int) -> Int {
        let clampedFallback = min(maximum, max(minimum, fallback))
        guard let value = Int(text), value > 0 else { return clampedFallback }
        return min(maximum, max(minimum, value))
    }
}

extension IslandTimerStore.Mode {
    var accentTint: Color {
        switch self {
        case .focus: Color(red: 0.22, green: 0.86, blue: 0.48)
        case .rest: Color(red: 0.26, green: 0.67, blue: 1.0)
        }
    }
}

@MainActor
private func activeTimerFieldEditor() -> NSTextView? {
    if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isFieldEditor {
        return editor
    }
    return NSApp.windows
        .compactMap { $0.firstResponder as? NSTextView }
        .first(where: \.isFieldEditor)
}

@MainActor
private func resignTimerFieldEditor() {
    guard let editor = activeTimerFieldEditor(),
          let window = editor.window else { return }
    _ = window.makeFirstResponder(nil)
}

struct IslandTimerView: View {
    @Environment(SettingsStore.self) private var settings

    var body: some View {
        let isCompact = settings.islandCompactTimerEnabled
        IslandCompactTimerCard(isCompact: isCompact)
            .frame(height: IslandGeometryResolver.timerZoneHeight(hasTimer: true, isCompact: isCompact))
    }
}

/// Focus and Break controls shared by the single-row strip and three-row card.
struct IslandCompactTimerCard: View {
    var isCompact = true

    @Environment(IslandTimerStore.self) private var timerStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var customMinutes = 25
    @State private var minutesText = "25"
    @State private var isTitleHovering = false
    @FocusState private var titleFocused: Bool
    @FocusState private var minutesFocused: Bool

    var body: some View {
        Group {
            if isCompact {
                compactBody
            } else {
                classicBody
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isCompact ? .center : .top)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.042))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            timerStore.state == .idle
                                ? IslandVisualStyle.hairline
                                : timerTint.opacity(0.36),
                            lineWidth: 0.75
                        )
                }
        }
        .overlay(alignment: .bottom) {
            if isCompact && timerStore.state != .idle {
                GeometryReader { proxy in
                    let fraction = min(1, max(0, timerStore.remainingFraction))
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Color.white.opacity(0.05))
                        Rectangle()
                            .fill(timerTint.opacity(0.86))
                            .frame(width: proxy.size.width * fraction)
                    }
                }
                .frame(height: 2)
                .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onAppear {
            syncMinutes(timerStore.configuredMinutes(for: timerStore.mode), persist: false)
        }
        .onChange(of: timerStore.mode) { _, mode in
            syncMinutes(timerStore.configuredMinutes(for: mode), persist: false)
            if mode != .focus && titleFocused {
                leaveGoalField()
            }
        }
        .onChange(of: minutesFocused) { _, focused in
            if focused {
                scheduleSelectAllMinutes(expectedText: minutesText)
            } else {
                commitMinutesField()
            }
        }
    }

    private var compactBody: some View {
        HStack(spacing: 8) {
            if timerStore.state == .idle {
                modeSelector
                    .fixedSize(horizontal: true, vertical: false)
            } else {
                compactActiveBadge
                    .fixedSize(horizontal: true, vertical: false)
            }

            if timerStore.mode == .focus && (timerStore.state == .idle || hasGoal) {
                goalField
            } else {
                Spacer(minLength: 6)
            }

            if timerStore.state == .idle {
                idleControls
                    .fixedSize(horizontal: true, vertical: false)
            } else {
                runningControls
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private var classicBody: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                classicHeader
                if timerStore.state == .idle {
                    modeSelector.fixedSize(horizontal: true, vertical: false)
                } else {
                    classicActiveBadge.fixedSize(horizontal: true, vertical: false)
                    Text(classicStatusDetail)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(IslandVisualStyle.tertiaryText)
                        .lineLimit(1)
                }
            }
            .frame(height: 26)

            HStack(spacing: 14) {
                countdown(fontSize: 34)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                Spacer(minLength: 8)

                if timerStore.state == .idle {
                    idleControls
                } else {
                    runningControls
                }
            }
            .frame(maxHeight: .infinity, alignment: .center)

            IslandProgressTrack(
                progress: timerStore.state == .idle ? 1 : timerStore.remainingFraction,
                tint: timerTint.opacity(0.88)
            )
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var classicHeader: some View {
        HStack(spacing: 6) {
            Image(systemName: timerStore.mode.systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(timerTint)

            if timerStore.mode == .focus {
                goalField
            } else {
                Text("Break")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                Spacer(minLength: 4)
            }
        }
        .frame(height: 24)
    }

    private var modeSelector: some View {
        HStack(spacing: isCompact ? 2 : 6) {
            ForEach(IslandTimerStore.Mode.allCases, id: \.self) { mode in
                modeButton(mode)
            }
        }
        .padding(isCompact ? 2 : 0)
        .background {
            if isCompact {
                Capsule()
                    .fill(Color.white.opacity(0.045))
                    .overlay {
                        Capsule().strokeBorder(IslandVisualStyle.hairline, lineWidth: 0.5)
                    }
            }
        }
    }

    private func modeButton(_ mode: IslandTimerStore.Mode) -> some View {
        let selected = timerStore.mode == mode
        let tint = mode.accentTint
        return Button {
            timerStore.selectMode(mode)
        } label: {
            HStack(spacing: isCompact ? 4.5 : 5) {
                Image(systemName: mode.systemImage)
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(isCompact && selected ? tint : selected ? .white : IslandVisualStyle.secondaryText)
                Text(mode.title)
                    .font(.system(size: 11, weight: isCompact && !selected ? .medium : .semibold))
                    .foregroundStyle(selected ? .white : IslandVisualStyle.secondaryText)
                    .lineLimit(1)
            }
            .padding(.horizontal, isCompact ? 9 : 10)
            .frame(height: isCompact ? 24 : 26)
            .background {
                if selected || !isCompact {
                    Capsule()
                        .fill(selected ? tint.opacity(isCompact ? 0.20 : 0.24) : IslandVisualStyle.controlFill)
                        .overlay {
                            Capsule().strokeBorder(
                                selected ? tint.opacity(isCompact ? 0.52 : 0.62) : IslandVisualStyle.hairline,
                                lineWidth: 0.75
                            )
                        }
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(IslandPressFeedbackStyle(reduceMotion: reduceMotion))
        .modifier(IslandSelectedAccessibilityModifier(selected: selected))
    }

    private var activeStatus: String {
        switch timerStore.state {
        case .idle, .running: timerStore.mode.title
        case .paused: String(localized: "Paused")
        case .finished: String(localized: "Time's up")
        }
    }

    private var classicStatusDetail: LocalizedStringKey {
        switch timerStore.state {
        case .idle, .running: "Countdown is running"
        case .paused: "Continue whenever you're ready"
        case .finished: "Your timer is complete"
        }
    }

    private var classicActiveBadge: some View {
        Text(activeStatus)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(timerTint)
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .background(Capsule().fill(timerTint.opacity(0.14)))
    }

    private var compactActiveBadge: some View {
        HStack(spacing: 5) {
            Image(systemName: timerStore.mode.systemImage)
                .font(.system(size: 10, weight: .bold))
            Text(activeStatus)
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(timerTint)
        .padding(.horizontal, 9)
        .frame(height: 26)
        .background {
            Capsule()
                .fill(timerTint.opacity(0.15))
                .overlay {
                    Capsule().strokeBorder(timerTint.opacity(0.42), lineWidth: 0.75)
                }
        }
    }

    private var hasGoal: Bool {
        !timerStore.goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var goalField: some View {
        let isEditing = titleFocused || isTitleHovering
        let prompt: Text = isCompact
            ? Text("Note…").foregroundStyle(.white.opacity(titleFocused ? 0.24 : 0.30))
            : Text("Focus").foregroundStyle(.white.opacity(titleFocused ? 0.36 : 0.92))
        let height: CGFloat = isCompact ? 26 : 24
        let horizontalPadding: CGFloat = isCompact ? 7 : (isEditing ? 6 : 0)
        return HStack(spacing: 4) {
            TextField("", text: goalBinding, prompt: prompt)
                .textFieldStyle(.plain)
                .font(.system(size: isCompact ? 11.5 : 13, weight: isCompact ? .medium : .semibold))
                .foregroundStyle(.white.opacity(isCompact ? 0.88 : 0.94))
                .focused($titleFocused)
                .onSubmit(leaveGoalField)
                .onKeyPress(.escape) {
                    leaveGoalField()
                    return .handled
                }

            if hasGoal && isEditing {
                Button {
                    timerStore.setGoal("")
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: isCompact ? 10 : 10.5))
                        .foregroundStyle(.white.opacity(0.42))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear"))
            } else if !isCompact && !titleFocused {
                Image(systemName: "pencil")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.white.opacity(isTitleHovering ? 0.56 : 0.22))
                    .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, horizontalPadding)
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .leading)
        .background {
            if isEditing {
                let editingOpacity = isCompact ? 0.075 : 0.08
                let hoverOpacity = isCompact ? 0.04 : 0.045
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.white.opacity(titleFocused ? editingOpacity : hoverOpacity))
                    .overlay {
                        if titleFocused {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(timerTint.opacity(isCompact ? 0.40 : 0.42), lineWidth: 0.75)
                        }
                    }
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                isTitleHovering = hovering
            }
        }
        .help(Text("Click to set focus title"))
        .animation(isCompact || reduceMotion ? nil : .easeOut(duration: 0.14), value: titleFocused)
    }

    private func leaveGoalField() {
        titleFocused = false
        resignTimerFieldEditor()
    }

    private var controlHeight: CGFloat { isCompact ? 28 : 34 }

    private var idleControls: some View {
        HStack(spacing: isCompact ? 6 : 8) {
            HStack(spacing: 0) {
                stepButton("minus") {
                    syncMinutes(max(IslandTimerMinutesParser.minimum, effectiveMinutes - 1))
                }

                if isCompact {
                    compactMinutesControl.frame(minWidth: 46)
                } else {
                    minuteEditor.padding(.horizontal, 2)
                }

                stepButton("plus") {
                    syncMinutes(min(IslandTimerMinutesParser.maximum, effectiveMinutes + 1))
                }
            }
            .padding(.horizontal, isCompact ? 2 : 3)
            .frame(height: controlHeight)
            .background {
                Capsule()
                    .fill(isCompact ? Color.white.opacity(0.052) : IslandVisualStyle.controlFill)
                    .overlay {
                        Capsule().strokeBorder(
                            minutesFocused ? timerTint.opacity(isCompact ? 0.58 : 0.55) : IslandVisualStyle.hairline,
                            lineWidth: 0.75
                        )
                    }
            }

            actionButton("Start", systemImage: "play.fill", isStart: true, action: startTimer)
        }
    }

    @ViewBuilder
    private var compactMinutesControl: some View {
        if minutesFocused {
            minuteEditor
        } else {
            countdown(fontSize: 13)
                .padding(.horizontal, 3)
                .contentShape(Rectangle())
                .onTapGesture(perform: focusMinutes)
                .help(Text("Minutes"))
        }
    }

    private var minuteEditor: some View {
        HStack(spacing: isCompact ? 1 : 2) {
            TextField(
                "",
                text: $minutesText,
                prompt: Text("\(customMinutes)").foregroundStyle(.white.opacity(0.38))
            )
            .textFieldStyle(.plain)
            .multilineTextAlignment(.center)
            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(IslandVisualStyle.primaryText)
            .focused($minutesFocused)
            .frame(width: isCompact ? 28 : 30)
            .accessibilityLabel(Text("Minutes"))
            .onChange(of: minutesText) { _, raw in updateMinutes(from: raw) }
            .onSubmit { startTimer() }
            .onKeyPress(.escape) {
                commitMinutesField()
                minutesFocused = false
                resignTimerFieldEditor()
                return .handled
            }

            if isCompact {
                Text("m").font(.system(size: 10, weight: .medium))
                    .foregroundStyle(IslandVisualStyle.tertiaryText)
            } else {
                Text("min").font(.system(size: 10, weight: .medium))
                    .foregroundStyle(IslandVisualStyle.tertiaryText)
                    .lineLimit(1)
                    .fixedSize()
                    .onTapGesture(perform: focusMinutes)
            }
        }
    }

    private func focusMinutes() {
        NSApp.currentEvent?.window?.makeKey()
        minutesFocused = true
    }

    private func updateMinutes(from raw: String) {
        let sanitized = IslandTimerMinutesParser.sanitize(raw)
        if sanitized != raw {
            minutesText = sanitized
            return
        }
        if let parsed = Int(sanitized), parsed > 0 {
            let clamped = min(IslandTimerMinutesParser.maximum, parsed)
            customMinutes = clamped
            timerStore.setConfiguredMinutes(clamped, for: timerStore.mode)
        }
    }

    private func countdown(fontSize: CGFloat, color: Color = IslandVisualStyle.primaryText) -> some View {
        Text(displayText)
            .font(.system(size: fontSize, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .contentTransition(.numericText())
            .foregroundStyle(color)
    }

    private var runningControls: some View {
        HStack(spacing: isCompact ? 7 : 8) {
            if isCompact {
                let isPaused: Bool = if case .paused = timerStore.state { true } else { false }
                countdown(fontSize: 15, color: isPaused ? .orange.opacity(0.95) : IslandVisualStyle.primaryText)
                    .padding(.trailing, 2)
            }

            switch timerStore.state {
            case .running:
                actionButton("Pause", systemImage: "pause.fill") { timerStore.pause() }
            case .paused:
                actionButton("Resume", systemImage: "play.fill") { timerStore.resume() }
            case .finished:
                actionButton("Done", systemImage: "checkmark") { timerStore.acknowledgeFinished() }
            case .idle:
                EmptyView()
            }

            Button(role: .destructive) { timerStore.reset() } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: isCompact ? 10.5 : 11.5, weight: .semibold))
                    .foregroundStyle(isCompact ? .white.opacity(0.68) : .red.opacity(0.90))
                    .frame(width: controlHeight, height: controlHeight)
                    .background {
                        Circle()
                            .fill(isCompact ? Color.white.opacity(0.055) : IslandVisualStyle.controlFill)
                            .overlay {
                                if isCompact {
                                    Circle().strokeBorder(IslandVisualStyle.hairline, lineWidth: 0.75)
                                }
                            }
                    }
            }
            .buttonStyle(IslandPressFeedbackStyle(reduceMotion: reduceMotion))
            .accessibilityLabel(Text("Reset"))
            .help(Text("Reset"))
        }
    }

    private func actionButton(
        _ title: LocalizedStringKey,
        systemImage: String,
        isStart: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            if isCompact {
                HStack(spacing: 4.5) {
                    Image(systemName: systemImage)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(timerTint)
                    Text(title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.95))
                }
                .padding(.horizontal, isStart ? 12 : 11)
                .frame(height: controlHeight)
                .background {
                    Capsule()
                        .fill(timerTint.opacity(0.20))
                        .overlay {
                            Capsule().strokeBorder(timerTint.opacity(0.62), lineWidth: 0.85)
                        }
                }
            } else {
                Label(title, systemImage: systemImage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isStart ? .black.opacity(0.88) : .white)
                    .padding(.horizontal, 16)
                    .frame(minWidth: isStart ? 96 : 104)
                    .frame(height: controlHeight)
                    .background {
                        Capsule()
                            .fill(isStart ? .white : timerTint)
                            .shadow(color: isStart ? timerTint.opacity(0.16) : .clear, radius: 4, y: 1)
                    }
            }
        }
        .buttonStyle(IslandPressFeedbackStyle(reduceMotion: reduceMotion))
    }

    private func stepButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: isCompact ? 9 : 9.5, weight: .bold))
                .foregroundStyle(IslandVisualStyle.secondaryText)
                .frame(width: isCompact ? 22 : 24, height: isCompact ? 26 : 32)
                .contentShape(Circle())
        }
        .buttonStyle(IslandPressFeedbackStyle(reduceMotion: reduceMotion))
    }

    private var effectiveMinutes: Int {
        IslandTimerMinutesParser.parsed(minutesText, fallback: customMinutes)
    }

    private func syncMinutes(_ minutes: Int, persist: Bool = true) {
        let clamped = min(IslandTimerMinutesParser.maximum,
                          max(IslandTimerMinutesParser.minimum, minutes))
        customMinutes = clamped
        minutesText = "\(clamped)"
        if persist {
            timerStore.setConfiguredMinutes(clamped, for: timerStore.mode)
        }
    }

    private func commitMinutesField() {
        syncMinutes(effectiveMinutes)
    }

    private func scheduleSelectAllMinutes(expectedText: String, retriesRemaining: Int = 1) {
        guard !expectedText.isEmpty else { return }
        RunLoop.main.perform(inModes: [.default]) {
            MainActor.assumeIsolated {
                guard minutesFocused, !titleFocused, minutesText == expectedText else { return }
                guard let editor = activeTimerFieldEditor() else {
                    if retriesRemaining > 0 {
                        scheduleSelectAllMinutes(
                            expectedText: expectedText,
                            retriesRemaining: retriesRemaining - 1
                        )
                    }
                    return
                }
                guard editor.string == expectedText,
                      editor.selectedRange().length == 0 else { return }
                editor.selectAll(nil)
            }
        }
    }

    private func startTimer() {
        let resolved = effectiveMinutes
        syncMinutes(resolved)
        titleFocused = false
        minutesFocused = false
        resignTimerFieldEditor()
        timerStore.start(minutes: Double(resolved))
    }

    private var displayText: String {
        timerStore.state == .idle
            ? String(format: "%02d:00", effectiveMinutes)
            : timerStore.formattedRemaining
    }

    private var timerTint: Color {
        switch timerStore.state {
        case .idle, .running, .paused: timerStore.mode.accentTint
        case .finished: .green
        }
    }

    private var goalBinding: Binding<String> {
        Binding(get: { timerStore.goal }, set: { timerStore.setGoal($0) })
    }
}
