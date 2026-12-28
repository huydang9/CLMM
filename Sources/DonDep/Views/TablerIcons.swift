import SwiftUI

/// Tabler Icons (tabler.io/icons, MIT; the font and its licence are in Resources/Fonts), drawn from the bundled
/// `tabler-icons` font. The app keeps naming its icons with SF Symbol names; this table gives each the Tabler icon used
/// in its place (the Tabler name is in the comment). Generated from the code points in Tabler's webfont stylesheet.
enum TablerIcons {
    static let glyphs: [String: Character] = [
        "ant": "\u{ea48}", // bug
        "app": "\u{efe6}", // app-window
        "app.badge.checkmark": "\u{efe6}", // app-window
        "applescript": "\u{f2da}", // script
        "archivebox": "\u{ea0b}", // archive
        "archivebox.fill": "\u{fa82}", // archive-filled
        "arrow.clockwise.circle": "\u{eb13}", // refresh
        "arrow.clockwise.circle.fill": "\u{eb13}", // refresh
        "arrow.down.circle.dotted": "\u{f6f9}", // circle-arrow-down
        "arrow.down.circle.fill": "\u{f6f4}", // circle-arrow-down-filled
        "arrow.down.doc.fill": "\u{ea9d}", // file-download
        "arrow.up.doc.fill": "\u{ec91}", // file-upload
        "arrow.uturn.backward": "\u{eb77}", // arrow-back-up
        "arrow.uturn.backward.circle.fill": "\u{eb77}", // arrow-back-up
        "arrowtriangle.left.fill": "\u{fb2b}", // caret-left-filled
        "bell.badge": "\u{ed07}", // bell-ringing
        "bell.badge.fill": "\u{f725}", // bell-ringing-filled
        "bell.slash.fill": "\u{ece9}", // bell-off
        "brain.head.profile": "\u{f59f}", // brain
        "bubble.left.and.bubble.right.fill": "\u{eb6c}", // messages
        "bubbles.and.sparkles.fill": "\u{f50b}", // spray
        "calendar": "\u{ea53}", // calendar
        "calendar.badge.clock": "\u{ee21}", // calendar-time
        "car": "\u{ebbb}", // car
        "chart.pie.fill": "\u{ea5d}", // chart-pie
        "checkmark": "\u{ea5e}", // check
        "checkmark.circle": "\u{ea67}", // circle-check
        "checkmark.circle.fill": "\u{f704}", // circle-check-filled
        "checkmark.seal.fill": "\u{f746}", // rosette-discount-check-filled
        "checkmark.shield.fill": "\u{f761}", // shield-check-filled
        "chevron.compact.right": "\u{ea61}", // chevron-right
        "chevron.left": "\u{ea60}", // chevron-left
        "chevron.left.forwardslash.chevron.right": "\u{ea77}", // code
        "chevron.right": "\u{ea61}", // chevron-right
        "circle.fill": "\u{f671}", // circle-filled
        "circle.hexagongrid.fill": "\u{f09d}", // hexagons
        "clock.arrow.circlepath": "\u{ebea}", // history
        "clock.badge.exclamationmark": "\u{f847}", // clock-exclamation
        "cloud": "\u{ea76}", // cloud
        "cpu": "\u{ef8e}", // cpu
        "cube.box.fill": "\u{eaff}", // package
        "cube.fill": "\u{ea45}", // box
        "cup.and.saucer.fill": "\u{ef0e}", // coffee
        "doc": "\u{eaa4}", // file
        "doc.badge.gearshape.fill": "\u{f029}", // file-settings
        "doc.fill": "\u{f747}", // file-filled
        "doc.on.clipboard.fill": "\u{ea6f}", // clipboard
        "doc.on.doc.fill": "\u{edef}", // files
        "doc.plaintext.fill": "\u{eaa2}", // file-text
        "doc.text": "\u{eaa2}", // file-text
        "doc.text.magnifyingglass": "\u{ed5d}", // file-search
        "eject.fill": "\u{f68f}", // player-eject-filled
        "ellipsis": "\u{ea95}", // dots
        "ellipsis.circle.fill": "\u{ea91}", // dots-circle-horizontal
        "equal": "\u{ee87}", // equal
        "equal.square.fill": "\u{ee87}", // equal
        "exclamationmark.bubble.fill": "\u{ec9b}", // message-report
        "exclamationmark.triangle.fill": "\u{f6f0}", // alert-triangle-filled
        "externaldrive.badge.exclamationmark": "\u{f07c}", // server-2
        "eye": "\u{ea9a}", // eye
        "eye.slash": "\u{ecf0}", // eye-off
        "eye.slash.fill": "\u{ecf0}", // eye-off
        "face.smiling.inverse": "\u{eaf7}", // mood-smile
        "film": "\u{eafa}", // movie
        "fish": "\u{ef2b}", // fish
        "flame.fill": "\u{ec2c}", // flame
        "folder": "\u{eaad}", // folder
        "folder.badge.questionmark": "\u{f917}", // folder-question
        "folder.fill": "\u{f749}", // folder-filled
        "gamecontroller.fill": "\u{f1d2}", // device-gamepad-2
        "gauge.with.dots.needle.67percent": "\u{eab1}", // gauge
        "gearshape.2.fill": "\u{f5ac}", // settings-2
        "gearshape.fill": "\u{f69e}", // settings-filled
        "globe": "\u{eb54}", // world
        "hammer.fill": "\u{ef91}", // hammer
        "hand.raised.fill": "\u{ec2e}", // hand-stop
        "hourglass": "\u{ef93}", // hourglass
        "house.fill": "\u{102b3}", // home-filled
        "icloud": "\u{ea76}", // cloud
        "icloud.and.arrow.down": "\u{ea71}", // cloud-download
        "icloud.fill": "\u{f673}", // cloud-filled
        "icloud.slash": "\u{ed3e}", // cloud-off
        "icloud.slash.fill": "\u{ed3e}", // cloud-off
        "info": "\u{eac5}", // info-circle
        "info.circle": "\u{eac5}", // info-circle
        "info.circle.fill": "\u{f6d8}", // info-circle-filled
        "internaldrive": "\u{ea88}", // database
        "internaldrive.fill": "\u{ea88}", // database
        "ipad": "\u{f648}", // device-ipad
        "iphone": "\u{ea8a}", // device-mobile
        "iphone.slash": "\u{f062}", // device-mobile-off
        "ipodtouch": "\u{ea8a}", // device-mobile
        "key": "\u{eac7}", // key
        "line.3.horizontal.decrease.circle": "\u{eaa5}", // filter
        "list.bullet": "\u{eb6b}", // list
        "lock": "\u{eae2}", // lock
        "lock.fill": "\u{fe15}", // lock-filled
        "lock.shield": "\u{ed58}", // shield-lock
        "lock.shield.fill": "\u{f763}", // shield-lock-filled
        "magnifyingglass": "\u{eb1c}", // search
        "memorychip": "\u{f075}", // cpu-2
        "memorychip.fill": "\u{f075}", // cpu-2
        "menubar.rectangle": "\u{ead7}", // layout-navbar
        "message": "\u{eaef}", // message
        "minus": "\u{eaf2}", // minus
        "mountain.2.fill": "\u{ef97}", // mountain
        "music.note": "\u{eafc}", // music
        "number.square.fill": "\u{eabc}", // hash
        "opticaldiscdrive": "\u{ea90}", // disc
        "paperclip": "\u{eb02}", // paperclip
        "pause.circle.fill": "\u{f690}", // player-pause-filled
        "photo": "\u{eb0a}", // photo
        "photo.on.rectangle.angled": "\u{eb0a}", // photo
        "pin": "\u{ec9c}", // pin
        "pin.fill": "\u{f68d}", // pin-filled
        "play.fill": "\u{f691}", // player-play-filled
        "plus": "\u{eb0b}", // plus
        "restart": "\u{f3ae}", // reload
        "ruler.fill": "\u{eb1a}", // ruler
        "scope": "\u{ebd3}", // focus-2
        "seal": "\u{f599}", // rosette
        "server.rack": "\u{eb1f}", // server
        "shippingbox": "\u{eaff}", // package
        "shippingbox.and.arrow.backward.fill": "\u{f07a}", // package-export
        "shippingbox.fill": "\u{eaff}", // package
        "sparkles": "\u{f6d7}", // sparkles
        "square.filled.on.square": "\u{ea7a}", // copy
        "square.grid.2x2.fill": "\u{edba}", // layout-grid
        "square.stack": "\u{eef7}", // stack-2
        "square.stack.3d.down.right.fill": "\u{ef9d}", // stack-3
        "square.stack.3d.up.fill": "\u{ebb6}", // apps
        "swift": "\u{fa55}", // brand-swift
        "tablecells.fill": "\u{eba1}", // table
        "target": "\u{eb35}", // target
        "trash": "\u{eb41}", // trash
        "trash.fill": "\u{f783}", // trash-filled
        "video": "\u{ed22}", // video
        "waveform": "\u{ecd4}", // wave-sine
        "wrench.and.screwdriver.fill": "\u{eb40}", // tool
        "xmark": "\u{eb55}", // x
        "xmark.app.fill": "\u{eb2b}", // square-x
    ]

