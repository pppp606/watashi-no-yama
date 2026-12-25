import SwiftUI

/// 「私の〇〇」シリーズ共通のデザイントークン（watashi-no-kihon/watashi-ui.md）
/// 白・黒・グレーのみ。状態は色ではなく文字・アイコン・線で区別する。
public enum WColor {
    /// 背景・紙 #FFFFFF
    public static let paper = Color(white: 1.0)
    /// 主要文字・操作 #141414
    public static let ink = Color(red: 0x14 / 255, green: 0x14 / 255, blue: 0x14 / 255)
    /// 補助文字 #686868
    public static let secondary = Color(red: 0x68 / 255, green: 0x68 / 255, blue: 0x68 / 255)
    /// 区切り線 #E1E1E1
    public static let rule = Color(red: 0xE1 / 255, green: 0xE1 / 255, blue: 0xE1 / 255)
    /// 補助背景 #F4F4F4
    public static let surface = Color(red: 0xF4 / 255, green: 0xF4 / 255, blue: 0xF4 / 255)
    /// 通過済み・非活性の図形 #A6A6A6
    public static let quiet = Color(red: 0xA6 / 255, green: 0xA6 / 255, blue: 0xA6 / 255)
    /// 主操作の背景 #171717
    public static let active = Color(red: 0x17 / 255, green: 0x17 / 255, blue: 0x17 / 255)
    /// 入力・副ボタンの枠
    public static let border = Color(red: 0xCF / 255, green: 0xCF / 255, blue: 0xCF / 255)
}

public enum WSpace {
    public static let xs: CGFloat = 4
    public static let s: CGFloat = 8
    public static let m: CGFloat = 12
    public static let l: CGFloat = 16
    public static let xl: CGFloat = 24
    /// 画面の左右余白
    public static let screen: CGFloat = 20
    /// 最小タップ領域
    public static let tap: CGFloat = 44
}

public enum WRadius {
    public static let control: CGFloat = 8
    public static let panel: CGFloat = 12
}

/// タイポグラフィ。Dynamic Type に追従する（relativeTo）
public enum WFont {
    /// アプリ名 26pt bold
    public static let appTitle = Font.system(size: 26, weight: .bold, design: .default).leading(.tight)
    /// 画面名 13pt regular
    public static let screenTitle = Font.system(size: 13, weight: .regular)
    /// 主要情報 30pt bold
    public static let primary = Font.system(.largeTitle, design: .default).weight(.bold).monospacedDigit()
    /// 主要数値（大）34pt
    public static let hero = Font.system(size: 34, weight: .bold).monospacedDigit()
    /// セクションの主要項目 18pt semibold
    public static let item = Font.system(.title3).weight(.semibold).monospacedDigit()
    /// 指標の値 21pt semibold
    public static let metric = Font.system(.title2).weight(.semibold).monospacedDigit()
    /// 本文 16pt
    public static let body = Font.system(.body).monospacedDigit()
    /// 補助・ラベル 12–13pt
    public static let caption = Font.system(.footnote).monospacedDigit()
    public static let label = Font.system(.footnote).weight(.medium)
    public static let fine = Font.system(.caption2)
}

extension View {
    /// 画面の標準背景と左右余白
    /// wScreen の左右の余白を打ち消し、画面の端から端まで使う（地図・図）
    public func wBleed() -> some View {
        self.padding(.horizontal, -WSpace.screen)
    }

    public func wScreen() -> some View {
        self.padding(.horizontal, WSpace.screen)
            .background(WColor.paper)
            .foregroundStyle(WColor.ink)
    }
}
