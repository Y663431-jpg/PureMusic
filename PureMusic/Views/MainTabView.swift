import SwiftUI

struct MainTabView: View {
    @State private var selectedTab: Int = 0
    @State private var showFullPlayer: Bool = false

    var body: some View {
        TabView(selection: $selectedTab) {
            HomeView(showFullPlayer: $showFullPlayer)
                .tabItem {
                    Label("主页", systemImage: "house.fill")
                }
                .tag(0)

            PlaylistsView(showFullPlayer: $showFullPlayer)
                .tabItem {
                    Label("音乐库", systemImage: "music.note.house.fill")
                }
                .tag(1)

            SettingsView(showFullPlayer: $showFullPlayer)
                .tabItem {
                    Label("设置", systemImage: "gearshape")
                }
                .tag(2)
        }
        .fullScreenCover(isPresented: $showFullPlayer) {
            FullPlayerView()
        }
    }
}