    /// The filled Tabler icon for each name that has one (some swapped for a close icon that does: Cleanup's spray
    /// becomes a droplet, Activity's history a clock). Names without one keep their outline icon, as do the two
    /// stacks, whose filled code points are Unicode noncharacters.
    static let filledGlyphs: [String: Character] = [
        "ant": "\u{fd01}", // bug-filled
        "app": "\u{f71a}", // app-window-filled
        "app.badge.checkmark": "\u{f71a}", // app-window-filled
        "archivebox": "\u{fa82}", // archive-filled
        "archivebox.fill": "\u{fa82}", // archive-filled
        "arrow.down.circle.dotted": "\u{f6f4}", // circle-arrow-down-filled
        "arrow.down.circle.fill": "\u{f6f4}", // circle-arrow-down-filled
        "arrow.down.doc.fill": "\u{1012a}", // file-download-filled
        "arrow.up.doc.fill": "\u{10192}", // file-upload-filled
        "arrowtriangle.left.fill": "\u{fb2b}", // caret-left-filled
        "bell.badge": "\u{f725}", // bell-ringing-filled
        "bell.badge.fill": "\u{f725}", // bell-ringing-filled
        "brain.head.profile": "\u{f66a}", // bulb-filled
        "bubble.left.and.bubble.right.fill": "\u{101d0}", // messages-filled
        "bubbles.and.sparkles.fill": "\u{ee80}", // droplet-filled
        "calendar": "\u{fb27}", // calendar-filled
        "calendar.badge.clock": "\u{fb27}", // calendar-filled
        "car": "\u{1004c}", // car-filled
        "chart.pie.fill": "\u{f670}", // chart-pie-filled
        "checkmark": "\u{101e6}", // check-filled
        "checkmark.circle": "\u{f704}", // circle-check-filled
        "checkmark.circle.fill": "\u{f704}", // circle-check-filled
        "checkmark.seal.fill": "\u{f746}", // rosette-discount-check-filled
        "checkmark.shield.fill": "\u{f761}", // shield-check-filled
        "chevron.compact.right": "\u{101e4}", // chevron-right-filled
        "chevron.left.forwardslash.chevron.right": "\u{10170}", // file-code-filled
        "chevron.right": "\u{101e4}", // chevron-right-filled
        "circle.fill": "\u{f671}", // circle-filled
        "circle.hexagongrid.fill": "\u{f67d}", // hexagon-filled
        "clock.arrow.circlepath": "\u{f73a}", // clock-filled
        "cloud": "\u{f673}", // cloud-filled
        "cube.box.fill": "\u{104ab}", // package-filled
        "cube.fill": "\u{10542}", // box-filled
        "doc": "\u{f747}", // file-filled
        "doc.badge.gearshape.fill": "\u{10196}", // file-settings-filled
        "doc.fill": "\u{f747}", // file-filled
        "doc.on.clipboard.fill": "\u{100cc}", // clipboard-filled
        "doc.on.doc.fill": "\u{10190}", // files-filled
        "doc.plaintext.fill": "\u{10114}", // file-text-filled
        "doc.text": "\u{10114}", // file-text-filled
        "doc.text.magnifyingglass": "\u{101cb}", // search-filled
        "eject.fill": "\u{f68f}", // player-eject-filled
        "ellipsis": "\u{101dd}", // dots-filled
        "ellipsis.circle.fill": "\u{1050e}", // dots-circle-horizontal-filled
        "exclamationmark.bubble.fill": "\u{fece}", // message-report-filled
        "exclamationmark.triangle.fill": "\u{f6f0}", // alert-triangle-filled
        "externaldrive.badge.exclamationmark": "\u{1046d}", // server-2-filled
        "eye": "\u{f679}", // eye-filled
        "face.smiling.inverse": "\u{f7f8}", // mood-smile-filled
        "film": "\u{104b7}", // movie-filled
        "flame.fill": "\u{100c6}", // flame-filled
        "folder": "\u{f749}", // folder-filled
        "folder.fill": "\u{f749}", // folder-filled
        "gamecontroller.fill": "\u{101df}", // device-gamepad-2-filled
        "gauge.with.dots.needle.67percent": "\u{fc2c}", // gauge-filled
        "gearshape.2.fill": "\u{1046b}", // settings-2-filled
        "gearshape.fill": "\u{f69e}", // settings-filled
        "globe": "\u{101c7}", // world-filled
        "hammer.fill": "\u{10442}", // tool-filled
        "hourglass": "\u{f756}", // hourglass-filled
        "house.fill": "\u{102b3}", // home-filled
        "icloud": "\u{f673}", // cloud-filled
        "icloud.fill": "\u{f673}", // cloud-filled
        "info": "\u{f6d8}", // info-circle-filled
        "info.circle": "\u{f6d8}", // info-circle-filled
        "info.circle.fill": "\u{f6d8}", // info-circle-filled
        "internaldrive": "\u{101e1}", // database-filled
        "internaldrive.fill": "\u{101e1}", // database-filled
        "ipad": "\u{10047}", // device-ipad-filled
        "iphone": "\u{fa39}", // device-mobile-filled
        "ipodtouch": "\u{fa39}", // device-mobile-filled
        "key": "\u{fe28}", // key-filled
        "line.3.horizontal.decrease.circle": "\u{fc27}", // filter-filled
        "list.bullet": "\u{101d2}", // list-filled
        "lock": "\u{fe15}", // lock-filled
        "lock.fill": "\u{fe15}", // lock-filled
        "lock.shield": "\u{f763}", // shield-lock-filled
        "lock.shield.fill": "\u{f763}", // shield-lock-filled
        "magnifyingglass": "\u{101cb}", // search-filled
        "menubar.rectangle": "\u{fc3a}", // layout-navbar-filled
        "message": "\u{fecd}", // message-filled
        "mountain.2.fill": "\u{1000a}", // mountain-filled
        "opticaldiscdrive": "\u{1003e}", // disc-filled
        "pause.circle.fill": "\u{f690}", // player-pause-filled
        "photo": "\u{fa4a}", // photo-filled
        "photo.on.rectangle.angled": "\u{fa4a}", // photo-filled
        "pin": "\u{f68d}", // pin-filled
        "pin.fill": "\u{f68d}", // pin-filled
        "play.fill": "\u{f691}", // player-play-filled
        "plus": "\u{101ce}", // plus-filled
        "ruler.fill": "\u{10472}", // ruler-filled
        "seal": "\u{f69d}", // rosette-filled
        "server.rack": "\u{1046c}", // server-filled
        "shippingbox": "\u{104ab}", // package-filled
        "shippingbox.fill": "\u{104ab}", // package-filled
        "sparkles": "\u{101b2}", // sparkles-filled
        "square.filled.on.square": "\u{101e2}", // copy-filled
        "square.grid.2x2.fill": "\u{fe1c}", // layout-grid-filled
        "square.stack.3d.up.fill": "\u{f6f1}", // apps-filled
        "tablecells.fill": "\u{f782}", // table-filled
        "target": "\u{10449}", // target-filled
        "trash": "\u{f783}", // trash-filled
        "trash.fill": "\u{f783}", // trash-filled
        "video": "\u{1009b}", // video-filled
        "wrench.and.screwdriver.fill": "\u{10442}", // tool-filled
        "xmark": "\u{101c6}", // x-filled
        "xmark.app.fill": "\u{fb41}", // square-x-filled
    ]

