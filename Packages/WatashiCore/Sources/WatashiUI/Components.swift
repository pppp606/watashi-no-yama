import SwiftUI

/// 左上のアプリ名と画面名。右に任意の操作
public struct WAppHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    let trailing: Trailing

    public init(title: String, subtitle: String, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center) {
                HStack(alignment: .firstTextBaseline, spacing: WSpace.m) {
                    Text(title).font(WFont.appTitle).accessibilityAddTraits(.isHeader)
                    Text(subtitle).font(WFont.screenTitle).foregroundStyle(WColor.secondary)
                }
                Spacer()
                trailing
            }
            .padding(.horizontal, WSpace.screen)
            .padding(.vertical, WSpace.m)
            Rectangle().fill(WColor.rule).frame(height: 1)
        }
        .background(WColor.paper)
    }
}

/// 白地に直接置き、下を細い線で区切る単位
public struct WSection<Content: View>: View {
    let showsRule: Bool
    let content: Content
    public init(showsRule: Bool = true, @ViewBuilder content: () -> Content) {
        self.showsRule = showsRule
        self.content = content()
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content.padding(.vertical, WSpace.l)
            if showsRule { Rectangle().fill(WColor.rule).frame(height: 1) }
        }
    }
}

/// 小見出し
public struct WEyebrow: View {
    let text: String
    public init(_ text: String) { self.text = text }
    public var body: some View {
        Text(text).font(WFont.label).foregroundStyle(WColor.secondary)
    }
}

/// 左に黒い縦線を持つ指標（値＋ラベル）
public struct WMetric: View {
    let label: String
    let value: String
    let note: String?
    public init(_ label: String, value: String, note: String? = nil) {
        self.label = label
        self.value = value
        self.note = note
    }
    public var body: some View {
        HStack(spacing: WSpace.s + 2) {
            Rectangle().fill(WColor.ink).frame(width: 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(WFont.caption).foregroundStyle(WColor.secondary)
                Text(value).font(WFont.metric).lineLimit(1).minimumScaleFactor(0.7)
                if let note { Text(note).font(WFont.fine).foregroundStyle(WColor.secondary) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

/// 状態の表示（細い枠＋アイコン＋文言）。色で区別しない
public struct WStatusTag: View {
    public enum Emphasis { case normal, strong, muted }
    let text: String
    let symbol: String?
    let emphasis: Emphasis
    public init(_ text: String, symbol: String? = nil, emphasis: Emphasis = .normal) {
        self.text = text
        self.symbol = symbol
        self.emphasis = emphasis
    }
    public var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol).imageScale(.small) }
            Text(text).lineLimit(1)
        }
        .font(.system(.caption).weight(emphasis == .strong ? .bold : .medium))
        .foregroundStyle(emphasis == .muted ? WColor.secondary : (emphasis == .strong ? WColor.paper : WColor.ink))
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(emphasis == .strong ? WColor.active : WColor.paper, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(emphasis == .strong ? WColor.active : WColor.border, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}

/// 黒地に白文字の主操作
public struct WPrimaryButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.body).weight(.bold))
            .frame(maxWidth: .infinity, minHeight: WSpace.tap)
            .foregroundStyle(WColor.paper)
            .background(WColor.active.opacity(configuration.isPressed ? 0.8 : 1), in: RoundedRectangle(cornerRadius: WRadius.control))
    }
}

/// 白地と細い枠の副操作
public struct WSecondaryButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.body).weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: WSpace.tap)
            .foregroundStyle(WColor.ink)
            .background(configuration.isPressed ? WColor.surface : WColor.paper, in: RoundedRectangle(cornerRadius: WRadius.control))
            .overlay(RoundedRectangle(cornerRadius: WRadius.control).stroke(WColor.border, lineWidth: 1))
    }
}

extension ButtonStyle where Self == WPrimaryButtonStyle { public static var wPrimary: WPrimaryButtonStyle { .init() } }
extension ButtonStyle where Self == WSecondaryButtonStyle { public static var wSecondary: WSecondaryButtonStyle { .init() } }

