import AppKit
import SwiftUI

/// Only presentation data crosses the boundary into the panel.
struct DisplayRow: Identifiable {
    let id: String
    var title: String
    var detail: String = ""
    var symbol: String = "arrow.up.right"
    var application: URL? = nil
    var verb: String = "Open"
    var glyph: String? = nil
    var thumbnail: NSImage? = nil
}

enum DraftPart: String, CaseIterable {
    case app = "App", recipient = "To", body = "Message"
}

struct DraftBar {
    var app: String
    var recipient: String
    var active: DraftPart?
    var appURL: URL?
    func label(_ part:DraftPart) -> String {
        switch part {
        case .app: return app.isEmpty ? "Choose app" : app
        case .recipient: return recipient.isEmpty ? "Choose recipient" : (recipient.hasPrefix("@") || recipient.hasPrefix("#") ? recipient : String(recipient.prefix(1)).uppercased() + recipient.dropFirst())
        case .body: return "Message"
        }
    }
    var placeholder: String? {
        switch active {
        case .app: return "Choose an app"
        case .recipient: return "Name, @handle or #channel"
        case .body: return "Write a message"
        case nil: return nil
        }
    }
}

struct PanelState {
    static let pageSize = 6
    var rows = [DisplayRow]()
    var selected = 0
    var status = ""
    var busy = false
    var reviewing = false
    var allowJev = true
    var canComplete = false
    var footer: String = ""
    var canGoBack = false
    var draftBar: DraftBar?
    var previewText: String?
}

/// One grid for the bar and the list: the lens sits over the row icons and the
/// typed text starts on the same edge as every row title.
private enum Metrics {
    static let width: CGFloat = 680
    static let bar: CGFloat = 64
    static let radius: CGFloat = 26
    static let inset: CGFloat = 8
    static let rowPadding: CGFloat = 12
    static let icon: CGFloat = 32
    /// App icons carry their own margin, so they are drawn larger than the column to match the symbol tiles.
    static let appIcon: CGFloat = 38
    static let tile: CGFloat = 30
    static let gap: CGFloat = 12
    static let iconX = inset + rowPadding
    static let textX = iconX + icon + gap
    static let row: CGFloat = 52
    static let reviewRow: CGFloat = 66
    static let rowSpacing: CGFloat = 2
    static let listTop: CGFloat = 7
    static let listBottom: CGFloat = 0
    static let status: CGFloat = 34
    static let footer: CGFloat = 42
    static let parts: CGFloat = 42
    static func preview(_ text:String,width:CGFloat) -> CGFloat {
        let bounds = (text as NSString).boundingRect(
            with:NSSize(width:max(120,width - 2*iconX - 32), height:400),
            options:[.usesLineFragmentOrigin,.usesFontLeading],
            attributes:[.font:NSFont.systemFont(ofSize:14)])
        return min(154,max(44,ceil(bounds.height)+24))
    }
    static let fonts: [CGFloat] = [24, 20, 17]

    static func rowHeight(_ state: PanelState) -> CGFloat { state.reviewing ? reviewRow : row }

    /// Height of everything below the bar; zero keeps the panel a single capsule.
    static func content(_ state: PanelState,width:CGFloat) -> CGFloat {
        guard !state.rows.isEmpty || !state.status.isEmpty || !state.footer.isEmpty || state.draftBar != nil else { return 0 }
        var h: CGFloat = 1 + footer
        if state.draftBar != nil {h += parts}
        if let text = state.previewText {h += preview(text,width:width)+8}
        if !state.status.isEmpty { h += status }
        if !state.rows.isEmpty {
            let n = CGFloat(state.rows.count)
            h += listTop + n * rowHeight(state) + (n - 1) * rowSpacing + listBottom
        }
        return h
    }
}

