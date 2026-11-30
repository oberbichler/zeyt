import AppKit
import SwiftUI

/// Keys a field reports to its owner before handling them itself.
/// `newLineBelow`: Shift+Enter. `stepUp`/`stepDown`: ⌥↑/⌥↓.
enum FieldCommand { case up, down, enter, newLineBelow, escape, tab, backtab, leftAtStart, rightAtEnd, deleteAtStart, stepUp, stepDown }

/// A request to focus a field; a new `id` triggers it once.
struct FocusRequest: Equatable {
    /// `time`: the time at the start of an entry line selected; `at`: the caret at that offset (clamped).
    enum Caret: Equatable { case start, end, all, time, at(Int) }
    var id: Int
    var caret: Caret = .end
}

/// Draws text like the field editor does: the editor sits in a transparent layer without font smoothing,
/// so a smoothed cell looked bolder and darker than the same text while editing ("label" jumped on focus).
final class FieldCell: NSTextFieldCell {
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        guard let ctx = NSGraphicsContext.current?.cgContext else {
            return super.drawInterior(withFrame: cellFrame, in: controlView)
        }
        ctx.saveGState()
        ctx.setShouldSmoothFonts(false)
        super.drawInterior(withFrame: cellFrame, in: controlView)
        ctx.restoreGState()
    }
}

class FocusTextField: NSTextField {
    var onFocus: (() -> Void)?
    var onBlur: (() -> Void)?

    override class var cellClass: AnyClass? {
        get { FieldCell.self }
        set {}
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocus?() }
        return ok
    }

    static func setEditorPlaceholder(of field: NSTextField, _ placeholder: NSAttributedString?) {
        let selector = NSSelectorFromString("setPlaceholderAttributedString:")
        guard let placeholder, let editor = field.currentEditor() as? NSTextView, editor.responds(to: selector) else { return }
        editor.perform(selector, with: placeholder)
        editor.needsDisplay = true
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        onBlur?()
    }
}

