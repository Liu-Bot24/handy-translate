import SwiftUI

// Explicitly use the property-wrapper type. CLT ships the framework but
// lacks the SwiftUI macro plugin used by an unqualified @State in newer SDKs.
typealias ViewState<Value> = SwiftUI.State<Value>

struct Palette {
    let dark: Bool
    init(_ scheme: ColorScheme) { dark = scheme == .dark }
    var bg: Color { pair(0xF3F4F7, 0x16171B) }
    var surface: Color { pair(0xFFFFFF, 0x202127) }
    var alt: Color { pair(0xF1F3F6, 0x2A2C33) }
    var hover: Color { pair(0xE7EAEF, 0x34363E) }
    var sidebar: Color { pair(0xECEEF2, 0x1C1D22) }
    var field: Color { pair(0xFBFBFD, 0x1B1C21) }
    var stroke: Color { pair(0xE4E7EC, 0x2E3037) }
    var strong: Color { pair(0xD3D8E0, 0x3D4049) }
    var text: Color { pair(0x191C22, 0xECEDF1) }
    var muted: Color { pair(0x5A616E, 0xA4A9B4) }
    var faint: Color { pair(0x8C93A0, 0x737985) }
    var accent: Color { pair(0x3C64F0, 0x5C82FF) }
    var accentHover: Color { pair(0x3357DB, 0x7093FF) }
    var soft: Color { pair(0xEAEFFF, 0x232D4A) }
    var accentText: Color { pair(0x2E54D2, 0x94AFFF) }
    var danger: Color { pair(0xD13B3B, 0xF07070) }
    var dangerSoft: Color { pair(0xFDEEEE, 0x3A2326) }
    var dangerStroke: Color { pair(0xF4CACA, 0x5A3034) }
    var star: Color { pair(0xE8A317, 0xF2B63C) }
    var warning: Color { pair(0xA8650A, 0xE8AE4E) }

    private func pair(_ light: UInt32, _ dark: UInt32) -> Color { Self.rgb(self.dark ? dark : light) }

    static func rgb(_ value: UInt32) -> Color {
        Color(red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255,
              blue: Double(value & 255) / 255)
    }

    static func badge(_ name: String) -> Color {
        let hues: [UInt32] = [0x3C64F0, 0x0F9F8F, 0x8E4EC6, 0xE07A12, 0xD6409F, 0x0B8FCF, 0x5F9E1B]
        let hash = name.utf16.reduce(Int32(17)) { $0 &* 31 &+ Int32($1) }
        return rgb(hues[Int(hash & Int32.max) % hues.count])
    }
}

extension Font {
    static func ht(_ size: CGFloat, heading: Bool = false) -> Font {
        .custom(heading ? "PingFangSC-Semibold" : "PingFangSC-Regular", fixedSize: size)
    }

    static func outline(_ size: CGFloat) -> Font { .system(size: size, weight: .light) }
}

enum ControlKind { case plain, outline, primary, danger, selected }

struct HTButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    var kind: ControlKind
    var tint: Color? = nil
    var radius: CGFloat = 8
    @ViewState private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let p = Palette(scheme)
        let background: Color = {
            switch kind {
            case .primary: return hovered || configuration.isPressed ? p.accentHover : p.accent
            case .selected: return p.soft
            case .outline: return hovered ? p.alt : p.surface
            case .danger: return hovered ? p.dangerSoft : .clear
            case .plain: return hovered || configuration.isPressed ? p.alt : .clear
            }
        }()
        let foreground: Color = {
            switch kind {
            case .primary: .white
            case .danger: p.danger
            case .selected: p.accentText
            case .outline: p.text
            case .plain: p.muted
            }
        }()
        configuration.label.foregroundStyle(tint ?? foreground)
            .background(background, in: RoundedRectangle(cornerRadius: radius))
            .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(kind == .outline ? p.strong : .clear) }
            .contentShape(RoundedRectangle(cornerRadius: radius))
            .onHover { hovered = $0 }
    }
}

