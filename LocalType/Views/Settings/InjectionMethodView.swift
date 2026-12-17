import SwiftUI

struct InjectionMethodView: View {
    @Environment(AppState.self) private var appState

    private let methods: [(String, String, String, String)] = [
        ("unicode", "Unicode 直接输入", "keyboard", "不占用剪贴板"),
        ("clipboard", "剪贴板粘贴", "doc.on.clipboard", "粘贴输入")
    ]

    var body: some View {
        List {
            ForEach(methods, id: \.0) { method in
                Button {
                    HapticManager.selection()
                    appState.injectionMethod = method.0
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: method.2)
                            .font(.title3)
                            .foregroundStyle(appState.accentColor.color)
                            .frame(width: 32)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(method.1)
                                .font(.body)
                                .foregroundStyle(.primary)
                            Text(method.3)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if appState.injectionMethod == method.0 {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(appState.accentColor.color)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .navigationTitle("输入方式")
    }
}
