import SwiftUI

/// Menu-bar dimensions remain independent from settings density.
public enum AetherLayout {
    public static let pageInset: CGFloat = 10
    public static let groupSpacing: CGFloat = 8
    public static let rowHeight: CGFloat = 28
    public static let panelInset: CGFloat = 10
    public static let panelWidth: CGFloat = 352
}

/// Settings-only metrics; changing these must not resize the menu-bar workspace.
public enum SettingsLayout {
    public static let pageInset: CGFloat = 18
    public static let groupSpacing: CGFloat = 14
    public static let rowHeight: CGFloat = 34
    public static let sidebarWidth: CGFloat = 172
    public static let defaultSize = CGSize(width: 860, height: 580)
    public static let minimumSize = CGSize(width: 760, height: 520)
}

/// Shared visual tokens for consistent surface, hairline, and radius language across Aether.
public enum AetherTheme {
    public static let cardRadius: CGFloat = 9
    public static let controlRadius: CGFloat = 6
    public static let pillRadius: CGFloat = 5
    public static let hairline = Color.primary.opacity(0.08)
    public static let cardBorder = Color.primary.opacity(0.09)
    public static let cardBackground = Color(nsColor: .controlBackgroundColor)
    public static let elevatedSurface = Color(nsColor: .textBackgroundColor)
    public static let subtleFill = Color.primary.opacity(0.045)
    public static let hoverFill = Color.primary.opacity(0.075)
    public static let selectedFill = Color.accentColor.opacity(0.14)
}

/// Elevated Bento card container used across Overview, Ports, Timer, and Workspaces.
public struct AetherCard<Content: View>: View {
    private let padding: CGFloat
    private let content: Content
    public init(padding: CGFloat = 10, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }
    public var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AetherTheme.cardBackground, in: RoundedRectangle(cornerRadius: AetherTheme.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AetherTheme.cardRadius, style: .continuous)
                    .strokeBorder(AetherTheme.cardBorder, lineWidth: 0.5)
            )
    }
}

/// Authentic macOS monospaced keyboard shortcut keycap pill.
public struct AetherKeycap: View {
    private let text: String
    public init(_ text: String) { self.text = text }
    public var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 2)
            .background(AetherTheme.subtleFill, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(AetherTheme.cardBorder, lineWidth: 0.5)
            )
    }
}

/// Unified compact search input with magnifying glass and clear button.
public struct AetherSearchField: View {
    private let placeholder: String
    @Binding private var text: String
    public init(_ placeholder: String, text: Binding<String>) {
        self.placeholder = placeholder
        self._text = text
    }
    public var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.tertiary)
            TextField(placeholder, text: $text)
                .font(.system(size: 12))
                .textFieldStyle(.plain)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("清除搜索")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(AetherTheme.cardBackground, in: RoundedRectangle(cornerRadius: AetherTheme.controlRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AetherTheme.controlRadius, style: .continuous)
                .strokeBorder(AetherTheme.cardBorder, lineWidth: 0.5)
        )
    }
}

/// Compact interactive icon button with subtle hover surface.
public struct AetherIconButton: View {
    private let systemName: String
    private let active: Bool
    private let tint: Color?
    private let helpText: String
    private let action: () -> Void
    @State private var hovered = false

