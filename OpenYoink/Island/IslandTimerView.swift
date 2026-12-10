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
    var body: some View {
        IslandCompactTimerCard()
    }
}

/// Minimalist Timer card embedded in the unified Island dashboard:
/// inline editable focus title merged into the header, two-mode toggle
/// (Focus / Break), large countdown bar, and manual numeric minute input.
/// Supports both a compact vertical card and a full-width horizontal strip.
struct IslandCompactTimerCard: View {
    enum LayoutStyle: Sendable, Equatable {
        case vertical
        case horizontal
    }

    var layout: LayoutStyle = .vertical

    @Environment(IslandTimerStore.self) private var timerStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var customMinutes = 25
    @State private var minutesText = "25"
    @State private var isTitleHovering = false
    @FocusState private var titleFocused: Bool
    @FocusState private var minutesFocused: Bool

    var body: some View {
        Group {
            switch layout {
            case .vertical:
                verticalBody
            case .horizontal:
                horizontalBody
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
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
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onAppear {
            syncMinutes(timerStore.configuredMinutes(for: timerStore.mode), persist: false)
        }
        .onChange(of: timerStore.mode) { _, mode in
            syncMinutes(timerStore.configuredMinutes(for: mode), persist: false)
            if mode != .focus && titleFocused {
                titleFocused = false
                resignTimerFieldEditor()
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

    private var verticalBody: some View {
        VStack(spacing: 0) {
            header

            if timerStore.state == .idle {
                modeSelector(isHorizontal: false)
                    .padding(.top, 12)

                countdownDisplay(fontSize: 42, trackHeight: 3.5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)

                setupRow(isHorizontal: false)
            } else {
                VStack(spacing: 10) {
                    activeStatusBadge
                    countdownDisplay(fontSize: 44, trackHeight: 4)
                    Text(statusDetail)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(IslandVisualStyle.tertiaryText)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)

                runningControls(isHorizontal: false)
            }
        }
        .padding(14)
    }

    private var horizontalBody: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                header
                if timerStore.state == .idle {
                    modeSelector(isHorizontal: true)
                        .fixedSize(horizontal: true, vertical: false)
                } else {
                    activeStatusBadge
                        .fixedSize(horizontal: true, vertical: false)
                    Text(statusDetail)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(IslandVisualStyle.tertiaryText)
                        .lineLimit(1)
                }
            }
            .frame(height: 26)

            HStack(spacing: 14) {
                Text(displayText)
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(IslandVisualStyle.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                Spacer(minLength: 8)

                if timerStore.state == .idle {
                    setupRow(isHorizontal: true)
                } else {
                    runningControls(isHorizontal: true)
                }
            }
            .frame(maxHeight: .infinity, alignment: .center)

            IslandProgressTrack(
                progress: timerStore.state == .idle ? 1 : timerStore.remainingFraction,
                tint: timerTint.opacity(0.88)
            )
            .frame(height: 4)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: timerStore.mode.systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(timerTint)

            if timerStore.mode == .focus {
                focusTitleField
            } else {
                Text("Break")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                Spacer(minLength: 4)
            }
        }
        .frame(height: 24)
    }

    private var focusTitleField: some View {
        let hasGoal = !timerStore.goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(spacing: 4) {
            TextField(
                "",
                text: goalBinding,
                prompt: Text("Focus")
                    .foregroundStyle(.white.opacity(titleFocused ? 0.36 : 0.92))
            )
            .textFieldStyle(.plain)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white.opacity(0.94))
            .focused($titleFocused)
            .onSubmit {
                titleFocused = false
                resignTimerFieldEditor()
            }
            .onKeyPress(.escape) {
                titleFocused = false
                resignTimerFieldEditor()
                return .handled
            }

            if hasGoal && (isTitleHovering || titleFocused) {
                Button {
                    timerStore.setGoal("")
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.42))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear"))
            } else if !titleFocused {
                Image(systemName: "pencil")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.white.opacity(isTitleHovering ? 0.56 : 0.22))
                    .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, titleFocused || isTitleHovering ? 6 : 0)
        .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24, alignment: .leading)
        .background {
            if titleFocused || isTitleHovering {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.white.opacity(titleFocused ? 0.08 : 0.045))
                    .overlay {
                        if titleFocused {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(timerTint.opacity(0.42), lineWidth: 0.75)
                        }
                    }
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            if reduceMotion {
                isTitleHovering = hovering
            } else {
                withAnimation(.easeOut(duration: 0.14)) { isTitleHovering = hovering }
            }
        }
        .help(Text("Click to set focus title"))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: titleFocused)
    }

    private func modeSelector(isHorizontal: Bool) -> some View {
        HStack(spacing: isHorizontal ? 6 : 8) {
            ForEach(IslandTimerStore.Mode.allCases, id: \.self) { mode in
                let isSelected = timerStore.mode == mode
                let tint = mode.accentTint
                Button {
                    timerStore.selectMode(mode)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: mode.systemImage)
                            .font(.system(size: 9.5, weight: .bold))
                        Text(mode.title)
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isSelected ? Color.white : IslandVisualStyle.secondaryText)
                    .padding(.horizontal, isHorizontal ? 10 : 0)
                    .frame(maxWidth: isHorizontal ? nil : .infinity)
                    .frame(height: isHorizontal ? 26 : 30)
                    .background {
                        Capsule()
                            .fill(isSelected ? tint.opacity(0.24) : IslandVisualStyle.controlFill)
                            .overlay {
                                Capsule().strokeBorder(
                                    isSelected ? tint.opacity(0.62) : IslandVisualStyle.hairline,
                                    lineWidth: 0.75
                                )
                            }
                    }
                }
                .buttonStyle(IslandPressFeedbackStyle(reduceMotion: reduceMotion))
                .modifier(IslandSelectedAccessibilityModifier(selected: isSelected))
            }
        }
    }

    private func countdownDisplay(fontSize: CGFloat, trackHeight: CGFloat) -> some View {
        VStack(spacing: 10) {
            Text(displayText)
                .font(.system(size: fontSize, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
                .foregroundStyle(IslandVisualStyle.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity)
            IslandProgressTrack(
                progress: timerStore.state == .idle ? 1 : timerStore.remainingFraction,
                tint: timerTint.opacity(0.88)
            )
            .frame(height: trackHeight)
            .padding(.horizontal, 2)
        }
    }

    private func setupRow(isHorizontal: Bool) -> some View {
        let controlHeight: CGFloat = isHorizontal ? 34 : 36
        return HStack(spacing: 8) {
            HStack(spacing: 0) {
                stepButton("minus") {
                    syncMinutes(max(IslandTimerMinutesParser.minimum, effectiveMinutes - 1))
                }

                HStack(spacing: 2) {
                    TextField(
                        "",
                        text: $minutesText,
                        prompt: Text("\(customMinutes)")
                            .foregroundStyle(.white.opacity(0.38))
                    )
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.center)
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(IslandVisualStyle.primaryText)
                    .focused($minutesFocused)
                    .frame(width: 30)
                    .accessibilityLabel(Text("Minutes"))
                    .onChange(of: minutesText) { _, raw in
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
                    .onSubmit { startTimer() }
                    .onKeyPress(.escape) {
                        commitMinutesField()
                        minutesFocused = false
                        resignTimerFieldEditor()
                        return .handled
                    }

                    Text("min")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(IslandVisualStyle.tertiaryText)
                        .lineLimit(1)
                        .fixedSize()
                        .onTapGesture {
                            NSApp.currentEvent?.window?.makeKey()
                            minutesFocused = true
                        }
                }
                .padding(.horizontal, 2)

                stepButton("plus") {
                    syncMinutes(min(IslandTimerMinutesParser.maximum, effectiveMinutes + 1))
                }
            }
            .padding(.horizontal, 3)
            .frame(height: controlHeight)
            .background {
                Capsule()
                    .fill(IslandVisualStyle.controlFill)
                    .overlay {
                        Capsule().strokeBorder(
                            minutesFocused ? timerTint.opacity(0.55) : IslandVisualStyle.hairline,
                            lineWidth: 0.75
                        )
                    }
            }

            Button(action: startTimer) {
                Label("Start", systemImage: "play.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.black.opacity(0.88))
                    .padding(.horizontal, isHorizontal ? 16 : 0)
                    .frame(minWidth: isHorizontal ? 96 : nil,
                           maxWidth: isHorizontal ? nil : .infinity)
                    .frame(height: controlHeight)
                    .background(Capsule().fill(Color.white))
                    .shadow(color: timerTint.opacity(0.16), radius: 4, y: 1)
            }
            .buttonStyle(IslandPressFeedbackStyle(reduceMotion: reduceMotion))
        }
    }

    private var activeStatusBadge: some View {
        let title: String = switch timerStore.state {
        case .idle, .running: timerStore.mode.title
        case .paused: String(localized: "Paused")
        case .finished: String(localized: "Time's up")
        }
        return Text(title)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(timerTint)
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .background(Capsule().fill(timerTint.opacity(0.14)))
    }

    private func runningControls(isHorizontal: Bool) -> some View {
        let controlHeight: CGFloat = isHorizontal ? 34 : 36
        return HStack(spacing: 8) {
            Group {
                switch timerStore.state {
                case .running:
                    primaryButton("Pause", systemImage: "pause.fill", isHorizontal: isHorizontal) {
                        timerStore.pause()
                    }
                case .paused:
                    primaryButton("Resume", systemImage: "play.fill", isHorizontal: isHorizontal) {
                        timerStore.resume()
                    }
                case .finished:
                    primaryButton("Done", systemImage: "checkmark", isHorizontal: isHorizontal) {
                        timerStore.acknowledgeFinished()
                    }
                case .idle:
                    EmptyView()
                }
            }
            Button(role: .destructive) { timerStore.reset() } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.red.opacity(0.9))
                    .frame(width: controlHeight, height: controlHeight)
                    .background(Circle().fill(IslandVisualStyle.controlFill))
            }
            .buttonStyle(IslandPressFeedbackStyle(reduceMotion: reduceMotion))
            .accessibilityLabel(Text("Reset"))
            .help(Text("Reset"))
        }
    }

    private func primaryButton(
        _ title: LocalizedStringKey,
        systemImage: String,
        isHorizontal: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, isHorizontal ? 16 : 0)
                .frame(minWidth: isHorizontal ? 104 : nil,
                       maxWidth: isHorizontal ? nil : .infinity)
                .frame(height: isHorizontal ? 34 : 36)
                .background(Capsule().fill(timerTint))
        }
        .buttonStyle(IslandPressFeedbackStyle(reduceMotion: reduceMotion))
    }

    private func stepButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(IslandVisualStyle.secondaryText)
                .frame(width: 24, height: 32)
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

    private var statusDetail: String {
        switch timerStore.state {
        case .idle: return String(localized: "Ready to flow")
        case .running: return String(localized: "Countdown is running")
        case .paused: return String(localized: "Continue whenever you're ready")
        case .finished: return String(localized: "Your timer is complete")
        }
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
