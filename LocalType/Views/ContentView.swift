import SwiftUI

struct ContentView: View {
    @Environment(AppState.self) private var appState
    @State private var showUpdateSheet = false

    var body: some View {
        @Bindable var state = appState

        ZStack {
            TabView(selection: $state.selectedTab) {
                Tab("连接", systemImage: "wifi", value: 0) {
                    NavigationStack {
                        ConnectionView()
                    }
                }

                Tab("输入", systemImage: "keyboard", value: 1) {
                    NavigationStack {
                        InputView()
                    }
                }

                Tab("统计", systemImage: "trophy", value: 2) {
                    NavigationStack {
                        StatisticsView()
                    }
                }

                Tab("设置", systemImage: "gearshape", value: 3) {
                    NavigationStack {
                        SettingsView()
                    }
                }
            }
            .tint(appState.accentColor.color)

            if appState.showingPairingSheet {
                ZStack {
                    Color.black.opacity(0.25)
                        .ignoresSafeArea()
                        .onTapGesture {
                            appState.disconnect()
                        }

                    PairingSheet()
                }
                .transition(.asymmetric(
                    insertion: .opacity.combined(with: .scale(scale: 0.92)),
                    removal: .opacity.combined(with: .scale(scale: 0.96))
                ))
                .zIndex(9)
            }

            if appState.showingAchievement, let milestone = appState.newAchievement {
                CelebrationOverlay(
                    milestone: milestone,
                    accentColor: appState.accentColor.color
                ) {
                    appState.showingAchievement = false
                    appState.newAchievement = nil
                }
                .zIndex(10)
                .transition(.opacity)
            }
        }
        .onChange(of: state.selectedTab) { _, _ in HapticManager.selection() }
        .onAppear {
            Task { await appState.checkForUpdate(silent: true) }
        }
        .onChange(of: appState.updateInfo) { _, info in
            if let info, info.available, !info.skipped {
                showUpdateSheet = true
            }
        }
        .sheet(isPresented: $showUpdateSheet) {
            if let info = appState.updateInfo, info.available {
                UpdateSheet(info: info, isPresented: $showUpdateSheet)
            }
        }
    }
}