@MainActor final class LauncherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor final class Palette: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    var onEdit: (String) -> Void = { _ in }
    var onMove: (Int) -> Void = { _ in }
    var onBrowse: (Int) -> Void = { _ in }
    var onAccept: () -> Void = {}
    var onPick: (Int) -> Void = { _ in }
    var onComplete: () -> Void = {}
    var onPart: (DraftPart) -> Void = { _ in }
    var onPrevious: () -> Void = {}
    var onJev: () -> Void = {}
    var onReveal: () -> Void = {}
    var onDelete: () -> Void = {}
    var onCancel: () -> Void = {}
    var onDismiss: () -> Void = {}
    var onSettings: () -> Void = {}

    /// Design harness only. When set, `show` pins the panel's top-left corner here,
    /// orders it in without key status and installs no event monitors.
    var previewOrigin: NSPoint?

    let panel: LauncherPanel
    private let glass = NSGlassEffectView()
    private let canvas = NSView()
    private let field = NSTextField()
    private let lens = NSImageView()
    private let spinner = NSProgressIndicator()
    private let hint = NSTextField(labelWithString: "onebar")
    private let results = NSHostingView(rootView: ResultList())
    private let fieldHeight: CGFloat
    private var top: CGFloat = 0
    private var width: CGFloat = Metrics.width
    private var keyMonitor: Any?
    private var scrollDistance: CGFloat = 0
    private var clickMonitor: Any?
    private(set) var last = PanelState()
    private var showing = false
    private var fitting = false

    override init() {
        panel = LauncherPanel(contentRect: NSRect(x: 0, y: 0, width: Metrics.width, height: Metrics.bar),
                              styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                              backing: .buffered, defer: false)
        fieldHeight = ceil(Palette.lineHeight(.systemFont(ofSize: Metrics.fonts[0]))) + 2
        super.init()
        panel.title = "onebar"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        panel.delegate = self
        glass.style = .regular
        glass.contentView = canvas
        panel.contentView = glass
        lens.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 19, weight: .medium))
        lens.contentTintColor = .secondaryLabelColor
        lens.imageScaling = .scaleNone
        lens.setAccessibilityElement(false)
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: Metrics.fonts[0])
        field.textColor = .labelColor
        field.placeholderString = "Search anything or describe an action"
        field.lineBreakMode = .byClipping
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.allowsEditingTextAttributes = false
        field.setAccessibilityLabel("onebar command")
        field.delegate = self
        field.isAutomaticTextCompletionEnabled = false
        hint.font = .systemFont(ofSize: 12, weight: .medium)
        hint.textColor = .tertiaryLabelColor
        hint.alignment = .right
        hint.setAccessibilityElement(false)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.setAccessibilityLabel("Working")
        results.sizingOptions = []
        [lens, field, hint, spinner, results].forEach { canvas.addSubview($0) }
        panel.initialFirstResponder = field
    }

    var visible: Bool { panel.isVisible }
    var text: String { field.stringValue }

    func show(_ initial: String = "", notify:Bool = true) {
        showing = true
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        let rect = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 720)
        width = min(Metrics.width, rect.width - 36)
        top = previewOrigin?.y ?? rect.maxY - min(rect.height * 0.27, 290)
        let x = previewOrigin?.x ?? round(rect.midX - width / 2)
        panel.setFrame(NSRect(x: x, y: round(top - Metrics.bar), width: width, height: Metrics.bar), display: false)
        field.stringValue = initial
        update(PanelState())
        if previewOrigin == nil { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
        panel.makeFirstResponder(field)
        if let editor = field.currentEditor() as? NSTextView {
            editor.isAutomaticQuoteSubstitutionEnabled = false
            editor.isAutomaticDashSubstitutionEnabled = false
            editor.isAutomaticTextReplacementEnabled = false
            editor.isAutomaticSpellingCorrectionEnabled = false
            editor.isContinuousSpellCheckingEnabled = false
            editor.setSelectedRange(NSRange(location: (initial as NSString).length, length: 0))
            editor.scrollRangeToVisible(editor.selectedRange())
        }
        guard previewOrigin == nil else {
            showing = false
            if notify {onEdit(initial)}
            return
        }
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel]) { [weak self] e in
                guard let self, self.panel.isKeyWindow, !((self.field.currentEditor() as? NSTextView)?.hasMarkedText() ?? false) else { return e }
                if e.type == .scrollWheel {
                    guard e.window === self.panel, self.last.rows.count > 1,
                          self.results.bounds.contains(self.results.convert(e.locationInWindow, from: nil)),
                          abs(e.scrollingDeltaY) > abs(e.scrollingDeltaX) else { return e }
                    if e.hasPreciseScrollingDeltas {
                        if e.phase.contains(.began) { self.scrollDistance = 0 }
                        self.scrollDistance -= e.scrollingDeltaY
                        let step = Int(self.scrollDistance / Metrics.row)
                        self.scrollDistance -= CGFloat(step) * Metrics.row
                        if step != 0 { self.onBrowse(step) }
                    } else {
                        self.onBrowse(e.scrollingDeltaY < 0 ? 1 : -1)
                    }
                    return nil
                }
                let flags = e.modifierFlags.intersection([.command, .control, .option, .shift])
                switch (e.keyCode, flags) {
                case (36, .command), (76, .command): if !e.isARepeat { self.onJev() }
                case (36, []), (76, []): if !e.isARepeat { self.onAccept() }
                case (53, []): self.onCancel()
                case (125, []): self.onMove(1)
                case (126, []): self.onMove(-1)
                case (121, []): self.onBrowse(PanelState.pageSize)
                case (116, []): self.onBrowse(-PanelState.pageSize)
                case (48, []): self.onComplete()
                case (48, .shift) where self.last.draftBar != nil:
                    if !e.isARepeat {self.onPrevious()}
                case (51, []) where self.canStepBack:
                    if !e.isARepeat {self.onPrevious()}
                case (43, .command): self.onSettings()
                case (36, .option): self.onReveal()
                case (51, [.command, .shift]): self.onDelete()
                default:
                    // An accessory app has no Edit menu, so the standard editing keys are routed here.
                    guard let editor = self.field.currentEditor() as? NSTextView else { return e }
                    let key = e.charactersIgnoringModifiers?.lowercased()
                    if flags == .command {
                        switch key {
                        case "a": editor.selectAll(nil)
                        case "x": editor.cut(nil)
                        case "c": editor.copy(nil)
                        case "v": editor.pasteAsPlainText(nil)
                        case "z": editor.undoManager?.undo()
                        default: return e
                        }
                    } else if flags == [.command, .shift], key == "z" {
                        editor.undoManager?.redo()
                    } else { return e }
                }
                return nil
            }
        }
        if clickMonitor == nil {
            clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                self?.dismissIfActive()
            }
        }
        showing = false
        if notify {onEdit(initial)}
    }

    var canStepBack: Bool {
        guard let active = last.draftBar?.active, active != .app,
              let editor = field.currentEditor() as? NSTextView, !editor.hasMarkedText() else {return false}
        return editor.selectedRange() == NSRange(location:0,length:0)
    }

    func setText(_ value: String) {
        replaceText(value)
        onEdit(value)
    }

    /// Change fields without feeding their literal contents into command parsing.
    func replaceText(_ value:String, selectAll:Bool = false) {
        field.stringValue = value
        panel.makeFirstResponder(field)
        let size = (value as NSString).length
        if let editor = field.currentEditor() as? NSTextView {
            editor.undoManager?.removeAllActions()
            editor.setSelectedRange(selectAll ? NSRange(location:0,length:size) : NSRange(location:size,length:0))
            editor.scrollRangeToVisible(editor.selectedRange())
        }
        layoutBar()
    }

    func hide() {
        if let monitor = keyMonitor { NSEvent.removeMonitor(monitor); keyMonitor = nil }
        if let monitor = clickMonitor { NSEvent.removeMonitor(monitor); clickMonitor = nil }
        panel.orderOut(nil)
        field.stringValue = ""
        update(PanelState())
    }
    private func dismissIfActive() {
        if visible && !showing { onDismiss() }
    }
    func windowDidResignKey(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.panel.isKeyWindow else { return }
            self.dismissIfActive()
        }
    }
    func controlTextDidChange(_ obj: Notification) {
        guard !fitting else { return }
        scrollDistance = 0
        layoutBar()
        onEdit(field.stringValue)
    }

    func update(_ input: PanelState) {
        let previous = last
        last = input
        if previous.draftBar?.active != input.draftBar?.active {
            field.placeholderString = input.draftBar?.placeholder ?? "Search anything or describe an action"
            field.setAccessibilityLabel(input.draftBar?.placeholder ?? "onebar command")
        }
        let content = Metrics.content(input,width:width)
        let h = Metrics.bar + content
        glass.cornerRadius = content > 0 ? Metrics.radius : Metrics.bar / 2
        let frame = NSRect(x: panel.frame.minX, y: round(top - h), width: width, height: h)
        if panel.frame != frame {
            panel.setFrame(frame, display: true)
            panel.invalidateShadow()
        }
        layoutBar()
        results.isHidden = content == 0
        results.frame = NSRect(x: 0, y: 0, width: width, height: content)
        results.rootView = ResultList(state: input, width: width, height: content,
                                      pick: { [weak self, reviewing = input.reviewing] id in
                                          guard let self, self.last.reviewing == reviewing,
                                                let index = self.last.rows.firstIndex(where: { $0.id == id }) else { return }
                                          self.onPick(index)
                                      },
                                      judge: { [weak self] in self?.onJev() },
                                      edit: { [weak self] part in self?.onPart(part) })
        announce(from: previous, to: input)
    }

    /// The bar row. The field keeps one size for the whole session and only its font and
    /// baseline move, so a long sentence stays readable without disturbing the field editor.
    private func layoutBar() {
        let h = panel.frame.height
        let mid = h - Metrics.bar / 2
        let busy = last.busy
        lens.frame = NSRect(x: Metrics.iconX + (Metrics.icon - 24) / 2, y: mid - 12, width: 24, height: 24)
        lens.isHidden = busy
        spinner.frame = NSRect(x: Metrics.iconX + (Metrics.icon - 16) / 2, y: mid - 8, width: 16, height: 16)
        if busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }

        let x = Metrics.textX - 2 // the cell insets its text by two points
        let fieldWidth = width - x - 22
        let font = fittedFont(for: field.stringValue, in: fieldWidth - 6)
        if field.font?.pointSize != font.pointSize {
            fitting = true
            let editor = field.currentEditor() as? NSTextView
            let selection = editor?.selectedRange()
            field.font = font
            if let editor, !editor.hasMarkedText() {
                editor.font = font
                if let selection { editor.setSelectedRange(selection) }
            }
            fitting = false
        }
        let line = Palette.lineHeight(font)
        field.frame = NSRect(x: x, y: round(mid + line / 2 - fieldHeight) + 1, width: fieldWidth, height: fieldHeight)

        hint.isHidden = busy || !field.stringValue.isEmpty || last.draftBar?.active != nil
        hint.frame = NSRect(x: width - 24 - 80, y: mid - 8, width: 80, height: 16)
    }

    private func fittedFont(for text: String, in available: CGFloat) -> NSFont {
        for size in Metrics.fonts {
            let font = NSFont.systemFont(ofSize: size)
            if (text as NSString).size(withAttributes: [.font: font]).width <= available { return font }
        }
        return .systemFont(ofSize: Metrics.fonts[Metrics.fonts.count - 1])
    }

    private static func lineHeight(_ font: NSFont) -> CGFloat {
        NSLayoutManager().defaultLineHeight(for: font)
    }

    /// Speaks only what changed, so VoiceOver is not repeated on every keystroke.
    private func announce(from old: PanelState, to new: PanelState) {
        guard NSWorkspace.shared.isVoiceOverEnabled, panel.isVisible else { return }
        var parts = [String]()
        if new.status != old.status, !new.status.isEmpty { parts.append(new.status) }
        if new.rows.indices.contains(new.selected) {
            let row = new.rows[new.selected]
            let before = old.rows.indices.contains(old.selected) ? old.rows[old.selected] : nil
            if before?.id != row.id || before?.title != row.title || before?.detail != row.detail || old.reviewing != new.reviewing {
                parts.append(new.reviewing ? "Review. \(row.title). \(row.detail). Return to \(row.verb)." : row.title)
            }
        }
        guard !parts.isEmpty else { return }
        NSAccessibility.post(element: field, notification: .announcementRequested,
            userInfo: [.announcement: parts.joined(separator: ". "), .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
}

// MARK: - Results

private enum Ink {
    static func secondary(_ contrast: ColorSchemeContrast) -> Color { .primary.opacity(contrast == .increased ? 0.88 : 0.64) }
    static func tertiary(_ contrast: ColorSchemeContrast) -> Color { .primary.opacity(contrast == .increased ? 0.76 : 0.5) }
    static func hairline(_ contrast: ColorSchemeContrast) -> Color { .primary.opacity(contrast == .increased ? 0.4 : 0.1) }
    static func fill(_ contrast: ColorSchemeContrast) -> Color { .primary.opacity(contrast == .increased ? 0.2 : 0.11) }
}

private struct ResultList: View {
    var state = PanelState()
    var width: CGFloat = Metrics.width
    var height: CGFloat = 0
    var pick: (String) -> Void = { _ in }
    var judge: () -> Void = {}
    var edit: (DraftPart) -> Void = { _ in }
    // Spelled out rather than `@State`: the attribute is a macro in this SDK and a bare
    // `swiftc` (the preview harness build) has no plugin path to expand it.
    private let hover = State<String?>(initialValue: nil)
    private var hovered: String? {
        get { hover.wrappedValue }
        nonmutating set { hover.wrappedValue = newValue }
    }
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Ink.hairline(contrast)).frame(height: 1).padding(.horizontal, 16)
            if let bar = state.draftBar {
                HStack(spacing: 7) {
                    ForEach(DraftPart.allCases, id: \.self) { part in
                        let active = part == bar.active
                        Button { edit(part) } label: {
                            HStack(spacing: 5) {
                                if part == .app, let url = bar.appURL {
                                    Image(nsImage:RowIcon.icon(url)).resizable().interpolation(.high).frame(width:18,height:18)
                                } else {
                                    Image(systemName: part == .app ? "square.grid.2x2" : part == .recipient ? (bar.recipient.hasPrefix("#") ? "number" : "person") : "text.bubble")
                                }
                                Text(bar.label(part)).lineLimit(1).truncationMode(.middle)
                            }
                            .font(.system(size: 12.5, weight: .medium))
                            .padding(.horizontal, 10).frame(height: 26)
                            .background(Capsule().fill(active ? Color.accentColor.opacity(0.24) : Ink.fill(contrast)))
                            .overlay { if active {Capsule().strokeBorder(Color.accentColor,lineWidth:1)} }
                        }
                        .buttonStyle(.plain).focusable(false)
                        .help("Edit " + part.rawValue.lowercased())
                        .accessibilityLabel("Edit \(part.rawValue), \(bar.label(part))")
                        .accessibilityAddTraits(active ? [.isSelected] : [])
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, Metrics.textX).padding(.trailing, Metrics.iconX)
                .frame(height: Metrics.parts)
            }
            if !state.status.isEmpty {
                Text(state.status).font(.system(size: 13)).foregroundStyle(Ink.secondary(contrast))
                    .lineLimit(1).truncationMode(.tail).help(state.status)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, Metrics.textX).padding(.trailing, 20)
                    .frame(height: Metrics.status)
            }
            if !state.rows.isEmpty {
                VStack(spacing: Metrics.rowSpacing) {
                    ForEach(Array(state.rows.enumerated()), id: \.element.id) { index, row in
                        let chosen = index == state.selected
                        Button { pick(row.id) } label: {
                            RowView(row: row, chosen: chosen, reviewing: state.reviewing, hovered: hovered == row.id)
                        }
                        .buttonStyle(.plain).focusable(false)
                        .frame(height: Metrics.rowHeight(state))
                        .onHover { inside in
                            if inside { hovered = row.id } else if hovered == row.id { hovered = nil }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(row.detail.isEmpty ? row.title : "\(row.title), \(row.detail)")
                        .accessibilityHint(row.verb)
                        .accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
                    }
                }
                .padding(.horizontal, Metrics.inset)
                .padding(.top, Metrics.listTop).padding(.bottom, Metrics.listBottom)
            }
            if let text = state.previewText {
                ScrollView(.vertical) {
                    Text(verbatim:text).font(.system(size:14))
                        .fixedSize(horizontal:false,vertical:true)
                        .frame(maxWidth:.infinity,alignment:.leading)
                        .padding(10).accessibilityLabel("Complete draft, " + text)
                }
                .background(RoundedRectangle(cornerRadius:12).fill(Ink.fill(contrast)))
                .padding(.horizontal, Metrics.iconX)
                .frame(height:Metrics.preview(text,width:width))
                .padding(.top,8)
            }
            footer
        }
        .frame(width: width, height: height, alignment: .top)
    }

    private var footer: some View {
        HStack(spacing: 16) {
            if !state.footer.isEmpty {
                Text(state.footer).lineLimit(1).truncationMode(.tail).help(state.footer)
            } else {
                HStack(spacing: 16) {
                    if state.reviewing, state.rows.indices.contains(state.selected) {
                        KeyHint(keys: [.symbol("return")], label: "Confirm")
                    } else if state.rows.count > 1 {
                        KeyHint(keys: [.symbols(["arrow.up", "arrow.down"])], label: "Select")
                    }
                    if state.canComplete { KeyHint(keys: [.symbol("arrow.right.to.line")], label: "Complete") }
                    KeyHint(keys: [.text("esc")], label: state.reviewing || state.canGoBack ? "Back" : "Close")
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spokenHints)
            }
            Spacer(minLength: 8)
            if state.allowJev { JevButton(action: judge).layoutPriority(1) }
        }
        .font(.system(size: 12)).foregroundStyle(Ink.secondary(contrast))
        .padding(.horizontal, Metrics.iconX).frame(height: Metrics.footer)
    }

    private var spokenHints: String {
        var parts = [String]()
        if state.reviewing, state.rows.indices.contains(state.selected) { parts.append("Return to confirm") }
        else if state.rows.count > 1 { parts.append("Up and Down Arrow to select") }
        if state.canComplete { parts.append("Tab to complete") }
        parts.append(state.reviewing || state.canGoBack ? "Escape to go back" : "Escape to close")
        return parts.joined(separator: ", ")
    }
}

