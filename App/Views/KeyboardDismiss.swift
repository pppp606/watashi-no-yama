import SwiftUI
import UIKit
import WatashiUI

/// キーボードの表示状態
@MainActor @Observable
final class KeyboardState {
    var isVisible = false
    private var tokens: [NSObjectProtocol] = []

    init() {
        let nc = NotificationCenter.default
        tokens.append(nc.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.isVisible = true }
        })
        tokens.append(nc.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.isVisible = false }
        })
    }

    static func dismiss() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

/// キーボードを閉じるボタン（キーボードのすぐ上、右端に出す）
struct KeyboardDismissButton: View {
    var body: some View {
        Button { KeyboardState.dismiss() } label: {
            Image(systemName: "keyboard.chevron.compact.down")
                .font(.system(size: 17))
                .frame(width: WSpace.tap, height: WSpace.tap)
                .background(WColor.paper, in: RoundedRectangle(cornerRadius: WRadius.control))
                .overlay(RoundedRectangle(cornerRadius: WRadius.control).stroke(WColor.rule))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("キーボードを閉じる")
        .padding(.trailing, WSpace.screen).padding(.bottom, WSpace.s)
    }
}

extension View {
    /// キーボード表示中だけ、閉じるボタンを右下に重ねる
    func keyboardDismissButton(_ keyboard: KeyboardState) -> some View {
        overlay(alignment: .bottomTrailing) {
            if keyboard.isVisible { KeyboardDismissButton() }
        }
    }
}
