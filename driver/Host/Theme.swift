// Kiyo Studio look: dark panels, neon green accents, cut corners. Unofficial, not affiliated with Razer.
import SwiftUI

enum Theme {
    static let canvas = Color(hex: 0x090B0A)
    static let surface = Color(hex: 0x0E1210)
    static let raised = Color(hex: 0x141A16)
    static let border = Color(hex: 0x202922)
    static let neon = Color(hex: 0x44D62C)
    static let glow = Color(hex: 0xA4FF94)
    static let text = Color(hex: 0xF1F7F2)
    static let secondary = Color(hex: 0x8E9B91)
    static let danger = Color(hex: 0xFF4655)
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }
}

/// The one chip/button shape on Mac and Windows: top-left and bottom-right corners cut at 45 degrees
/// (Windows `angular()` in kiyo-studio.cpp draws the same 6-point polygon). Every chip uses it.
struct ChamferedRect: Shape {
    var cut: CGFloat = 8

    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: cut, y: 0))
            path.addLine(to: CGPoint(x: rect.maxX, y: 0))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - cut))
            path.addLine(to: CGPoint(x: rect.maxX - cut, y: rect.maxY))
            path.addLine(to: CGPoint(x: 0, y: rect.maxY))
            path.addLine(to: CGPoint(x: 0, y: cut))
            path.closeSubpath()
        }
    }
}

/// Chip colors from the Windows app: tinted fill, 1 px border in the full accent color.
enum ChipTone {
    static let onFill = Color(hex: 0x10220C)      // ON (neon)
    static let offFill = Color(hex: 0x2A0E11)     // OFF (danger)
    static let effectFill = Color(hex: 0x14240F)  // effect chips (glow)
    static let plateFill = Color(hex: 0x0B0F0C)   // badges on the video
}

extension View {
    /// Cut-corner chip: fill, clip and 1 px border share one ChamferedRect, as `angular()` on Windows.
    func chamferChip(_ line: Color, fill: Color = .clear, cut: CGFloat = 5, lineWidth: CGFloat = 1) -> some View {
        background(ChamferedRect(cut: cut).fill(fill))
            .clipShape(ChamferedRect(cut: cut))
            .overlay(ChamferedRect(cut: cut).stroke(line, lineWidth: lineWidth))
    }
}

struct GridTexture: View {
    var body: some View {
        Canvas { context, size in
            let step: CGFloat = 28
            var path = Path()
            stride(from: 0, through: size.width, by: step).forEach {
                path.move(to: CGPoint(x: $0, y: 0))
                path.addLine(to: CGPoint(x: $0, y: size.height))
            }
            stride(from: 0, through: size.height, by: step).forEach {
                path.move(to: CGPoint(x: 0, y: $0))
                path.addLine(to: CGPoint(x: size.width, y: $0))
            }
            context.stroke(path, with: .color(Theme.neon.opacity(0.035)), lineWidth: 1)
        }
        .allowsHitTesting(false)
    }
}

struct Card<Content: View>: View {
    let active: Bool
    @ViewBuilder let content: Content

    init(active: Bool = false, @ViewBuilder content: () -> Content) {
        self.active = active
        self.content = content()
    }

    var body: some View {
        content
            .padding(12)
            .background(ChamferedRect().fill(Theme.raised))
            .overlay(
                ChamferedRect().stroke(
                    active ? Theme.neon : Theme.border,
                    lineWidth: active ? 1.5 : 1
                )
            )
            .shadow(color: active ? Theme.neon.opacity(0.2) : .clear, radius: 9)
    }
}

struct SectionHeader: View {
    let title: String
    var trailing: String?

    var body: some View {
        HStack {
            Text(title.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.8)
                .foregroundStyle(Theme.secondary)
            Spacer()
            if let trailing {
                Text(trailing.uppercased())
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(Theme.neon)
            }
        }
    }
}

struct NeonSlider: View {
    let title: String
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...100
    var unit = "%"
    var displayValue: String? = nil

    var body: some View {
        VStack(spacing: 7) {
            HStack {
                Text(title.uppercased())
                    .font(.system(size: 10, weight: .medium))
                    .tracking(1)
                    .foregroundStyle(Theme.secondary)
                Spacer()
                Text(displayValue ?? "\(Int(value.rounded()))\(unit)")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(Theme.text)
            }
            Slider(value: $value, in: range)
                .tint(Theme.neon)
        }
    }
}

struct ChipPicker: View {
    let items: [String]
    @Binding var selection: String

    var body: some View {
        FlowLayout(spacing: 7) {
            ForEach(items, id: \.self) { item in
                Button {
                    selection = item
                } label: {
                    Text(item.uppercased())
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.8)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .foregroundStyle(selection == item ? Theme.canvas : Theme.secondary)
                        .background(
                            ChamferedRect(cut: 5)
                                .fill(selection == item ? Theme.neon : Theme.raised)
                        )
                        .overlay(
                            ChamferedRect(cut: 5)
                                .stroke(selection == item ? Theme.neon : Theme.border)
                        )
                        .shadow(
                            color: selection == item ? Theme.neon.opacity(0.24) : .clear,
                            radius: 7
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct ToggleRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool
    /// Pin id (see StudioModel.fxPins). Set it and right-click on the row offers "Pin to screen".
    var pin: String? = nil
    var icon = "switch.2"

    var body: some View {
        if let pin { row.pinMenu(pin, String(pin.dropFirst(3)), icon) } else { row }
    }

    var row: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title.uppercased())
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(Theme.text)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.secondary)
                }
            }
            Spacer()
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(Theme.neon)
        }
        .padding(.vertical, 3)
    }
}