private struct RowView: View {
    let row: DisplayRow
    let chosen: Bool
    let reviewing: Bool
    let hovered: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        HStack(spacing: Metrics.gap) {
            RowIcon(row: row)
            VStack(alignment: .leading, spacing: reviewing ? 2 : 1) {
                Text(row.title).font(.system(size: 15, weight: .medium)).foregroundStyle(.primary)
                    .lineLimit(1).truncationMode(.tail)
                if !row.detail.isEmpty {
                    // What is about to happen is the thing to read in review, so it gets room and weight.
                    Text(row.detail).font(.system(size: reviewing ? 13 : 12.5))
                        .foregroundStyle(reviewing ? Color.primary.opacity(contrast == .increased ? 0.92 : 0.78) : Ink.secondary(contrast))
                        .lineLimit(reviewing ? 2 : 1)
                        .truncationMode(row.detail.contains("/") && !reviewing ? .middle : .tail)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            if chosen { action }
        }
        .padding(.leading, Metrics.rowPadding).padding(.trailing, reviewing ? 11 : 14)
        .frame(maxHeight: .infinity)
        .background(shape.fill(chosen ? Ink.fill(contrast) : hovered ? Color.primary.opacity(0.05) : .clear))
        .overlay { if chosen && contrast == .increased { shape.strokeBorder(Color.primary.opacity(0.7), lineWidth: 1) } }
        .contentShape(shape)
    }

    @ViewBuilder private var action: some View {
        if reviewing {
            HStack(spacing: 7) {
                if !row.verb.isEmpty { Text(row.verb).font(.system(size: 13, weight: .semibold)) }
                Image(systemName: "return").font(.system(size: 10.5, weight: .bold)).opacity(0.85)
            }
            .foregroundStyle(.white).padding(.horizontal, 13).frame(height: 30)
            .background(Capsule(style: .continuous).fill(Color.accentColor))
            .fixedSize()
        } else {
            HStack(spacing: 7) {
                if !row.verb.isEmpty {
                    Text(row.verb).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Ink.secondary(contrast)).lineLimit(1)
                }
                Keycap(key: .symbol("return"))
            }
            .fixedSize()
        }
    }
}