/// Borderless NSTextField with key handling (↑ ↓ Enter Esc Tab → Backspace) and focus callbacks.
struct KeyTextField: NSViewRepresentable {
    @Binding var text: String
    var placeholder = ""
    var font: NSFont = .systemFont(ofSize: 13)
    var placeholderFont: NSFont?
    var textColor: NSColor = .labelColor
    var placeholderColor: NSColor = .placeholderTextColor
    var alignment: NSTextAlignment = .left
    /// Where a text that doesn't fit is cut while the field is not being edited.
    var truncation: NSLineBreakMode = .byTruncatingTail
    /// Shown instead of `text` while the field is not being edited.
    var idleText: String?
    var focus: FocusRequest?
    var onFocusChange: (Bool) -> Void = { _ in }
    var onCommand: (FieldCommand) -> Bool = { _ in false }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// Always exactly the offered width: the text's own width would make SwiftUI move the field
    /// while typing past its end. The height stays the field's own (one line), so that the frame
    /// around it centres the text on the row's baseline.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: FocusTextField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? nsView.intrinsicContentSize.width, height: nsView.intrinsicContentSize.height)
    }

    func makeNSView(context: Context) -> FocusTextField {
        let f = FocusTextField()
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.cell?.isScrollable = true
        f.cell?.wraps = false
        f.lineBreakMode = .byTruncatingTail
        f.delegate = context.coordinator
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let c = context.coordinator
        f.onFocus = { [weak c, weak f] in
            guard let c, let f else { return }
            if c.parent.idleText != nil { f.stringValue = c.parent.text }
            c.parent.onFocusChange(true)
        }
        f.onBlur = { [weak c, weak f] in
            guard let c, let f else { return }
            c.parent.onFocusChange(false)
            f.stringValue = c.parent.idleText ?? c.parent.text
        }
        return f
    }

    func updateNSView(_ f: FocusTextField, context: Context) {
        let c = context.coordinator
        c.parent = self
        f.font = font
        f.textColor = textColor
        f.alignment = alignment
        f.lineBreakMode = truncation
        let ph = NSAttributedString(string: placeholder, attributes: [.font: placeholderFont ?? font, .foregroundColor: placeholderColor])
        if f.placeholderAttributedString != ph {
            f.placeholderAttributedString = ph
            // The field editor keeps the placeholder it started with; hand it the new one.
            FocusTextField.setEditorPlaceholder(of: f, ph)
        }
        let editing = f.currentEditor() != nil
        let shown = editing ? text : (idleText ?? text)
        // While typing, the stored value may be trimmed ("Daily " → "Daily"); keep what is typed.
        let trimmedOnly = editing && f.stringValue.trimmingCharacters(in: .whitespaces) == shown
        if f.stringValue != shown, !trimmedOnly { f.stringValue = shown }

        if let focus, focus.id != c.lastFocus {
            c.lastFocus = focus.id
            DispatchQueue.main.async {
                guard let window = f.window else { return }
                window.makeFirstResponder(f)
                guard let editor = f.currentEditor() else { return }
                let length = (f.stringValue as NSString).length
                switch focus.caret {
                case .start: editor.selectedRange = NSRange(location: 0, length: 0)
                case .end, .time: editor.selectedRange = NSRange(location: length, length: 0)
                case .all: editor.selectAll(nil)
                case .at(let i): editor.selectedRange = NSRange(location: min(max(0, i), length), length: 0)
                }
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: KeyTextField
        var lastFocus = 0

        init(_ parent: KeyTextField) { self.parent = parent }

        func controlTextDidChange(_ note: Notification) {
            guard let f = note.object as? NSTextField else { return }
            parent.text = f.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            let range = textView.selectedRange()
            let length = (textView.string as NSString).length
            switch selector {
            case #selector(NSResponder.moveUp(_:)): return parent.onCommand(.up)
            case #selector(NSResponder.moveDown(_:)): return parent.onCommand(.down)
            case #selector(NSResponder.insertNewline(_:)):
                let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
                return parent.onCommand(shift ? .newLineBelow : .enter)
            case #selector(NSResponder.cancelOperation(_:)): return parent.onCommand(.escape)
            case #selector(NSResponder.insertTab(_:)): return parent.onCommand(.tab)
            case #selector(NSResponder.moveLeft(_:)):
                return range.length == 0 && range.location == 0 ? parent.onCommand(.leftAtStart) : false
            case #selector(NSResponder.moveRight(_:)):
                return range.length == 0 && range.location == length ? parent.onCommand(.rightAtEnd) : false
            case #selector(NSResponder.deleteBackward(_:)):
                return range.location == 0 && range.length == 0 ? parent.onCommand(.deleteAtStart) : false
            default: return false
            }
        }
    }
}

enum Look {
    static let semibold13 = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let regular13 = NSFont.systemFont(ofSize: 13)
    static let timeFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)

    static func width(_ text: String, _ font: NSFont) -> CGFloat {
        ceil(exactWidth(text, font))
    }

    static func exactWidth(_ text: String, _ font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    /// Label colors (system colors, so they follow dark mode).
    static let palette: [Color] = [
        Color(nsColor: .systemBlue), Color(nsColor: .systemPurple), Color(nsColor: .systemOrange),
        Color(nsColor: .systemTeal), Color(nsColor: .systemPink), Color(nsColor: .systemGray),
    ]
    /// Opaque panel background (#F4F4F4 like the template; dark grey in dark mode).
    static let panelNS = NSColor(name: "panel") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.165, alpha: 1) : NSColor(white: 0.957, alpha: 1)
    }
    static let panel = Color(nsColor: panelNS)

    /// Color per label: by position in the label stats (as in the popover), absences by kind.
    static func labelColors(_ stats: [Rules.LabelStat]) -> [String: Color] {
        var colors: [String: Color] = [:]
        for (i, s) in stats.enumerated() { colors[s.label] = palette[i % Rules.paletteSize] }
        return colors
    }

    static func labelColor(_ label: String, _ colors: [String: Color]) -> Color {
        let kind = LabelKind.of(label)
        if kind.isAbsence { return kind.color }
        return label.isEmpty ? Color.primary.opacity(0.18) : colors[label] ?? palette[5]
    }
    static let warning = Color(nsColor: .systemOrange)
    static let warningText = Color(red: 0.79, green: 0.20, blue: 0.0)
}