/// 選択中は黒地に白文字、非選択は薄い灰色地のセグメント
public struct WSegmented<T: Hashable>: View {
    let options: [(T, String)]
    @Binding var selection: T
    let accessibilityLabel: String
    public init(_ options: [(T, String)], selection: Binding<T>, accessibilityLabel: String) {
        self.options = options
        self._selection = selection
        self.accessibilityLabel = accessibilityLabel
    }
    public var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, label in
                Button { selection = value } label: {
                    Text(label)
                        .font(.system(.caption).weight(selection == value ? .bold : .regular))
                        .padding(.horizontal, 10)
                        .frame(minWidth: 44, minHeight: 32)
                        .foregroundStyle(selection == value ? WColor.paper : WColor.secondary)
                        .background(selection == value ? WColor.active : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == value ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Color(white: 0.945), in: RoundedRectangle(cornerRadius: WRadius.control))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
    }
}

/// 注意・補足。左の黒線で示す
public struct WNotice: View {
    let text: String
    let symbol: String?
    public init(_ text: String, symbol: String? = "info.circle") {
        self.text = text
        self.symbol = symbol
    }
    public var body: some View {
        HStack(alignment: .top, spacing: WSpace.s) {
            if let symbol { Image(systemName: symbol).font(WFont.caption).padding(.top, 1) }
            Text(text).font(WFont.caption).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(Color(white: 0.2))
        .padding(.vertical, 10)
        .padding(.horizontal, WSpace.m)
        .background(WColor.surface)
        .overlay(alignment: .leading) { Rectangle().fill(WColor.active).frame(width: 2) }
        .accessibilityElement(children: .combine)
    }
}

/// アイコン枠付きの行
public struct WIconRow<Trailing: View>: View {
    let symbol: String
    let eyebrow: String
    let title: String
    let detail: String?
    let detailEmphasized: Bool
    let trailing: Trailing

