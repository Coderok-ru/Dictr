import AppKit
import SwiftUI

/// Монохромная палитра настроек Dictator (`SettingsMono` + `DictatorLoomTheme`).
enum DictrTheme {
    private static func dynamic(light: UInt32, dark: UInt32, alpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light, alpha: alpha)
        })
    }

    static let text = dynamic(light: 0x000000, dark: 0xffffff)
    static let secondary = dynamic(light: 0x7a7a7a, dark: 0x8a8a8a)
    static let groupedBackground = dynamic(light: 0xf3f3f3, dark: 0x000000)
    static let card = dynamic(light: 0xffffff, dark: 0x121212)
    static let surface = dynamic(light: 0xefefef, dark: 0x1f1f1f)
    static let separator = dynamic(light: 0xe3e3e3, dark: 0x262626)
    static let accent = dynamic(light: 0x000000, dark: 0x9a9a9a)
    static let accentText = dynamic(light: 0xffffff, dark: 0x000000)

    static let red = Color(nsColor: .systemRed)
    static let green = Color(nsColor: .systemGreen)
    static let gray = Color(nsColor: .systemGray)

    static let pageInset: CGFloat = 20
    static let pageMaxWidth: CGFloat = 720
    static let cardRadius: CGFloat = 10
    static let rowPadH: CGFloat = 14
    static let rowPadV: CGFloat = 11
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xff) / 255,
            green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255,
            alpha: alpha
        )
    }
}

extension Font {
    static let dictrTitle = Font.system(size: 22, weight: .bold)
    static let dictrBody = Font.system(size: 13)
    static let dictrCallout = Font.system(size: 11.5)
    static let dictrSubheadline = Font.system(size: 12.5, weight: .medium)
    static let dictrCaption = Font.system(size: 13, weight: .medium)
    static let dictrFootnote = Font.system(size: 12)
}

/// Плитка 26×26 с символом SF, как `RowIcon` в Dictator (монохромный режим).
struct IconTile: View {
    let symbol: String
    var size: CGFloat = 26
    var selected = false

    var body: some View {
        RoundedRectangle(cornerRadius: size * 7 / 26, style: .continuous)
            .fill(selected ? Color.white.opacity(0.12) : DictrTheme.text.opacity(0.1))
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: size / 2, weight: .semibold))
                    .foregroundStyle(selected ? DictrTheme.accentText : DictrTheme.text)
            }
            .frame(width: size, height: size)
    }
}

struct StatusDot: View {
    let color: Color
    var busy = false

    var body: some View {
        ZStack {
            if busy {
                Circle().fill(color.opacity(0.28)).frame(width: 12, height: 12)
            }
            Circle().fill(color).frame(width: 8, height: 8)
        }
        .frame(width: 12, height: 12)
    }
}

struct SettingsPage<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .padding(.horizontal, DictrTheme.pageInset)
            .padding(.bottom, 28)
            .frame(maxWidth: DictrTheme.pageMaxWidth + DictrTheme.pageInset * 2, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(DictrTheme.groupedBackground)
    }
}

struct PageHeader: View {
    var icon: String?
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                if let icon {
                    IconTile(symbol: icon, size: 28)
                }
                Text(title).font(.dictrTitle).foregroundStyle(DictrTheme.text)
                Spacer()
            }
            if let subtitle {
                Text(subtitle).font(.dictrBody).foregroundStyle(DictrTheme.secondary)
            }
        }
        .padding(.top, 28)
        .padding(.bottom, 14)
    }
}

struct SectionCaption: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.dictrCaption)
            .foregroundStyle(DictrTheme.text)
            .padding(.top, 16)
            .padding(.bottom, 6)
            .padding(.horizontal, 4)
    }
}

struct SectionNote: View {
    let text: String
    var color: Color = DictrTheme.secondary

    var body: some View {
        Text(text)
            .font(.dictrFootnote)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 6)
            .padding(.horizontal, 4)
    }
}

struct SettingsCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DictrTheme.card, in: RoundedRectangle(cornerRadius: DictrTheme.cardRadius, style: .continuous))
    }
}

struct RowDivider: View {
    var inset: CGFloat = 52

    var body: some View {
        Rectangle()
            .fill(DictrTheme.separator)
            .frame(height: 1)
            .padding(.leading, inset)
    }
}

struct SettingsRow<Accessory: View>: View {
    var icon: String?
    let title: String
    var subtitle: String?
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 12) {
            if let icon {
                IconTile(symbol: icon)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.dictrBody).foregroundStyle(DictrTheme.text)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.dictrCallout)
                        .foregroundStyle(DictrTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            accessory
        }
        .padding(.horizontal, DictrTheme.rowPadH)
        .padding(.vertical, DictrTheme.rowPadV)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

extension SettingsRow where Accessory == EmptyView {
    init(icon: String? = nil, title: String, subtitle: String? = nil) {
        self.init(icon: icon, title: title, subtitle: subtitle) { EmptyView() }
    }
}

/// Кнопка-«пилюля» как `SecondaryButton` / `PrimaryButton` в Dictator.
struct PillButtonStyle: ButtonStyle {
    var primary = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.dictrSubheadline)
            .foregroundStyle(primary ? DictrTheme.accentText : DictrTheme.text)
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
            .frame(minHeight: 26)
            .background(primary ? DictrTheme.accent : DictrTheme.surface, in: Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Capsule())
    }
}

struct KeycapPill: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.dictrSubheadline)
            .foregroundStyle(DictrTheme.text)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .frame(minHeight: 26)
            .background(DictrTheme.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

/// Выпадающий список в виде «пилюли» со стрелкой, как `MenuButton` в Dictator.
struct MenuPill<Value: Hashable>: View {
    let title: String
    let options: [(value: Value, title: String)]
    @Binding var selection: Value

    var body: some View {
        Menu {
            ForEach(options, id: \.value) { option in
                Button {
                    selection = option.value
                } label: {
                    if option.value == selection {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(title).font(.dictrSubheadline).foregroundStyle(DictrTheme.text).lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(DictrTheme.secondary)
            }
            .padding(.leading, 14)
            .padding(.trailing, 12)
            .padding(.vertical, 5)
            .frame(minHeight: 26)
            .background(DictrTheme.surface, in: Capsule())
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
    }
}

struct DictrToggle: View {
    @Binding var isOn: Bool

    var body: some View {
        Toggle("", isOn: $isOn)
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .tint(DictrTheme.accent)
    }
}