    public init(_ systemName: String, active: Bool = false, tint: Color? = nil, help: String, action: @escaping () -> Void) {
        self.systemName = systemName
        self.active = active
        self.tint = tint
        self.helpText = help
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                .foregroundStyle(tint ?? (active ? Color.accentColor : Color.secondary))
                .frame(width: 24, height: 22)
                .background(
                    active
                        ? Color.accentColor.opacity(0.14)
                        : (hovered ? AetherTheme.hoverFill : Color.clear),
                    in: RoundedRectangle(cornerRadius: AetherTheme.pillRadius, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(helpText)
        .accessibilityLabel(helpText)
    }
}

/// Unified pill-segmented switcher with elevated active tab.
public struct AetherSegmentedBar<Option: Hashable & Identifiable>: View {
    private let options: [Option]
    @Binding private var selection: Option
    private let title: (Option) -> String
    private let icon: ((Option) -> String)?

    public init(_ options: [Option], selection: Binding<Option>, title: @escaping (Option) -> String, icon: ((Option) -> String)? = nil) {
        self.options = options
        self._selection = selection
        self.title = title
        self.icon = icon
    }

    public var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = selection == option
                Button {
                    withAnimation(.easeOut(duration: 0.14)) { selection = option }
                } label: {
                    HStack(spacing: 4) {
                        if let icon {
                            Image(systemName: icon(option))
                                .font(.system(size: 10.5, weight: isSelected ? .semibold : .regular))
                        }
                        Text(title(option))
                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .padding(.horizontal, 6)
                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    .background(
                        Group {
                            if isSelected {
                                RoundedRectangle(cornerRadius: AetherTheme.pillRadius, style: .continuous)
                                    .fill(AetherTheme.cardBackground)
                                    .shadow(color: Color.black.opacity(0.08), radius: 1.5, y: 0.5)
                            }
                        }
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(AetherTheme.subtleFill, in: RoundedRectangle(cornerRadius: AetherTheme.controlRadius + 1, style: .continuous))
    }
}

/// macOS Sequoia-style colored squircle icon badge for settings sidebar & Bento cards.
public struct SettingsIconBadge: View {
    private let systemName: String
    private let color: Color
    private let size: CGFloat
    public init(_ systemName: String, color: Color, size: CGFloat = 20) {
        self.systemName = systemName
        self.color = color
        self.size = size
    }
    public var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size * 0.54, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                LinearGradient(colors: [color.opacity(0.88), color], startPoint: .top, endPoint: .bottom),
                in: RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            )
    }
}

/// Shared compact status pill used across settings and workspaces.
public struct StatusPill: View {
    private let text: String
    private let color: Color
    private let icon: String?
    public init(_ text: String, color: Color = .secondary, icon: String? = nil) {
        self.text = text
        self.color = color
        self.icon = icon
    }
    public var body: some View {
        HStack(spacing: 3.5) {
            if let icon {
                Image(systemName: icon).font(.system(size: 9, weight: .semibold))
            }
            Text(text).font(.system(size: 10.5, weight: .medium)).monospacedDigit()
        }
        .foregroundStyle(color)
        .padding(.horizontal, 7).padding(.vertical, 2)
        .background(color.opacity(0.12), in: Capsule())
    }
}

/// Feature views own their content; the application owns navigation.
public struct SettingsContent<Content: View>: View {
    private let title: String
    private let subtitle: String?
    private let content: Content
    public init(_ title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(.system(size: 15.5, weight: .semibold))
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, SettingsLayout.pageInset)
            .padding(.top, 12)
            .padding(.bottom, 9)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .font(.system(size: 12.5))
        .controlSize(.small)
    }
}

public struct SettingsForm<Content: View>: View {
    private let content: Content
    private let initialFocus: String?
    public init(initialFocus: String? = nil, @ViewBuilder content: () -> Content) {
        self.initialFocus = initialFocus
        self.content = content()
    }
    public var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: SettingsLayout.groupSpacing) { content }
                    .frame(maxWidth: 740, alignment: .leading)
                    .padding(SettingsLayout.pageInset)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .onAppear { if let initialFocus { proxy.scrollTo(initialFocus, anchor: .top) } }
        }
        .toggleStyle(AlignedSettingsToggleStyle())
        .labeledContentStyle(AlignedSettingsLabelStyle())
    }
}

private struct AlignedSettingsToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            configuration.label.accessibilityHidden(true)
            Spacer(minLength: 8)
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
        }.frame(minHeight: SettingsLayout.rowHeight)
            .settingsRowSeparator()
    }
}

private struct AlignedSettingsLabelStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            configuration.label
            Spacer(minLength: 8)
            configuration.content
        }.frame(maxWidth: .infinity, minHeight: SettingsLayout.rowHeight)
            .settingsRowSeparator()
    }
}

