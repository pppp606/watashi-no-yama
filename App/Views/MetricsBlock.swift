import SwiftUI
import WatashiUI

/// 主要な数値のまとまり：上の段に時間を大きく（右に到着予定などを並べられる）、下の段に累積標高と距離を2等分。
/// 単位は数字より小さくする。山行中の画面と過去の登山の詳細で共通
struct MetricsBlock: View {
    struct Side {
        var label: String
        var value: String
    }
    var timeLabel = "時間"
    let time: String
    /// 時間と同じ行の右側（山行中の到着予定など）
    var side: Side? = nil
    let elevation: String
    var elevationNote: String? = nil
    let distance: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .lastTextBaseline, spacing: WSpace.m) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(timeLabel).font(WFont.caption).foregroundStyle(WColor.secondary)
                    WUnitText(time, number: WFont.hero, unit: Font.system(.body).weight(.bold))
                        .lineLimit(1).minimumScaleFactor(0.6)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                if let side {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(side.label).font(WFont.caption).foregroundStyle(WColor.secondary)
                        WUnitText(side.value, number: WFont.item, unit: WFont.caption.weight(.semibold))
                            .lineLimit(1).minimumScaleFactor(0.6)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            WRule().padding(.vertical, WSpace.s)
            HStack(alignment: .top, spacing: 0) {
                metric("累積標高", elevation, elevationNote)
                Rectangle().fill(WColor.rule).frame(width: 1).padding(.horizontal, WSpace.s)
                metric("距離", distance, nil)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func metric(_ label: String, _ value: String, _ note: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(WFont.caption).foregroundStyle(WColor.secondary)
            WUnitText(value, number: WFont.item, unit: WFont.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.6)
            if let note { Text(note).font(WFont.fine).foregroundStyle(WColor.secondary).fixedSize(horizontal: false, vertical: true) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