/// The SF photo silhouette fills the landscape even in outline mode.
struct ToolbarGlyph: View {
    let name: String

    var body: some View {
        switch name {
        case "doc.on.doc", "photo", "arrowtriangle.right":
            Canvas { context, size in
                context.scaleBy(x: size.width / 16, y: size.height / 16)
                var path = Path()
                switch name {
                case "doc.on.doc":
                    path.addRoundedRect(in: CGRect(x: 5.5, y: 5, width: 8, height: 9.5),
                                        cornerSize: CGSize(width: 1.4, height: 1.4))
                    path.move(to: CGPoint(x: 4, y: 11))
                    path.addLine(to: CGPoint(x: 2.5, y: 11))
                    path.addLine(to: CGPoint(x: 2.5, y: 2))
                    path.addLine(to: CGPoint(x: 10.5, y: 2))
                    path.addLine(to: CGPoint(x: 10.5, y: 3.4))
                case "photo":
                    path.addRoundedRect(in: CGRect(x: 1.5, y: 1.5, width: 13, height: 13),
                                        cornerSize: CGSize(width: 2, height: 2))
                    path.move(to: CGPoint(x: 2, y: 11.5))
                    path.addLine(to: CGPoint(x: 6.5, y: 7))
                    path.addLine(to: CGPoint(x: 14, y: 13))
                    path.addEllipse(in: CGRect(x: 9.2, y: 4, width: 1.7, height: 1.7))
                default:
                    path.move(to: CGPoint(x: 1.6, y: 2))
                    path.addLine(to: CGPoint(x: 14.5, y: 8))
                    path.addLine(to: CGPoint(x: 1.6, y: 14))
                    path.addLine(to: CGPoint(x: 4.4, y: 8))
                    path.closeSubpath()
                    path.move(to: CGPoint(x: 4.4, y: 8))
                    path.addLine(to: CGPoint(x: 10, y: 8))
                }
                context.stroke(path, with: .foreground, style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
            }.frame(width: 14, height: 14)
        default:
            Image(systemName: name).font(.outline(14)).environment(\.symbolVariants, .none)
        }
    }
}

struct IconButton: View {
    var icon: String
    var tip: String
    var active = false
    var literal = false
    var tint: Color? = nil
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if literal { Text(icon).font(.ht(13)) }
                else { ToolbarGlyph(name: icon) }
            }
            .font(.ht(13))
            .frame(width: 30, height: 28)
        }
        .buttonStyle(HTButtonStyle(kind: active ? .selected : .plain, tint: tint))
        .help(tip)
        .accessibilityLabel(tip)
    }
}

struct TextButton: View {
    var title: String
    var icon: String? = nil
    var kind: ControlKind = .plain
    var minWidth: CGFloat = 0
    var height: CGFloat = 34
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let icon { ToolbarGlyph(name: icon) }
                if !title.isEmpty { Text(title).lineLimit(1) }
            }
            .font(.ht(13))
            .padding(.horizontal, 10)
            .frame(minWidth: minWidth, minHeight: height, maxHeight: height)
        }.buttonStyle(HTButtonStyle(kind: kind))
    }
}