struct TabBar: View {
    let items: [String]
    @Binding var selection: String

    var body: some View {
        HStack(spacing: 3) {
            ForEach(items, id: \.self) { item in
                Button {
                    selection = item
                } label: {
                    VStack(spacing: 8) {
                        Text(item)
                            .font(.system(size: 11, weight: .bold))
                            .tracking(1.3)
                        Rectangle()
                            .fill(selection == item ? Theme.neon : .clear)
                            .frame(height: 2)
                            .shadow(color: Theme.neon, radius: selection == item ? 5 : 0)
                    }
                    .foregroundStyle(selection == item ? Theme.text : Theme.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 11)
                    .background(selection == item ? Theme.neon.opacity(0.06) : .clear)
                }
                .buttonStyle(.plain)
            }
        }
        .background(Theme.surface)
        .overlay(Rectangle().fill(Theme.border).frame(height: 1), alignment: .bottom)
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        arrange(width: proposal.width ?? 320, subviews: subviews).size
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let result = arrange(width: bounds.width, subviews: subviews)
        for (index, point) in result.points.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y),
                proposal: .unspecified
            )
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews)
        -> (size: CGSize, points: [CGPoint]) {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var points: [CGPoint] = []

        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (CGSize(width: width, height: y + rowHeight), points)
    }
}

struct OutlineButtonStyle: ButtonStyle {
    var color: Color = Theme.neon
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 9, weight: .bold))
            .tracking(1)
            .foregroundStyle(color)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(configuration.isPressed ? color.opacity(0.16) : .clear)
            .overlay(ChamferedRect(cut: 5).stroke(color.opacity(0.65)))
            .contentShape(Rectangle())
    }
}

func statusPill(_ label: String, active: Bool) -> some View {
    Text(label)
        .font(.system(size: 9, weight: .bold, design: .monospaced))
        .foregroundStyle(active ? Theme.neon : Theme.danger)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .chamferChip(active ? Theme.neon : Theme.danger, fill: active ? ChipTone.onFill : ChipTone.offFill)
}

var liveTag: some View {
    HStack(spacing: 6) {
        Circle().fill(.white).frame(width: 5, height: 5)
        Text("LIVE").font(.system(size: 10, weight: .black)).tracking(1)
    }
    .padding(.horizontal, 10).padding(.vertical, 6)
    .foregroundStyle(.white).chamferChip(Theme.danger, fill: Theme.danger)
    .shadow(color: Theme.danger.opacity(0.45), radius: 8)
}

func hudLabel(_ text: String) -> some View {
    Text(text)
        .font(.system(size: 10, weight: .medium, design: .monospaced))
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(Theme.canvas.opacity(0.75))
        .overlay(ChamferedRect(cut: 4).stroke(Theme.border))
}

func effectChip(_ text: String) -> some View {
    Text(text)
        .font(.system(size: 9, weight: .bold, design: .monospaced))
        .foregroundStyle(Theme.neon)
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(Theme.canvas.opacity(0.8))
        .overlay(ChamferedRect(cut: 4).stroke(Theme.neon.opacity(0.6)))
}

/// Sub-tabs inside a main tab: swap left and right (‹ ›, the chips, or the arrow keys) instead of scrolling down.
struct SubTabBar: View {
    let items: [String]
    @Binding var selection: String

    private func step(_ d: Int) {
        guard let i = items.firstIndex(of: selection) ?? items.indices.first else { return }
        selection = items[(i + d + items.count) % items.count]
    }

    private func arrow(_ name: String, _ d: Int) -> some View {
        Button { step(d) } label: {
            Image(systemName: name).font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.secondary)
                .frame(width: 18, height: 26).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                arrow("chevron.left", -1).keyboardShortcut(.leftArrow, modifiers: [.command])
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(items, id: \.self) { item in
                                let on = selection == item
                                Button { selection = item } label: {
                                    Text(item).font(.system(size: 10, weight: .bold)).tracking(1)
                                        .lineLimit(1).fixedSize()
                                        .padding(.horizontal, 10).padding(.vertical, 7)
                                        .frame(minWidth: 62)
                                        .foregroundStyle(on ? Theme.neon : Theme.secondary)
                                        .background(ChamferedRect(cut: 5).fill(Theme.raised))
                                        .overlay(ChamferedRect(cut: 5).stroke(on ? Theme.neon : Theme.border, lineWidth: on ? 1.5 : 1))
                                        .shadow(color: on ? Theme.neon.opacity(0.25) : .clear, radius: 6)
                                }.buttonStyle(.plain).id(item)
                                .accessibilityAddTraits(on ? .isSelected : [])
                            }
                        }.padding(.vertical, 2)
                    }
                    .onChange(of: selection) { s in withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(s, anchor: .center) } }
                }
                arrow("chevron.right", 1).keyboardShortcut(.rightArrow, modifiers: [.command])
            }
            HStack(spacing: 4) {
                ForEach(items, id: \.self) { item in
                    Rectangle().fill(selection == item ? Theme.neon : Theme.border).frame(width: 5, height: 5)
                }
            }
        }
    }
}