/// How an entry line looks: the time semibold, the text from `textX` on (its column), "#" grey, the label
/// semibold, everything else grey; a time that isn't one in orange.
enum LineStyle {
    /// Borderless text fields draw their text this far in.
    static let inset: CGFloat = 2

    static func attributed(_ line: String, textX: CGFloat, truncate: Bool = false) -> NSAttributedString {
        let p = EntryLine(line)
        let s = NSMutableAttributedString(string: line, attributes: [.font: Look.regular13, .foregroundColor: NSColor.secondaryLabelColor])
        let timeLength = (p.timeText as NSString).length
        if timeLength > 0 {
            s.addAttributes([.font: Look.timeFont, .foregroundColor: p.time == nil ? NSColor.systemOrange : NSColor.labelColor],
                            range: NSRange(location: 0, length: timeLength))
        }
        if p.missingLabel {
            s.addAttribute(.foregroundColor, value: NSColor.systemOrange, range: NSRange(location: p.textStart, length: s.length - p.textStart))
        } else if let tag = p.tagRange, !p.isStop {
            s.addAttributes([.font: Look.semibold13], range: tag)
            s.addAttributes([.foregroundColor: NSColor.labelColor], range: NSRange(location: tag.location + 1, length: tag.length - 1))
        }
        // The gap after the time widens to the text's column: the last space before the text is drawn with a font
        // stretched to that width, so the caret sits right after the time and right before the text (kerning
        // draws the caret in the middle of the gap). Without text, kerning on the time's last digit: a space at
        // the end of the line gets no width of its own, which left the caret of an empty input after the time.
        if timeLength > 0, p.textStart > timeLength {
            let before = s.attributedSubstring(from: NSRange(location: 0, length: p.textStart)).size().width
            let gap = max(0, textX - before)
            let at = p.textStart - 1
            let space = s.attributedSubstring(from: NSRange(location: at, length: 1)).size().width
            if p.textStart < s.length, space > 0,
               let wide = NSFont(descriptor: Look.regular13.fontDescriptor,
                                 textTransform: AffineTransform(scaleByX: (space + gap) / space, byY: 1)) {
                s.addAttribute(.font, value: wide, range: NSRange(location: at, length: 1))
            } else {
                s.addAttribute(.kern, value: gap, range: NSRange(location: timeLength - 1, length: 1))
            }
        }
        if truncate {
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingTail
            s.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: s.length))
        }
        return s
    }

    /// Where the text up to `offset` ends, from the field's leading edge.
    static func x(_ line: String, textX: CGFloat, upTo offset: Int) -> CGFloat {
        let a = attributed(line, textX: textX)
        return inset + a.attributedSubstring(from: NSRange(location: 0, length: min(offset, a.length))).size().width
    }
}

/// Text field of an entry line.
final class LineTextField: FocusTextField {
    /// Replaces the whole text as one undoable edit; the caret goes to `caret`, or stays where it was.
    func replaceAll(_ tv: NSTextView, with line: String, caret: Int?) {
        let keep = tv.selectedRange()
        let full = NSRange(location: 0, length: (tv.string as NSString).length)
        if tv.shouldChangeText(in: full, replacementString: line) {
            tv.replaceCharacters(in: full, with: line)
            tv.didChangeText()
        }
        let length = (line as NSString).length
        tv.setSelectedRange(caret.map { NSRange(location: min($0, length), length: 0) }
            ?? NSRange(location: min(keep.location, length), length: min(keep.length, max(0, length - keep.location))))
    }
}

/// The one edit that turned `old` into `new`: the replaced range of `old` and what took its place.
func singleEdit(from old: String, to new: String) -> (range: NSRange, string: String) {
    let a = old as NSString, b = new as NSString
    var prefix = 0
    while prefix < a.length, prefix < b.length, a.character(at: prefix) == b.character(at: prefix) { prefix += 1 }
    var suffix = 0
    while suffix < a.length - prefix, suffix < b.length - prefix,
          a.character(at: a.length - 1 - suffix) == b.character(at: b.length - 1 - suffix) { suffix += 1 }
    return (NSRange(location: prefix, length: a.length - prefix - suffix),
            b.substring(with: NSRange(location: prefix, length: b.length - prefix - suffix)))
}