    /// `filled` picks the filled icon where Tabler has one (`View.tablerFilled()`), the outline icon otherwise.
    static func glyph(for name: String, filled: Bool = false) -> String? {
        (filled ? filledGlyphs[name] ?? glyphs[name] : glyphs[name]).map(String.init)
    }
}

/// An icon named as an SF Symbol, drawn as its Tabler icon in the size of the surrounding font (the app font falls back
/// to the Tabler font for its code points, `Font.app`). A name with no Tabler icon stays the SF Symbol.
struct TablerIcon: View {
    let name: String
    @Environment(\.font) private var font
    @Environment(\.tablerFilled) private var filled

    init(_ name: String) { self.name = name }

    var body: some View {
        if name == Sparkle2.name {
            // Newer than the bundled webfont: drawn from its SVG, in the box a font glyph of this size takes.
            Text(verbatim: "\u{f6d7}")
                .font(font ?? .app(13))
                .hidden()
                .overlay {
                    GeometryReader { proxy in
                        let side = min(proxy.size.width, proxy.size.height)
                        Group {
                            if filled {
                                Sparkle2(filled: true).fill(.foreground)
                            } else {
                                Sparkle2(filled: false)
                                    .stroke(.foreground, style: StrokeStyle(lineWidth: side / 12, lineCap: .round, lineJoin: .round))
                            }
                        }
                        .frame(width: side, height: side)
                        .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                    }
                }
                .accessibilityHidden(true)
        } else if let glyph = TablerIcons.glyph(for: name, filled: filled) {
            Text(verbatim: glyph)
                .font(font ?? .app(13))
                .accessibilityHidden(true)
        } else {
            Image(systemName: name)
        }
    }
}