struct BrandMark: View {
    var size: CGFloat
    var body: some View {
        Text("译").font(.system(size: size * 0.58, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(LinearGradient(colors: [Palette.rgb(0x6A8BFF), Palette.rgb(0x3A52E0)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: size * 0.26))
    }
}

/// The app icon drawn for the menu bar: a rounded square with 译 cut out of it. A template image,
/// so macOS tints it to match the menu bar like the system icons.
enum MenuBarIcon {
    static func make() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let square = rect.insetBy(dx: 1.5, dy: 1.5)
            context.addPath(CGPath(roundedRect: square, cornerWidth: 4, cornerHeight: 4, transform: nil))
            context.setFillColor(NSColor.black.cgColor)
            context.fillPath()
            let text = NSAttributedString(string: "译", attributes: [.font: NSFont.systemFont(ofSize: 11.5, weight: .bold)])
            let line = CTLineCreateWithAttributedString(text)
            let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            context.setBlendMode(.destinationOut)
            context.textPosition = CGPoint(x: square.midX - ink.midX, y: square.midY - ink.midY)
            CTLineDraw(line, context)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "随手译"
        return image
    }
}

struct HeaderBar<Actions: View>: View {
    let title: String
    let actions: Actions
    let fixture: Bool

    init(_ title: String, fixture: Bool = false, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.fixture = fixture
        self.actions = actions()
    }

    @Environment(\.windowChrome) private var chrome

    // The title row shares the system title bar: it starts after the window
    // buttons and is as tall as the bar, so both are centered on one line.
    var body: some View {
        HStack(spacing: 8) {
            if !title.isEmpty { Text(title).font(.ht(14, heading: true)) }
            Spacer()
            actions
        }
        .padding(.leading, chrome.leading).padding(.trailing, 12)
        .frame(height: chrome.height)
        .background(alignment: .leading) { if fixture { WindowButtonsFixture() } }
        .background(WindowDragArea().allowsHitTesting(false))
    }
}

/// Where the system window buttons sit, measured from the real window.
struct WindowChrome: Sendable {
    var height: CGFloat = 40
    var leading: CGFloat = 86

    init(height: CGFloat = 40, leading: CGFloat = 86) {
        self.height = height
        self.leading = leading
    }

    @MainActor init(_ window: NSWindow) {
        window.layoutIfNeeded()
        guard let close = window.standardWindowButton(.closeButton),
              let zoom = window.standardWindowButton(.zoomButton) else { self.init(); return }
        let first = close.convert(close.bounds, to: nil)
        let last = zoom.convert(zoom.bounds, to: nil)
        let top = window.frame.height - first.midY
        guard top > 0, last.maxX > 0 else { self.init(); return }
        self.init(height: (top * 2).rounded(), leading: (last.maxX + 14).rounded())
    }
}

private struct WindowChromeKey: EnvironmentKey {
    static let defaultValue = WindowChrome(height: 40, leading: 86)
}

extension EnvironmentValues {
    var windowChrome: WindowChrome {
        get { self[WindowChromeKey.self] }
        set { self[WindowChromeKey.self] = newValue }
    }
}

/// Stand-in for the system window buttons in offscreen renders, at their compact title bar positions.
struct WindowButtonsFixture: View {
    var body: some View {
        HStack(spacing: 9) {
            ForEach([0xFF5F57, 0xFEBC2E, 0x28C840] as [UInt32], id: \.self) { hue in
                Circle().fill(Palette.rgb(hue)).frame(width: 14, height: 14)
            }
        }
        .padding(.leading, 12)
        .accessibilityHidden(true)
    }
}

struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
    private final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
    }
}

/// When scroll bars are set to always show (or a mouse is connected), AppKit draws a full-height track
/// beside every scroll area, even short text. Attached to a scroll area, this hides its scroll bars until
/// the content overflows and then draws only the knob, as the Windows version does.
struct SlimScrollBars: NSViewRepresentable {
    /// Inside the content of a ScrollView (see SlimScrollView), or beside the scroll view of a TextEditor.
    var inContent = false
    /// When set, room kept free at the right of the content whatever the scroll bar style, with the scroll bar at the
    /// scroll view's right edge over it (see fit). A text view that reaches past its card uses this to keep the text in
    /// the card while its scroll bar sits in the window margin, in line with the results' scroll bar.
    var trailingInset: CGFloat? = nil
    /// With trailingInset: told the width a SwiftUI ScrollView takes from its content for a legacy scroll bar, which
    /// SlimScrollView then adds to its own width so its content keeps the width it has with overlay scroll bars.
    var widen: ((CGFloat) -> Void)? = nil