private struct RowIcon: View {
    let row: DisplayRow
    @Environment(\.colorSchemeContrast) private var contrast
    private static let cache = NSCache<NSURL, NSImage>()

    var body: some View {
        if let preview = row.thumbnail {
            Image(nsImage:preview).resizable().interpolation(.high).scaledToFill()
                .frame(width:Metrics.icon,height:Metrics.icon).clipShape(RoundedRectangle(cornerRadius:6))
                .overlay(RoundedRectangle(cornerRadius:6).strokeBorder(Color.primary.opacity(0.15),lineWidth:0.5))
        } else if let glyph = row.glyph {
            let display = ["©️","™️","®️"].contains(glyph) ? String(glyph.unicodeScalars.prefix(1)) + "\u{fe0e}" : glyph
            Text(display).font(.system(size: 25)).foregroundStyle(.primary)
                .frame(width: Metrics.icon, height: Metrics.icon)
        } else if let app = row.application {
            Image(nsImage: Self.icon(app)).resizable().interpolation(.high)
                .frame(width: Metrics.appIcon, height: Metrics.appIcon)
                .frame(width: Metrics.icon, height: Metrics.icon)
        } else {
            let name = NSImage(systemSymbolName: row.symbol, accessibilityDescription: nil) == nil ? "arrow.up.right" : row.symbol
            Image(systemName: name).font(.system(size: 14.5, weight: .medium))
                .symbolRenderingMode(.hierarchical).foregroundStyle(Color.primary.opacity(0.86))
                .frame(width: Metrics.tile, height: Metrics.tile)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Ink.fill(contrast)))
                .frame(width: Metrics.icon, height: Metrics.icon)
        }
    }

    /// Resolves the bundle first so an app reached through a symlink is drawn without an alias badge.
    static func icon(_ url: URL) -> NSImage {
        if let hit = cache.object(forKey: url as NSURL) { return hit }
        let image = NSWorkspace.shared.icon(forFile: url.resolvingSymlinksInPath().path)
        image.size = NSSize(width: Metrics.appIcon, height: Metrics.appIcon)
        cache.setObject(image, forKey: url as NSURL)
        return image
    }
}