extension Label where Title == Text, Icon == TablerIcon {
    /// A label whose icon is a Tabler icon (`TablerIcon`), named as an SF Symbol.
    init(_ titleKey: LocalizedStringKey, tabler name: String) {
        self.init { Text(titleKey) } icon: { TablerIcon(name) }
    }

    @_disfavoredOverload
    init<S: StringProtocol>(_ title: S, tabler name: String) {
        self.init { Text(title) } icon: { TablerIcon(name) }
    }
}

extension EnvironmentValues {
    /// Icons drawn filled: on a coloured or white tile, and in the sidebar. Everywhere else (fields, buttons, text) they
    /// stay outlined.
    @Entry var tablerFilled = false
}

extension View {
    /// Draws the Tabler icons inside filled, where Tabler has a filled version.
    func tablerFilled(_ filled: Bool = true) -> some View { environment(\.tablerFilled, filled) }
}

/// Tabler's sparkle-2 (MIT), Smart Scan's icon: newer than the bundled webfont (3.60.0), so drawn from the SVG paths of
/// @tabler/icons on its 24-point grid. `filled` is the filled icon; otherwise the outline, to be stroked 2 points wide.
struct Sparkle2: Shape {
    static let name = "sparkle2"
    var filled: Bool

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 24
        let origin = CGPoint(x: rect.midX - 12 * scale, y: rect.midY - 12 * scale)
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: origin.x + x * scale, y: origin.y + y * scale) }
        var path = Path()
        if filled {
            path.move(to: p(11.997, 2))
            path.addCurve(to: p(13.779, 3.221), control1: p(12.7863, 1.9995), control2: p(13.4945, 2.4847))
            path.addLine(to: p(15.429, 7.511))
            path.addCurve(to: p(16.488, 8.571), control1: p(15.6167, 7.9979), control2: p(16.0013, 8.3828))
            path.addLine(to: p(20.777, 10.22))
            path.addCurve(to: p(22.0015, 12), control1: p(21.5145, 10.5024), control2: p(22.0015, 11.2103))
            path.addCurve(to: p(20.777, 13.78), control1: p(22.0015, 12.7897), control2: p(21.5145, 13.4976))
            path.addLine(to: p(16.487, 15.43))
            path.addCurve(to: p(15.429, 16.487), control1: p(16.0006, 15.6167), control2: p(15.6161, 16.0008))
            path.addLine(to: p(13.78, 20.777))
            path.addCurve(to: p(12, 22.0015), control1: p(13.4976, 21.5145), control2: p(12.7897, 22.0015))
            path.addCurve(to: p(10.22, 20.777), control1: p(11.2103, 22.0015), control2: p(10.5024, 21.5145))
            path.addLine(to: p(8.57, 16.487))
            path.addCurve(to: p(7.513, 15.429), control1: p(8.3833, 16.0006), control2: p(7.9992, 15.6161))
            path.addLine(to: p(3.223, 13.78))
            path.addCurve(to: p(1.9985, 12), control1: p(2.4855, 13.4976), control2: p(1.9985, 12.7897))
            path.addCurve(to: p(3.223, 10.22), control1: p(1.9985, 11.2103), control2: p(2.4855, 10.5024))
            path.addLine(to: p(7.513, 8.57))
            path.addCurve(to: p(8.571, 7.513), control1: p(7.9994, 8.3833), control2: p(8.3839, 7.9992))
            path.addLine(to: p(10.222, 3.22))
            path.addCurve(to: p(11.997, 2), control1: p(10.5061, 2.4867), control2: p(11.2106, 2.0025))
            path.closeSubpath()
        } else {
            path.move(to: p(12, 3))
            path.addCurve(to: p(12.846, 3.581), control1: p(12.375, 3), control2: p(12.711, 3.231))
            path.addLine(to: p(14.496, 7.871))
            path.addCurve(to: p(16.128, 9.504), control1: p(14.7853, 8.6212), control2: p(15.378, 9.2142))
            path.addLine(to: p(20.419, 11.154))
            path.addCurve(to: p(21.0008, 12), control1: p(20.7694, 11.2883), control2: p(21.0008, 11.6247))
            path.addCurve(to: p(20.419, 12.846), control1: p(21.0008, 12.3753), control2: p(20.7694, 12.7117))
            path.addLine(to: p(16.129, 14.496))
            path.addCurve(to: p(14.496, 16.128), control1: p(15.3781, 14.7842), control2: p(14.7847, 15.3773))
            path.addLine(to: p(12.846, 20.419))
            path.addCurve(to: p(12, 21.0008), control1: p(12.7117, 20.7694), control2: p(12.3753, 21.0008))
            path.addCurve(to: p(11.154, 20.419), control1: p(11.6247, 21.0008), control2: p(11.2883, 20.7694))
            path.addLine(to: p(9.504, 16.129))
            path.addCurve(to: p(7.872, 14.496), control1: p(9.2158, 15.3781), control2: p(8.6227, 14.7847))
            path.addLine(to: p(3.581, 12.846))
            path.addCurve(to: p(2.9992, 12), control1: p(3.2306, 12.7117), control2: p(2.9992, 12.3753))
            path.addCurve(to: p(3.581, 11.154), control1: p(2.9992, 11.6247), control2: p(3.2306, 11.2883))
            path.addLine(to: p(7.871, 9.504))
            path.addCurve(to: p(9.504, 7.872), control1: p(8.6219, 9.2158), control2: p(9.2153, 8.6227))
            path.addLine(to: p(11.154, 3.581))
            path.addCurve(to: p(12, 3), control1: p(11.2895, 3.2316), control2: p(11.6253, 3.001))
            path.closeSubpath()
        }
        return path
    }
}
