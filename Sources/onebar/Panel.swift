import AppKit
import Carbon.HIToolbox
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
    var inlineAnswer = false
    var allowJev = true
    var canComplete = false
    var footer: String = ""
    var canGoBack = false
    var draftBar: DraftBar?
    var actionFilter: String?
    var previewText: String?
    var resultApp:URL?
    var resultTerm:String?
    var sheet:NSImage?
    struct Job:Identifiable {
        let id:UUID
        let name:String,detail:String,symbol:String
        let active:Bool
    }
    var jobs=[Job]()
    var jobCount=0
}

/// One grid for the bar and the list: the lens sits over the row icons and the
/// typed text starts on the same edge as every row title.
private enum Metrics {
    static let width: CGFloat = 552
    static let bar: CGFloat = 58
    static let radius: CGFloat = 22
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
    static let fonts: [CGFloat] = [22, 19, 17]

    static func rowHeight(_ state: PanelState) -> CGFloat {
        if state.inlineAnswer { return (state.rows.first?.title.count ?? 0) > 30 ? 100 : 70 }
        if state.resultApp != nil {return state.rows.contains(where:{!$0.detail.isEmpty}) ? row : 37}
        if state.reviewing, state.rows.contains(where: { $0.title.count > 30 || $0.detail.count > 65 }) { return 100 }
        return state.reviewing ? reviewRow : row
    }

    /// In canvas coordinates. Scrolling a long preview must not select a different result.
    static func rowRange(_ state: PanelState) -> Range<CGFloat> {
        let y = bar + 1 + (state.draftBar == nil ? 0 : parts) + (state.status.isEmpty ? 0 : status) + listTop
        let count = CGFloat(state.rows.count)
        return y..<(y + count * rowHeight(state) + max(0, count - 1) * rowSpacing)
    }

    /// Height of everything below the bar; zero keeps the panel a single capsule.
    static func content(_ state: PanelState,width:CGFloat) -> CGFloat {
        guard !state.rows.isEmpty || !state.status.isEmpty || !state.footer.isEmpty || state.draftBar != nil || !state.jobs.isEmpty else { return 0 }
        var h: CGFloat = 1 + footer
        if !state.jobs.isEmpty {h += 12+CGFloat(state.jobs.count)*32}
        if state.draftBar != nil {h += parts}
        if let text = state.previewText {h += preview(text,width:width)+8}
        if state.sheet != nil {h += 292}
        if !state.status.isEmpty { h += status }
        if !state.rows.isEmpty {
            let rows = rowRange(state)
            h += listTop + rows.upperBound - rows.lowerBound + listBottom
        }
        return h
    }
}

@MainActor final class LauncherPanel: NSPanel {
    fileprivate var isPreview = false
    override var canBecomeKey: Bool { !isPreview }
    override var canBecomeMain: Bool { false }
    var routeKey: ((NSEvent) -> Bool)?

    // A nonactivating panel can receive a window-directed edit while the
    // caller still owns the main menu. Never intercept another window's key.
    func dispatchKey(_ event: NSEvent) -> Bool {
        guard !isPreview, event.type == .keyDown,
              event.windowNumber == windowNumber || (event.windowNumber <= 0 && isKeyWindow)
        else { return false }
        return routeKey?(event) ?? false
    }