    func makeNSView(context: Context) -> Finder { Finder() }
    func updateNSView(_ nsView: Finder, context: Context) {
        nsView.inContent = inContent; nsView.trailingInset = trailingInset; nsView.widen = widen; nsView.apply()
    }

    final class Finder: NSView {
        var inContent = false
        var trailingInset: CGFloat?
        var widen: ((CGFloat) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        /// The scroll view is a sibling of this view, so look in the nearest ancestors that contain one.
        func apply() {
            Task { @MainActor [weak self] in
                if self?.inContent == true {
                    if let view = self?.enclosingScrollView { SlimScrollBars.configure(view, trailingInset: self?.trailingInset, widen: self?.widen) }
                    return
                }
                var node = self?.superview
                for _ in 0..<6 {
                    guard let current = node else { return }
                    let found = SlimScrollBars.scrollViews(in: current)
                    if !found.isEmpty {
                        let inset = self?.trailingInset
                        found.forEach { SlimScrollBars.configure($0, trailingInset: inset) }
                        return
                    }
                    node = current.superview
                }
            }
        }
    }

    static func scrollViews(in view: NSView) -> [NSScrollView] {
        let nested = view.subviews.flatMap(scrollViews)
        return (view as? NSScrollView).map { [$0] + nested } ?? nested
    }

    static func configure(_ view: NSScrollView, trailingInset: CGFloat? = nil, widen: ((CGFloat) -> Void)? = nil) {
        var changed = false
        if let trailingInset {
            Fitter.attach(to: view, inset: trailingInset, widen: widen)
            changed = fit(view, trailingInset, widened: widen != nil) || changed
        }
        if view.hasVerticalScroller, !(view.verticalScroller is Scroller) {
            view.verticalScroller = Scroller(replacing: view.verticalScroller, frame: NSRect(x: 0, y: 0, width: 15, height: 100))
            changed = true
        }
        if view.hasHorizontalScroller, !(view.horizontalScroller is Scroller) {
            view.horizontalScroller = Scroller(replacing: view.horizontalScroller, frame: NSRect(x: 0, y: 0, width: 100, height: 15))
            changed = true
        }
        if !view.autohidesScrollers { view.autohidesScrollers = true; changed = true }
        if changed { view.tile(); view.reflectScrolledClipView(view.contentView) }
    }

    /// Keeps `inset` points free at the right of the content whatever the scroll bar style, with the vertical scroll
    /// bar at the scroll view's right edge, drawn over that free room instead of taking width from the content (a
    /// legacy scroll bar otherwise would, and only while it shows). Content with its own right margin uses 0.
    @discardableResult
    static func fit(_ view: NSScrollView, _ inset: CGFloat, widened: Bool) -> Bool {
        var changed = false
        if view.hasVerticalScroller, !(view.verticalScroller is GutterScroller) {
            view.verticalScroller = GutterScroller(replacing: view.verticalScroller, frame: NSRect(x: 0, y: 0, width: 15, height: 100))
            changed = true
        }
        // A content inset moves the scroll bar in by as much; the scroller inset puts it back at the edge, or as far in
        // from it as the scroll view was widened past it.
        let bar = -inset + (widened ? kept(view, inset) : 0)
        if view.contentInsets.right != inset || view.scrollerInsets.right != bar || view.automaticallyAdjustsContentInsets {
            view.automaticallyAdjustsContentInsets = false
            view.contentInsets = NSEdgeInsets(top: view.contentInsets.top, left: 0, bottom: view.contentInsets.bottom, right: inset)
            view.scrollerInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: bar)
            changed = true
        }
        return changed
    }

    /// The width the scroll view's owner keeps from its document beyond the content inset: a SwiftUI ScrollView's room
    /// for a legacy scroll bar.
    static func kept(_ view: NSScrollView, _ inset: CGFloat) -> CGFloat {
        guard let document = view.documentView else { return 0 }
        return max(0, (view.bounds.width - document.frame.width - inset).rounded())
    }