/// One entry as one line of text, "09:00 #label comment": ⌘A, copy, paste, undo and selecting work across
/// the whole line. The parts are styled as typed (`LineStyle`). ↑/↓, Enter, Esc, Tab and ⌥↑/⌥↓ go to
/// `onCommand` first, with the caret.
struct LineField: NSViewRepresentable {
    let text: String
    /// Where the text after the time starts (its column), from the start of the time.
    var textX: CGFloat
    var focus: FocusRequest?
    var onChange: (String, Int) -> Void = { _, _ in }
    var onCaret: (Int) -> Void = { _ in }
    var onEdit: (String, NSRange, String) -> (line: String, caret: Int)? = { _, _, _ in nil }
    var onCommand: (FieldCommand, Int) -> Bool = { _, _ in false }
    var onFocusChange: (Bool) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LineTextField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? nsView.intrinsicContentSize.width, height: nsView.intrinsicContentSize.height)
    }

    func makeNSView(context: Context) -> LineTextField {
        let f = LineTextField()
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.font = Look.regular13
        f.cell?.isScrollable = true
        f.cell?.wraps = false
        f.cell?.usesSingleLineMode = true
        f.lineBreakMode = .byTruncatingTail
        f.delegate = context.coordinator
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let c = context.coordinator
        f.onFocus = { [weak c, weak f] in
            guard let c, let f else { return }
            // The editor exists once the field has become first responder.
            DispatchQueue.main.async {
                guard let editor = f.currentEditor() as? NSTextView else { return }
                c.last = editor.string
                c.restyle(editor)
                c.observe(editor)
            }
            c.parent.onFocusChange(true)
        }
        f.onBlur = { [weak c, weak f] in
            guard let c, let f else { return }
            c.stopObserving()
            c.parent.onFocusChange(false)
            f.attributedStringValue = LineStyle.attributed(c.parent.text, textX: c.parent.textX, truncate: true)
        }
        f.attributedStringValue = LineStyle.attributed(text, textX: textX, truncate: true)
        return f
    }

    func updateNSView(_ f: LineTextField, context: Context) {
        let c = context.coordinator
        c.parent = self
        if let editor = f.currentEditor() as? NSTextView {
            if editor.string != text {
                c.applying = true
                f.replaceAll(editor, with: text, caret: nil)
                c.applying = false
            }
        } else {
            let styled = LineStyle.attributed(text, textX: textX, truncate: true)
            if f.attributedStringValue != styled { f.attributedStringValue = styled }
        }
        if let focus, focus.id != c.lastFocus {
            c.lastFocus = focus.id
            DispatchQueue.main.async {
                guard let window = f.window else { return }
                if f.currentEditor() == nil { window.makeFirstResponder(f) }
                guard let editor = f.currentEditor() as? NSTextView else { return }
                let length = (editor.string as NSString).length
                switch focus.caret {
                case .start: editor.setSelectedRange(NSRange(location: 0, length: 0))
                case .end: editor.setSelectedRange(NSRange(location: length, length: 0))
                case .all: editor.selectAll(nil)
                case .time:
                    editor.setSelectedRange(NSRange(location: 0, length: (EntryLine(editor.string).timeText as NSString).length))
                case .at(let i): editor.setSelectedRange(NSRange(location: min(max(0, i), length), length: 0))
                }
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: LineField
        var lastFocus = 0
        /// The text before the latest change, to see what was typed.
        var last = ""
        /// Set while the text is replaced from outside or by a rewrite: no rewriting of that.
        var applying = false
        private var observer: NSObjectProtocol?

        init(_ parent: LineField) { self.parent = parent }

        func restyle(_ editor: NSTextView) {
            guard let storage = editor.textStorage else { return }
            let styled = LineStyle.attributed(editor.string, textX: parent.textX)
            storage.beginEditing()
            styled.enumerateAttributes(in: NSRange(location: 0, length: styled.length)) { attrs, range, _ in
                storage.setAttributes(attrs, range: range)
            }
            storage.endEditing()
            editor.typingAttributes = [.font: Look.regular13, .foregroundColor: NSColor.secondaryLabelColor]
        }

        func observe(_ editor: NSTextView) {
            stopObserving()
            observer = NotificationCenter.default.addObserver(forName: NSTextView.didChangeSelectionNotification,
                                                              object: editor, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.parent.onCaret(editor.selectedRange().location)
                }
            }
        }

        func stopObserving() {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
        }

        func controlTextDidChange(_ note: Notification) {
            guard let f = note.object as? LineTextField, let editor = f.currentEditor() as? NSTextView else { return }
            // What was typed may be rewritten ("#" before a first letter, a suggestion taken on Space).
            if !applying {
                let edit = singleEdit(from: last, to: editor.string)
                if let r = parent.onEdit(last, edit.range, edit.string) {
                    applying = true
                    f.replaceAll(editor, with: r.line, caret: r.caret)
                    applying = false
                }
            }
            last = editor.string
            restyle(editor)
            parent.onChange(editor.string, editor.selectedRange().location)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            let caret = textView.selectedRange().location
            let event = NSApp.currentEvent
            // ⌥↑/⌥↓ arrive as paragraph moves; they change the time.
            if let event, event.type == .keyDown, event.modifierFlags.contains(.option), [125, 126].contains(event.keyCode) {
                return parent.onCommand(event.keyCode == 126 ? .stepUp : .stepDown, caret)
            }
            switch selector {
            case #selector(NSResponder.moveUp(_:)): return parent.onCommand(.up, caret)
            case #selector(NSResponder.moveDown(_:)): return parent.onCommand(.down, caret)
            case #selector(NSResponder.insertNewline(_:)):
                let shift = event?.modifierFlags.contains(.shift) == true
                return parent.onCommand(shift ? .newLineBelow : .enter, caret)
            case #selector(NSResponder.cancelOperation(_:)): return parent.onCommand(.escape, caret)
            case #selector(NSResponder.insertTab(_:)): return parent.onCommand(.tab, caret)
            case #selector(NSResponder.insertBacktab(_:)): return parent.onCommand(.backtab, caret)
            case #selector(NSResponder.moveRight(_:)):
                let r = textView.selectedRange()
                return r.length == 0 && r.location == (textView.string as NSString).length ? parent.onCommand(.rightAtEnd, caret) : false
            default: return false
            }
        }
    }
}