    override func sendEvent(_ event: NSEvent) {
        if !dispatchKey(event) { super.sendEvent(event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        dispatchKey(event) || super.performKeyEquivalent(with: event)
    }
}

/// Lay out from the top so the search field does not move when the glass grows.
private final class PaletteCanvas: NSView {
    override var isFlipped: Bool { true }
}

/// The window and its glass share a single, interruptible AppKit animation.
/// Updating from the live frame avoids queuing a resize for every keystroke.
private final class GlassTransition: NSAnimation {
    var frame: (CGFloat) -> Void = { _ in }
    override var currentProgress: NSAnimation.Progress {
        didSet { frame(CGFloat(currentValue)) }
    }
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
    var onQueue: () -> Void = {}
    var onJob: (UUID,Bool) -> Void = {_,_ in}
    var onStop: () -> Void = {}
    var onReveal: () -> Void = {}
    var onDelete: () -> Void = {}
    var onCancel: () -> Void = {}
    var onDismiss: () -> Void = {}
    var onSettings: () -> Void = {}

    /// Design harness only. When set, `show` pins the panel's top-left corner here,
    /// orders it in without key status and installs no event monitors.
    var previewOrigin: NSPoint? {
        didSet {
            // A nonactivating panel can still take the keyboard asynchronously
            // after being ordered in. A preview must never be eligible for it.
            panel.isPreview = previewOrigin != nil
            panel.ignoresMouseEvents = previewOrigin != nil
        }
    }

    let panel: LauncherPanel
    private static let placeholder = "search anything."
    private let glass = NSGlassEffectView()
    private let canvas = PaletteCanvas()
    private let field = NSTextField()
    private let lens = NSImageView()
    private let spinner = NSProgressIndicator()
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
    private var resize: GlassTransition?
    private var targetHeight: CGFloat = 0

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
        canvas.clipsToBounds = true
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
        field.placeholderString = Self.placeholder
        field.lineBreakMode = .byClipping
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.allowsEditingTextAttributes = false
        field.setAccessibilityLabel("onebar command")
        field.delegate = self
        field.isAutomaticTextCompletionEnabled = false
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.setAccessibilityLabel("Working")
        results.sizingOptions = []
        [lens, field, spinner, results].forEach { canvas.addSubview($0) }
        panel.initialFirstResponder = field
    }

    var visible: Bool { panel.isVisible }
    var text: String { field.stringValue }

    func show(_ initial: String = "", notify:Bool = true) {
        showing = true
        let motion = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let appear = !visible && motion
        #if compiler(>=6.4)
        if #available(macOS 27, *) { glass.effectIsInteractive = motion }
        #endif
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        let rect = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 720)
        width = min(Metrics.width, rect.width - 36)
        top = previewOrigin?.y ?? rect.maxY - min(rect.height * 0.27, 290)
        let x = previewOrigin?.x ?? round(rect.midX - width / 2)
        panel.setFrame(NSRect(x: x, y: round(top - Metrics.bar), width: width, height: Metrics.bar), display: false)
        field.stringValue = initial
        update(PanelState())
        if appear { panel.alphaValue = 0.68 }
        if previewOrigin == nil { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
        if appear {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.10
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        } else { panel.alphaValue = 1 }
        if previewOrigin == nil { panel.makeFirstResponder(field) }
        if let editor = field.currentEditor() as? NSTextView {
            editor.isAutomaticQuoteSubstitutionEnabled = false
            editor.isAutomaticDashSubstitutionEnabled = false
            editor.isAutomaticTextReplacementEnabled = false
            editor.isAutomaticSpellingCorrectionEnabled = false
            editor.isContinuousSpellCheckingEnabled = false
            editor.undoManager?.removeAllActions()
            editor.setSelectedRange(NSRange(location: (initial as NSString).length, length: 0))
            editor.scrollRangeToVisible(editor.selectedRange())
        }
        guard previewOrigin == nil else {
            showing = false
            if notify {onEdit(initial)}
            return
        }
        panel.routeKey = { [weak self] event in
            guard let self, self.visible, self.previewOrigin == nil,
                  let editor = self.field.currentEditor() as? NSTextView,
                  self.panel.firstResponder === editor else { return false }
            return self.handleKey(event, in: editor)
        }
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel]) { [weak self] e in
                guard let self, self.panel.isKeyWindow else { return e }
                if e.type == .scrollWheel {
                    guard e.window === self.panel, self.last.rows.count > 1,
                          Metrics.rowRange(self.last).contains(self.canvas.convert(e.locationInWindow, from: nil).y),
                          abs(e.scrollingDeltaY) > abs(e.scrollingDeltaX) else { return e }
                    if e.hasPreciseScrollingDeltas {
                        if e.phase.contains(.began) { self.scrollDistance = 0 }
                        self.scrollDistance -= e.scrollingDeltaY
                        let rowHeight = Metrics.rowHeight(self.last) + Metrics.rowSpacing
                        let step = Int(self.scrollDistance / rowHeight)
                        self.scrollDistance -= CGFloat(step) * rowHeight
                        if step != 0 { self.onBrowse(step) }
                    } else {
                        self.onBrowse(e.scrollingDeltaY < 0 ? 1 : -1)
                    }
                    return nil
                }
                // Some menu shortcuts arrive without a window. The panel
                // handles addressed events directly in its responder chain.
                return e.windowNumber <= 0 && self.panel.dispatchKey(e) ? nil : e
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

    /// A nonactivating panel doesn't own the menu bar. Route editing commands
    /// straight to the field editor so AppKit maintains the selection anchor,
    /// composed characters, scrolling and undo history.
    func handleKey(_ event: NSEvent, in editor: NSTextView?) -> Bool {
        guard event.type == .keyDown, editor?.hasMarkedText() != true else { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()
        let code = Int(event.keyCode)
        switch (code, flags) {
        case (_, .command) where key == "j": if !event.isARepeat { onQueue() }
        case (_, .command) where key == ".": if !event.isARepeat { onStop() }
        case (_, .command) where key == ",": if !event.isARepeat { onSettings() }
        case (kVK_Return, .command), (kVK_ANSI_KeypadEnter, .command): if !event.isARepeat { onJev() }
        case (kVK_Return, []), (kVK_ANSI_KeypadEnter, []): if !event.isARepeat { onAccept() }
        case (kVK_Escape, []): if !event.isARepeat { onCancel() }
        case (kVK_DownArrow, []): onMove(1)
        case (kVK_UpArrow, []): onMove(-1)
        case (kVK_PageDown, []): onBrowse(PanelState.pageSize)
        case (kVK_PageUp, []): onBrowse(-PanelState.pageSize)
        case (kVK_Tab, []): if !event.isARepeat { onComplete() }
        case (kVK_Tab, .shift) where last.draftBar != nil: if !event.isARepeat { onPrevious() }
        case (kVK_Delete, []) where canStepBack: if !event.isARepeat { onPrevious() }
        case (kVK_Return, .option): if !event.isARepeat { onReveal() }
        case (kVK_Delete, [.command, .shift]): if !event.isARepeat { onDelete() }
        default:
            guard let editor else { return false }
            switch (code, flags) {
            case (_, .command) where key == "a": editor.selectAll(nil)
            case (_, .command) where key == "x": editor.cut(nil)
            case (_, .command) where key == "c":
                if editor.selectedRange().length == 0, last.inlineAnswer, last.selected == 0,
                   last.rows.count == 1, last.rows[0].verb == "Copy", !last.reviewing {
                    if !event.isARepeat { onAccept() }
                } else { editor.copy(nil) }
            case (_, .command) where key == "v": editor.pasteAsPlainText(nil)
            case (_, .command) where key == "z": editor.undoManager?.undo()
            case (_, [.command, .shift]) where key == "z": editor.undoManager?.redo()
            case (kVK_LeftArrow, .shift): editor.moveLeftAndModifySelection(nil)
            case (kVK_RightArrow, .shift): editor.moveRightAndModifySelection(nil)
            case (kVK_LeftArrow, [.option, .shift]): editor.moveWordLeftAndModifySelection(nil)
            case (kVK_RightArrow, [.option, .shift]): editor.moveWordRightAndModifySelection(nil)
            case (kVK_LeftArrow, [.command, .shift]): editor.moveToLeftEndOfLineAndModifySelection(nil)
            case (kVK_RightArrow, [.command, .shift]): editor.moveToRightEndOfLineAndModifySelection(nil)
            case (kVK_LeftArrow, .option): editor.moveWordLeft(nil)
            case (kVK_RightArrow, .option): editor.moveWordRight(nil)
            case (kVK_LeftArrow, .command): editor.moveToLeftEndOfLine(nil)
            case (kVK_RightArrow, .command): editor.moveToRightEndOfLine(nil)
            case (kVK_UpArrow, .shift), (kVK_UpArrow, [.command, .shift]), (kVK_Home, .shift):
                editor.moveToBeginningOfDocumentAndModifySelection(nil)
            case (kVK_DownArrow, .shift), (kVK_DownArrow, [.command, .shift]), (kVK_End, .shift):
                editor.moveToEndOfDocumentAndModifySelection(nil)
            case (kVK_UpArrow, .command), (kVK_Home, []): editor.moveToBeginningOfDocument(nil)
            case (kVK_DownArrow, .command), (kVK_End, []): editor.moveToEndOfDocument(nil)
            case (kVK_Delete, .option): editor.deleteWordBackward(nil)
            case (kVK_ForwardDelete, .option): editor.deleteWordForward(nil)
            case (kVK_Delete, .command): editor.deleteToBeginningOfLine(nil)
            default: return false
            }
        }
        return true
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
        if previewOrigin == nil { panel.makeFirstResponder(field) }
        let size = (value as NSString).length
        if let editor = field.currentEditor() as? NSTextView {
            editor.undoManager?.removeAllActions()
            editor.setSelectedRange(selectAll ? NSRange(location:0,length:size) : NSRange(location:size,length:0))
            editor.scrollRangeToVisible(editor.selectedRange())
        }
        layoutBar()
    }

    func hide() {
        panel.routeKey = nil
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
        if previous.draftBar?.active != input.draftBar?.active || previous.actionFilter != input.actionFilter {
            let prompt=input.draftBar?.placeholder ?? input.actionFilter
            field.placeholderString = prompt ?? Self.placeholder
            field.setAccessibilityLabel(prompt ?? "onebar command")
        }
        let content = Metrics.content(input,width:width)
        layoutBar()
        results.isHidden = content == 0
        results.frame = NSRect(x: 0, y: Metrics.bar, width: width, height: content)
        results.rootView = ResultList(state: input, width: width, height: content,
                                      pick: { [weak self, reviewing = input.reviewing] id in
                                          guard let self, self.last.reviewing == reviewing,
                                                let index = self.last.rows.firstIndex(where: { $0.id == id }) else { return }
                                          self.onPick(index)
                                      },
                                      judge: { [weak self] in self?.onJev() },
                                      edit: { [weak self] part in self?.onPart(part) },
                                      job: { [weak self] id,close in self?.onJob(id,close) },
                                      queue: { [weak self] in self?.onQueue() })
        fitGlass(to: content)
        announce(from: previous, to: input)
    }

    private func fitGlass(to content: CGFloat) {
        let height = Metrics.bar + content
        let radius = content > 0 ? Metrics.radius : Metrics.bar / 2
        let animate = panel.isVisible && !showing && !fitting
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            && (field.currentEditor() as? NSTextView)?.hasMarkedText() != true
        if animate, targetHeight == height, resize?.isAnimating == true { return }
        resize?.stop()
        resize = nil
        targetHeight = height
        let start = panel.frame.height
        let initialRadius = glass.cornerRadius
        let apply: (CGFloat) -> Void = { [weak self] fraction in
            guard let self else { return }
            let h = round(start + (height - start) * fraction)
            self.glass.cornerRadius = initialRadius + (radius - initialRadius) * fraction
            let frame = NSRect(x: self.panel.frame.minX, y: round(self.top - h), width: self.width, height: h)
            if self.panel.frame != frame {
                self.panel.setFrame(frame, display: true)
                self.panel.invalidateShadow()
            }
        }
        guard animate, start != height else { apply(1); return }
        let transition = GlassTransition(duration: 0.16, animationCurve: .easeOut)
        transition.animationBlockingMode = .nonblocking
        transition.frameRate = Float(panel.screen?.maximumFramesPerSecond ?? 60)
        transition.frame = apply
        resize = transition
        transition.start()
        // The display clock can stop while this window is growing. Settle
        // only the latest transition so results cannot stay clipped on wake.
        DispatchQueue.main.asyncAfter(deadline: .now() + transition.duration + 0.06) { [weak self, weak transition] in
            guard let self, let transition, self.resize === transition else { return }
            self.resize = nil
            if transition.isAnimating { transition.stop() }
            apply(1)
        }
    }

    /// The bar row. The field keeps one size for the whole session and only its font and
    /// baseline move, so a long sentence stays readable without disturbing the field editor.
    private func layoutBar() {
        let mid = Metrics.bar / 2
        let busy = last.busy
        lens.frame = NSRect(x: Metrics.iconX + (Metrics.icon - 24) / 2, y: mid - 12, width: 24, height: 24)
        lens.isHidden = busy
        spinner.frame = NSRect(x: Metrics.iconX + (Metrics.icon - 16) / 2, y: mid - 8, width: 16, height: 16)
        if busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }

        let x = Metrics.textX - 2 // the cell insets its text by two points
        let fieldWidth = width - x - 22
        let editor = field.currentEditor() as? NSTextView
        let font = editor?.hasMarkedText() == true ? field.font ?? .systemFont(ofSize: Metrics.fonts[0])
                                                   : fittedFont(for: field.stringValue, in: fieldWidth - 6)
        if field.font?.pointSize != font.pointSize {
            fitting = true
            let selection = editor?.selectedRange()
            field.font = font
            if let editor, !editor.hasMarkedText() {
                editor.font = font
                if let selection { editor.setSelectedRange(selection) }
            }
            fitting = false
        }
        let line = Palette.lineHeight(font)
        field.frame = NSRect(x: x, y: round(mid - line / 2) - 1, width: fieldWidth, height: fieldHeight)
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
    var job: (UUID,Bool) -> Void = {_,_ in}
    var queue: () -> Void = {}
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
                HStack(spacing:8) {
                    if let app=state.resultApp {
                        Image(nsImage:RowIcon.icon(app)).resizable().interpolation(.high).frame(width:23,height:23)
                    }
                    Text(state.status).font(.system(size: 13)).foregroundStyle(Ink.secondary(contrast))
                        .lineLimit(1).truncationMode(.tail).help(state.status)
                    Spacer(minLength:0)
                }
                .padding(.leading, state.resultApp==nil ? Metrics.textX : Metrics.iconX)
                .padding(.trailing,20).frame(height:Metrics.status)
            }
            if !state.rows.isEmpty {
                VStack(spacing: Metrics.rowSpacing) {
                    ForEach(Array(state.rows.enumerated()), id: \.element.id) { index, row in
                        let chosen = index == state.selected
                        Button { pick(row.id) } label: {
                            RowView(row: row, chosen: chosen, reviewing: state.reviewing, hovered: hovered == row.id,
                                    answer: state.inlineAnswer,
                                    contentRow:state.resultApp != nil,term:state.resultTerm)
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
            if let image=state.sheet {
                Image(nsImage:image).resizable().interpolation(.high).scaledToFit()
                    .frame(height:280).clipShape(RoundedRectangle(cornerRadius:6))
                    .accessibilityLabel(state.status.hasPrefix("Matching frame") ? state.status : "Preview of the first contact sheet page")
                    .padding(.top,12)
            }
            if let text = state.previewText {
                ScrollView(.vertical) {
                    resultText(text,term:state.resultTerm).font(.system(size:14))
                        .fixedSize(horizontal:false,vertical:true)
                        .frame(maxWidth:.infinity,alignment:.leading)
                        .padding(10).accessibilityLabel((state.reviewing ? "Review, " : "Result, ") + text)
                }
                .id(text)
                .background(RoundedRectangle(cornerRadius:12).fill(Ink.fill(contrast)))
                .padding(.horizontal, Metrics.iconX)
                .frame(height:Metrics.preview(text,width:width))
                .padding(.top,8)
            }
            if !state.jobs.isEmpty {
                VStack(spacing:0) {
                    Rectangle().fill(Ink.hairline(contrast)).frame(height:1).padding(.bottom,4)
                    ForEach(state.jobs) { row in
                        HStack(spacing:10) {
                            Button {job(row.id,false)} label: {
                                HStack(spacing:10) {
                                    Image(systemName:row.symbol).frame(width:20)
                                    Text(row.name).fontWeight(.medium).lineLimit(1).truncationMode(.tail)
                                    Text(row.detail).foregroundStyle(Ink.secondary(contrast)).lineLimit(1)
                                    Spacer(minLength:0)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).help(row.detail)
                            Button {job(row.id,true)} label: {
                                Image(systemName:row.active ? "stop.circle" : "xmark")
                                    .frame(width:26,height:26).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            .accessibilityLabel((row.active ? "Stop " : "Dismiss ")+row.name)
                            .help(row.active ? "Stop" : "Dismiss")
                        }.font(.system(size:13)).frame(height:32).padding(.leading,10)
                    }
                }.padding(.horizontal,16).padding(.top,7)
            }
            footer
        }
        .frame(width: width, height: height, alignment: .top)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if !state.footer.isEmpty {
                Text(state.footer).lineLimit(1).truncationMode(.tail).help(state.footer)
            } else {
                ViewThatFits(in: .horizontal) {
                    shortcuts(compact: false)
                    shortcuts(compact: true)
                    KeyHint(keys: [.text("esc")], label: state.reviewing || state.canGoBack ? "Back" : "Close")
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spokenHints)
            }
            Spacer(minLength: 0)
            if state.allowJev {
                JevButton(action: judge).layoutPriority(1)
            } else if !state.jobs.isEmpty {
                Button(action:queue) {Text("Queue (\(state.jobCount))  ⌘J")}.buttonStyle(.plain)
                    .accessibilityLabel("Show queue, \(state.jobCount) \(state.jobCount==1 ? "job" : "jobs")")
            }
        }
        .font(.system(size: 12)).foregroundStyle(Ink.secondary(contrast))
        .padding(.horizontal, Metrics.iconX).frame(height: Metrics.footer)
    }

    private func shortcuts(compact: Bool) -> some View {
        HStack(spacing: 12) {
            if state.reviewing, state.rows.indices.contains(state.selected) {
                KeyHint(keys: [.symbol("return")], label: "Confirm")
            } else if state.rows.count > 1 {
                KeyHint(keys: [.symbols(["arrow.up", "arrow.down"])], label: "Select")
            }
            if state.canComplete { KeyHint(keys: [.symbol("arrow.right.to.line")], label: "Complete") }
            if !compact { KeyHint(keys: [.text("esc")], label: state.reviewing || state.canGoBack ? "Back" : "Close") }
        }
        .fixedSize()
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

private func resultText(_ value:String,term:String?) -> Text {
    guard let term,!term.isEmpty,let range=value.range(of:term,options:[.caseInsensitive,.diacriticInsensitive,.widthInsensitive]) else {
        return Text(verbatim:value)
    }
    var text=AttributedString(value)
    if let match=Range(range,in:text) {text[match].inlinePresentationIntent = .stronglyEmphasized}
    return Text(text)
}

private struct RowView: View {
    let row: DisplayRow
    let chosen: Bool
    let reviewing: Bool
    let hovered: Bool
    let answer: Bool
    let contentRow:Bool
    let term:String?
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        HStack(spacing: Metrics.gap) {
            if !contentRow {RowIcon(row: row)}
            VStack(alignment: .leading, spacing: reviewing || answer ? 2 : 1) {
                if answer {
                    let long = row.title.count > 30
                    if row.title.count > 80 {
                        ScrollView(.horizontal) {
                            Text(verbatim: row.title).font(.system(size: 18, weight: .medium).monospacedDigit())
                        }
                        .frame(height: 30)
                    } else {
                        Text(verbatim: row.title)
                            .font(.system(size: long ? 19 : 25, weight: .medium).monospacedDigit())
                            .lineLimit(long ? 3 : 1).minimumScaleFactor(0.64)
                            .multilineTextAlignment(.leading).help(row.title)
                    }
                } else {
                    resultText(row.title,term:term).font(.system(size: contentRow ? 14 : 15, weight: contentRow ? .regular : .medium)).foregroundStyle(.primary)
                        .lineLimit(reviewing ? 2 : 1).truncationMode(.tail)
                }
                if !row.detail.isEmpty {
                    // What is about to happen is the thing to read in review, so it gets room and weight.
                    Text(row.detail).font(.system(size: reviewing ? 13 : 12.5))
                        .foregroundStyle(reviewing ? Color.primary.opacity(contrast == .increased ? 0.92 : 0.78) : Ink.secondary(contrast))
                        .lineLimit(reviewing ? 3 : 1)
                        .truncationMode(row.detail.contains("/") && !reviewing ? .middle : .tail)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(row.detail)
                }
            }
            Spacer(minLength: 12)
            if chosen { action }
        }
        .padding(.leading, Metrics.rowPadding).padding(.trailing, reviewing ? 11 : 14)
        .frame(maxHeight: .infinity)
        .background(shape.fill(chosen ? Ink.fill(contrast) : hovered ? Color.primary.opacity(0.05) : .clear)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: chosen))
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
                Text("Sends text to TypeSafe").foregroundStyle(Ink.tertiary(contrast))
                HStack(spacing: 6) {
                    Text("Ask Jev").fontWeight(.medium).foregroundStyle(hovered ? Color.primary : Ink.secondary(contrast))
                    Keycap(key: .symbols(["command", "return"]))
                }
            }
            .lineLimit(1).fixedSize().contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .onHover { hovered = $0 }
        .help("Send this text to TypeSafe to interpret a question or action")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Ask Jev")
        .accessibilityHint("Sends this text to TypeSafe. Command Return.")
        .accessibilityAddTraits(.isButton)
    }
}