    @MainActor private final class Fitter: NSObject {
        nonisolated(unsafe) private static var key: UInt8 = 0
        weak var view: NSScrollView?
        var inset: CGFloat = 0
        var widen: ((CGFloat) -> Void)?
        private var widened: CGFloat = 0
        private var watch: NSKeyValueObservation?
        private var pending = false

        static func attach(to view: NSScrollView, inset: CGFloat, widen: ((CGFloat) -> Void)?) {
            if let existing = objc_getAssociatedObject(view, &key) as? Fitter {
                existing.inset = inset; existing.widen = widen; existing.schedule(); return
            }
            let fitter = Fitter()
            fitter.view = view
            fitter.inset = inset
            fitter.widen = widen
            if let document = view.documentView, widen != nil {
                // SwiftUI sizes the document as the scroll bar style, the window and the scroll view's width change.
                document.postsFrameChangedNotifications = true
                NotificationCenter.default.addObserver(fitter, selector: #selector(changed), name: NSView.frameDidChangeNotification, object: document)
            }
            NotificationCenter.default.addObserver(fitter, selector: #selector(changed), name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
            // SwiftUI resets the scroller inset of a TextEditor's scroll view as it updates it.
            fitter.watch = view.observe(\.scrollerInsets) { [weak fitter] _, _ in
                MainActor.assumeIsolated { fitter?.schedule() }
            }
            objc_setAssociatedObject(view, &key, fitter, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            fitter.schedule()
        }

        @objc private func changed(_ note: Notification) { schedule() }

        /// Refits after the current update, once, however many changes it made.
        func schedule() {
            guard !pending else { return }
            pending = true
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.pending = false
                    guard let view = self.view else { return }
                    if let widen = self.widen {
                        let kept = SlimScrollBars.kept(view, self.inset)
                        if kept != self.widened { self.widened = kept; widen(kept) }
                    }
                    if SlimScrollBars.fit(view, self.inset, widened: self.widen != nil) { view.tile(); view.reflectScrolledClipView(view.contentView) }
                }
            }
        }
    }

    /// A legacy scroll bar that the scroll view lays out as taking no width, then draws at its usual width over the
    /// right edge of the content.
    final class GutterScroller: Scroller {
        override class func scrollerWidth(for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style) -> CGFloat {
            scrollerStyle == .legacy ? 0 : super.scrollerWidth(for: controlSize, scrollerStyle: scrollerStyle)
        }

        override var frame: NSRect {
            get { super.frame }
            set {
                var rect = newValue
                if scrollerStyle == .legacy {
                    let width = Scroller.scrollerWidth(for: controlSize, scrollerStyle: .legacy)
                    if rect.width < width { rect.origin.x = rect.maxX - width; rect.size.width = width }
                }
                super.frame = rect
            }
        }
    }
    /// Draws no track with legacy scroll bars; overlay scroll bars keep the system look.
    class Scroller: NSScroller {
        override class var isCompatibleWithOverlayScrollers: Bool { true }

        convenience init(replacing old: NSScroller?, frame: NSRect) {
            self.init(frame: frame)
            if let old { scrollerStyle = old.scrollerStyle; controlSize = old.controlSize; knobStyle = old.knobStyle }
        }

        override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
            if scrollerStyle == .overlay { super.drawKnobSlot(in: slotRect, highlight: flag) }
        }
    }
}

/// A ScrollView whose scroll bars are SlimScrollBars. The content is a single view.
struct SlimScrollView<Content: View>: View {
    var axes: Axis.Set = .vertical
    /// See SlimScrollBars.trailingInset; 0 for content that keeps its own right margin for the scroll bar.
    var trailingInset: CGFloat? = nil
    @ViewBuilder var content: Content
    @ViewState private var widened: CGFloat = 0

    init(_ axes: Axis.Set = .vertical, trailingInset: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        self.axes = axes
        self.trailingInset = trailingInset
        self.content = content()
    }