/// An entry line with its chrome: a row cell (border on hover, ring while editing) or bare in the input bar,
/// which frames it itself. A marker sits at a fixed place (a row's dot, the input's divider) and grey hint text
/// follows the line (the rest of a suggested label, or what an empty line means). Both step aside while a long
/// line is edited and scrolls.
struct EntryLineView<Marker: View>: View {
    enum Style { case row, input }

    let line: String
    /// Where the text after the time starts, from the start of the time.
    let textX: CGFloat
    let style: Style
    var hint: LineHint?
    @ViewBuilder var marker: () -> Marker
    /// Centre of the marker, from the leading edge.
    var markerX: CGFloat
    var focus: FocusRequest?
    var onChange: (String, Int) -> Void
    var onCaret: (Int) -> Void
    var onEdit: (String, NSRange, String) -> (line: String, caret: Int)?
    var onCommand: (FieldCommand, Int) -> Bool
    var onFocusChange: (Bool) -> Void

    @State private var focused = false
    @State private var hovering = false

    /// The field starts this far in, so that the time lines up with the time column of the rows.
    private var lead: CGFloat { style == .row ? RowMetrics.fieldInset : 0 }

    var body: some View {
        LineField(text: line, textX: textX, focus: focus, onChange: onChange, onCaret: onCaret, onEdit: onEdit,
                  onCommand: onCommand, onFocusChange: { focused = $0; onFocusChange($0) })
            .frame(height: 20)
            .padding(.leading, lead)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: style == .row ? 24 : 28)
            .overlay { GeometryReader { geo in decorations(width: geo.size.width, height: geo.size.height) } }
            .background(background)
            .overlay(border)
            .onHover { hovering = $0 }
    }

    @ViewBuilder private func decorations(width: CGFloat, height: CGFloat) -> some View {
        let end = lead + LineStyle.x(line, textX: textX, upTo: (line as NSString).length)
        if !focused || end + 4 <= width {
            // A long broken time ("15:mmentar") runs over the marker's place. Measured up to its last character:
            // that one carries the gap to the text column.
            let timeLength = (EntryLine(line).timeText as NSString).length
            let timeEnd = lead + LineStyle.x(line, textX: textX, upTo: max(0, timeLength - 1))
            ZStack(alignment: .topLeading) {
                if timeEnd < markerX - 16 { marker().position(x: markerX, y: height / 2) }
                if let hint {
                    // A "#" as in a typed label, the rest lighter.
                    let hash = hint.text.hasPrefix("#")
                    (Text(hash ? "#" : "").foregroundStyle(.secondary)
                        + Text(hash ? String(hint.text.dropFirst()) : hint.text)
                            .foregroundStyle(Color(nsColor: .tertiaryLabelColor)))
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .frame(height: height)
                        // Text draws its first glyph a little further in than the field does.
                        // Never left of the text column: "12:00" without the space after it has no gap yet.
                        .offset(x: lead + max(LineStyle.x(line, textX: textX, upTo: hint.offset), LineStyle.inset + textX) - 1.5)
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .clipped()
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder private var background: some View {
        let r = RoundedRectangle(cornerRadius: 5)
        switch style {
        case .input: Color.clear
        case .row: r.fill(focused || hovering ? Color(nsColor: .controlBackgroundColor) : .clear)
        }
    }

    @ViewBuilder private var border: some View {
        let r = RoundedRectangle(cornerRadius: 5)
        if style == .input {
            EmptyView()
        } else if focused {
            r.strokeBorder(Color.accentColor, lineWidth: 1)
                .background(r.stroke(Color.accentColor.opacity(0.35), lineWidth: 3))
        } else if hovering {
            r.strokeBorder(Color.primary.opacity(0.16), lineWidth: 1)
        }
    }
}

/// Grey text after an entry line.
struct LineHint: Equatable {
    let text: String
    /// Where in the line it follows (UTF-16).
    let offset: Int
}

/// Places in the input bar (from its leading edge inside the capsule): the line, its divider, its text column.
enum InputMetrics {
    static let leading: CGFloat = 13.5
    static let dividerX: CGFloat = 49
    static let textX: CGFloat = 55.5
}

/// The frame of a text field plus room for the caret (about 2 pt wide) at either end.
struct FieldClip: Shape {
    func path(in rect: CGRect) -> Path {
        Path(rect.insetBy(dx: -1.5, dy: -4))
    }
}

/// Floating list of suggestions ("Zuletzt verwendet" / "Passende Labels").
struct SuggestionList: View {
    struct Item: Identifiable {
        let id: String
        let title: String
        let meta: String
        var color: Color?
        var isNew = false
        /// SF Symbol instead of the color square (absences).
        var icon: String?
    }

    let heading: String
    let items: [Item]
    let selected: Int
    var onPick: (Int) -> Void
    var footer: (title: String, action: () -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack {
                Text(heading)
                Spacer()
                Text(L("↑↓ · Enter"))
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .padding(.bottom, 2)
            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                Button { onPick(i) } label: {
                    HStack(spacing: 8) {
                        if let icon = item.icon {
                            Image(systemName: icon).font(.system(size: 10)).foregroundStyle(item.color ?? .secondary)
                                .frame(width: 8, height: 8)
                        } else {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(item.color ?? .clear)
                                .overlay(item.isNew ? RoundedRectangle(cornerRadius: 2)
                                    .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [2]))
                                    .foregroundStyle(.tertiary) : nil)
                                .frame(width: 8, height: 8)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                                .truncationMode(.middle)
                            Text(item.meta).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 40)
                    .contentShape(Rectangle())
                    .background(RoundedRectangle(cornerRadius: 5)
                        .fill(i == selected ? Color.accentColor.opacity(0.14) : .clear))
                }
                .buttonStyle(.plain)
            }
            if let footer {
                Divider().padding(.top, 2)
                Button(action: footer.action) {
                    Label(footer.title, systemImage: "tag")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.12)))
        .shadow(color: .black.opacity(0.22), radius: 18, y: 10)
    }
}

/// Where the active autocomplete field is, so the list can float above everything.
struct AnchorKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>?
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}