public struct SettingsGroup<Content: View>: View {
    private let header: AnyView
    private let footer: AnyView
    private let content: Content
    public init(_ title: String, @ViewBuilder content: () -> Content) {
        self.header = AnyView(Text(title))
        self.footer = AnyView(EmptyView())
        self.content = content()
    }
    public init(@ViewBuilder content: () -> Content) {
        self.header = AnyView(EmptyView())
        self.footer = AnyView(EmptyView())
        self.content = content()
    }
    public init<H: View>(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> H) {
        self.header = AnyView(header())
        self.footer = AnyView(EmptyView())
        self.content = content()
    }
    public init<H: View, F: View>(@ViewBuilder content: () -> Content,
                                 @ViewBuilder header: () -> H, @ViewBuilder footer: () -> F) {
        self.header = AnyView(header())
        self.footer = AnyView(footer())
        self.content = content()
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            header
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 3)
            VStack(alignment: .leading, spacing: 0) { content }
                .padding(.bottom, -0.5)
                .clipped()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.vertical, 2)
                .background(AetherTheme.cardBackground, in: RoundedRectangle(cornerRadius: AetherTheme.cardRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: AetherTheme.cardRadius, style: .continuous).strokeBorder(AetherTheme.cardBorder, lineWidth: 0.5))
            footer
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 3)
        }
    }
}

private extension View {
    func settingsRowSeparator() -> some View {
        overlay(alignment: .bottom) { AetherTheme.hairline.frame(height: 0.5) }
    }
}

public struct SettingsRow<Content: View>: View {
    private let title: String
    private let description: String?
    private let content: Content
    public init(_ title: String, description: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.description = description
        self.content = content()
    }
    public var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1.5) {
                Text(title).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
                if let description {
                    Text(description).font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            content
        }
        .padding(.vertical, description == nil ? 0 : 6)
        .frame(minHeight: SettingsLayout.rowHeight)
        .settingsRowSeparator()
    }
}

/// Aligned editing fields, with a stable label column and flexible editor width.
public struct SettingsField<Content: View>: View {
    private let title: String
    private let content: Content
    public init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }
    public var body: some View {
        HStack(spacing: 12) {
            Text(title).font(.system(size: 12.5)).frame(width: 82, alignment: .leading)
            content.frame(maxWidth: .infinity)
        }.frame(minHeight: SettingsLayout.rowHeight).settingsRowSeparator()
    }
}

/// A compact descriptive switch row with one accessible native control.
public struct SettingsToggleRow: View {
    private let title: String
    private let description: String?
    @Binding private var isOn: Bool
    public init(_ title: String, description: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.description = description
        self._isOn = isOn
    }
    public var body: some View {
        SettingsRow(title, description: description) {
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
}

/// Keep numeric values next to their stepper instead of depending on Form label layout.
public struct SettingsStepperRow: View {
    private let title: String
    private let display: String
    @Binding private var value: Int
    private let range: ClosedRange<Int>
    private let step: Int
    public init(_ title: String, display: String, value: Binding<Int>, in range: ClosedRange<Int>, step: Int = 1) {
        self.title = title
        self.display = display
        self._value = value
        self.range = range
        self.step = step
    }
    public var body: some View {
        SettingsRow(title) {
            Text(display).font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
            Stepper(title, value: $value, in: range, step: step)
                .labelsHidden().controlSize(.small).accessibilityValue(display)
        }
    }
}

/// Shared chrome. The application supplies navigation; each feature supplies its actions.
public struct PanelToolbar<Actions: View>: View {
    private let title: String
    private let back: (() -> Void)?
    private let actions: Actions
    public init(_ title: String, back: (() -> Void)? = nil, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.back = back
        self.actions = actions()
    }
    public var body: some View {
        HStack(spacing: 6) {
            if let back {
                AetherIconButton("chevron.left", help: "返回首页", action: back)
                    .accessibilityIdentifier("control-center.back")
            }
            Text(title).font(.system(size: 12.5, weight: .semibold))
            Spacer(minLength: 6)
            actions
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, AetherLayout.panelInset)
        .frame(minHeight: 32)
    }
}

/// Embedded feature views put their actions into the single shared toolbar.
private struct PanelBackKey: EnvironmentKey { static let defaultValue: (() -> Void)? = nil }
public extension EnvironmentValues {
    var panelBackAction: (() -> Void)? {
        get { self[PanelBackKey.self] }
        set { self[PanelBackKey.self] = newValue }
    }
}