    var body: some View {
        // With a legacy scroll bar the scroll view reaches past its slot by the bar's width, so its content keeps its
        // width and the bar, drawn back inside the slot, covers only the content's own right margin.
        ScrollView(axes) {
            content.background(SlimScrollBars(inContent: true, trailingInset: trailingInset,
                                              widen: trailingInset == nil ? nil : { widened = $0 }))
        }
        .padding(.trailing, -widened)
    }
}

struct KeyLabel: View {
    @Environment(\.colorScheme) private var scheme
    let label: String
    var width: CGFloat = 52

    var body: some View {
        let p = Palette(scheme)
        Text(label).font(.ht(11))
            .foregroundStyle(p.muted).frame(width: width, height: 22)
            .background(p.alt, in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(p.stroke) }
    }
}

struct SelectField<Value: Hashable>: View {
    @Environment(\.colorScheme) private var scheme
    @Binding var value: Value
    let items: [(Value, String)]
    var height: CGFloat = 34
    @ViewState private var opened = false

    var body: some View {
        let p = Palette(scheme)
        Button { opened.toggle() } label: {
            HStack {
                Text(items.first { $0.0 == value }?.1 ?? "").lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "chevron.down").font(.ht(8)).foregroundStyle(p.muted)
            }
            .font(.ht(13))
            .padding(.horizontal, 12)
            .frame(height: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(p.field, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(opened ? p.accent : p.strong).allowsHitTesting(false) }
        .accessibilityAddTraits(.isButton)
        .popover(isPresented: $opened, arrowEdge: .bottom) {
            SlimScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(items, id: \.0) { item in
                        Button {
                            value = item.0
                            opened = false
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark").opacity(value == item.0 ? 1 : 0)
                                Text(item.1)
                                Spacer(minLength: 4)
                            }.font(.ht(13)).padding(.horizontal, 9).frame(minHeight: 25)
                                .contentShape(Rectangle())
                        }.buttonStyle(HTButtonStyle(kind: value == item.0 ? .selected : .plain))
                    }
                }.padding(5)
            }
            .frame(minWidth: 150, idealWidth: 235, maxWidth: 420)
            .frame(height: min(CGFloat(items.count * 27 + 10), 330))
            .background(p.surface)
        }
    }
}

struct HTSwitch: ToggleStyle {
    @Environment(\.colorScheme) private var scheme
    func makeBody(configuration: Configuration) -> some View {
        let p = Palette(scheme)
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 9) {
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule().fill(configuration.isOn ? p.accent : p.field)
                    Capsule().strokeBorder(configuration.isOn ? p.accent : p.faint)
                    Circle().fill(configuration.isOn ? .white : p.muted)
                        .frame(width: 13, height: 13).padding(.horizontal, 4)
                }.frame(width: 40, height: 20)
                configuration.label.font(.ht(13))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? "开启" : "关闭")
    }
}

extension View {
    func card(_ p: Palette, radius: CGFloat = 13, shadow: Bool = false, failed: Bool = false) -> some View {
        background {
            RoundedRectangle(cornerRadius: radius)
                .fill(failed ? p.dangerSoft : p.surface)
                .shadow(color: .black.opacity(shadow ? (p.dark ? 0.18 : 0.06) : 0), radius: 4, y: 2)
        }
        .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(failed ? p.dangerStroke : p.stroke).allowsHitTesting(false) }
    }

    func pointCursor(_ enabled: Bool = true) -> some View { modifier(PointCursor(enabled: enabled)) }
}

private struct PointCursor: ViewModifier {
    let enabled: Bool
    @ViewState private var entered = false
    func body(content: Content) -> some View {
        content.onHover { inside in
            if inside && enabled && !entered { NSCursor.pointingHand.push(); entered = true }
            if !inside { reset() }
        }
        .onChange(of: enabled) { _, active in if !active { reset() } }
        .onDisappear { reset() }
    }

    private func reset() {
        if entered { NSCursor.pop(); entered = false }
    }
}