/// One cap per shortcut; a chord shares a single cap so the footer stays quiet.
private enum Key {
    case symbols([String]), text(String)
    static func symbol(_ name: String) -> Key { .symbols([name]) }
}

private struct Keycap: View {
    let key: Key
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Group {
            switch key {
            case .symbols(let names):
                HStack(spacing: 2.5) {
                    ForEach(names, id: \.self) { Image(systemName: $0).font(.system(size: 9.5, weight: .bold)) }
                }
            case .text(let value): Text(value).font(.system(size: 10.5, weight: .semibold))
            }
        }
        .foregroundStyle(Ink.secondary(contrast))
        .padding(.horizontal, 5.5).frame(minWidth: 20).frame(height: 20)
        .background(RoundedRectangle(cornerRadius: 5.5, style: .continuous).fill(Ink.fill(contrast)))
        .accessibilityHidden(true)
    }
}

private struct KeyHint: View {
    let keys: [Key]
    let label: String

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 3) { ForEach(Array(keys.enumerated()), id: \.offset) { Keycap(key: $0.element) } }
            Text(label).lineLimit(1)
        }
        .fixedSize()
    }
}

/// Jev is the only control that sends the typed text off this Mac, so the footer says so in words.
private struct JevButton: View {
    let action: () -> Void
    private let hover = State(initialValue: false)
    private var hovered: Bool {
        get { hover.wrappedValue }
        nonmutating set { hover.wrappedValue = newValue }
    }
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text("Sends this text to TypeSafe").foregroundStyle(Ink.tertiary(contrast))
                HStack(spacing: 6) {
                    Text("Ask Jev").fontWeight(.medium).foregroundStyle(hovered ? Color.primary : Ink.secondary(contrast))
                    Keycap(key: .symbols(["command", "return"]))
                }
            }
            .lineLimit(1).fixedSize().contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .onHover { hovered = $0 }
        .help("Send this command to TypeSafe to choose an action")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Ask Jev")
        .accessibilityHint("Sends this text to TypeSafe. Command Return.")
        .accessibilityAddTraits(.isButton)
    }
}