    public init(symbol: String, eyebrow: String, title: String, detail: String? = nil, detailEmphasized: Bool = false,
                @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.symbol = symbol
        self.eyebrow = eyebrow
        self.title = title
        self.detail = detail
        self.detailEmphasized = detailEmphasized
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(alignment: .top, spacing: WSpace.m) {
            Image(systemName: symbol)
                .font(.system(size: 17))
                .frame(width: 38, height: 38)
                .overlay(RoundedRectangle(cornerRadius: WRadius.control).stroke(WColor.rule, lineWidth: 1))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                WEyebrow(eyebrow)
                Text(title).font(WFont.item).fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail)
                        .font(detailEmphasized ? WFont.caption.weight(.semibold) : WFont.caption)
                        .underline(detailEmphasized)
                        .foregroundStyle(detailEmphasized ? WColor.ink : WColor.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            trailing
        }
        .padding(.vertical, WSpace.m)
        .accessibilityElement(children: .combine)
    }
}

/// 免責・出典などの小さな文字
public struct WFineText: View {
    let text: String
    public init(_ text: String) { self.text = text }
    public var body: some View {
        Text(text).font(WFont.fine).foregroundStyle(WColor.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// 細い区切り線
public struct WRule: View {
    public init() {}
    public var body: some View { Rectangle().fill(WColor.rule).frame(height: 1) }
}

/// 下部タブ（必要なタブだけ）。選択はウェイトと上の線で示す
public struct WTabBar<T: Hashable>: View {
    public struct Item {
        public var value: T
        public var title: String
        public var symbol: String
        public init(value: T, title: String, symbol: String) {
            self.value = value
            self.title = title
            self.symbol = symbol
        }
    }
    let items: [Item]
    @Binding var selection: T
    public init(items: [Item], selection: Binding<T>) {
        self.items = items
        self._selection = selection
    }
    public var body: some View {
        VStack(spacing: 0) {
            WRule()
            HStack(spacing: 0) {
                ForEach(items, id: \.value) { item in
                    let on = item.value == selection
                    Button { selection = item.value } label: {
                        Image(systemName: item.symbol).font(.system(size: 20, weight: on ? .semibold : .regular))
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .foregroundStyle(on ? WColor.ink : WColor.secondary)
                        .overlay(alignment: .top) {
                            if on { Rectangle().fill(WColor.active).frame(width: 30, height: 2) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.title)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.horizontal, WSpace.s)
            .padding(.top, 6)
        }
        .background(WColor.paper)
    }
}

/// 入力欄の見出し付きラッパー
public struct WField<Content: View>: View {
    let label: String
    let content: Content
    public init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if !label.isEmpty { Text(label).font(.system(.footnote).weight(.semibold)) }
            content
                .font(WFont.body)
                .padding(11)
                .frame(minHeight: WSpace.tap)
                .background(WColor.paper, in: RoundedRectangle(cornerRadius: WRadius.control))
                .overlay(RoundedRectangle(cornerRadius: WRadius.control).stroke(WColor.border, lineWidth: 1))
        }
    }
}

/// 数値の増減（−／＋）。標準の Stepper は Mac 上の iPhone アプリ（Designed for iPhone）で
/// 画面の構築が無限に再帰して停止するため使わない
public struct WStepper: View {
    let label: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let step: Int
    public init(_ label: String, value: Binding<Int>, in range: ClosedRange<Int>, step: Int = 1) {
        self.label = label
        self._value = value
        self.range = range
        self.step = step
    }
    public var body: some View {
        HStack(spacing: 8) {
            Text(label).font(WFont.caption).monospacedDigit().fixedSize()
            button("minus", enabled: value > range.lowerBound) { value = max(range.lowerBound, value - step) }
                .accessibilityLabel("減らす")
            button("plus", enabled: value < range.upperBound) { value = min(range.upperBound, value + step) }
                .accessibilityLabel("増やす")
        }
        .accessibilityElement(children: .contain)
    }
    private func button(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 56, height: WSpace.tap)
                .background(RoundedRectangle(cornerRadius: 8).stroke(WColor.rule))
                // 枠の内側全体を押せるようにする（.plain では記号の部分しか反応しない）
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? WColor.ink : WColor.secondary)
        .disabled(!enabled)
    }
}

/// 折りたためる区画。見出し行に要約と状態を出し、閉じていても要点が分かるようにする
public struct WDisclosure<Trailing: View, Content: View>: View {
    let title: String
    let summary: String?
    @Binding var isExpanded: Bool
    let trailing: Trailing
    let content: Content
    public init(_ title: String, summary: String? = nil, isExpanded: Binding<Bool>,
                @ViewBuilder trailing: () -> Trailing = { EmptyView() }, @ViewBuilder content: () -> Content) {
        self.title = title
        self.summary = summary
        self._isExpanded = isExpanded
        self.trailing = trailing()
        self.content = content()
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: WSpace.s) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .foregroundStyle(WColor.secondary)
                        .frame(width: 14)
                    Text(title).font(WFont.label).foregroundStyle(WColor.secondary)
                    if let summary, !isExpanded {
                        Text(summary).font(WFont.caption).lineLimit(1)
                    }
                    Spacer(minLength: WSpace.s)
                    trailing
                }
                .frame(minHeight: WSpace.tap)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(isExpanded ? "開いている" : "閉じている")
            if isExpanded {
                content.padding(.bottom, WSpace.m)
            }
            WRule()
        }
    }
}

/// 数値と単位の文字列（「2時間30分」「1240m / 1350m」「12.3km」）を、単位だけ小さくして表示する。
/// 数字を含まない文字列（「不明」など）はそのまま数値の大きさで表示する
public struct WUnitText: View {
    let text: String
    let number: Font
    let unit: Font
    public init(_ text: String, number: Font, unit: Font) {
        self.text = text
        self.number = number
        self.unit = unit
    }
    public var body: some View { Text(Self.attributed(text, number: number, unit: unit)) }

    public static func attributed(_ text: String, number: Font, unit: Font) -> AttributedString {
        guard text.contains(where: \.isNumber) else {
            var a = AttributedString(text)
            a.font = number
            return a
        }
        var out = AttributedString()
        var run = ""
        var runIsNumber: Bool?
        func flush() {
            guard !run.isEmpty, let isNum = runIsNumber else { return }
            var a = AttributedString(run)
            a.font = isNum ? number : unit
            out += a
            run = ""
        }
        for ch in text {
            // 小数点・符号は数字と同じ大きさ
            let isNum = ch.isNumber || ch == "." || ch == "−" || ch == "-"
            if runIsNumber != isNum { flush(); runIsNumber = isNum }
            run.append(ch)
        }
        flush()
        return out
    }
}
