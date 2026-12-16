import SwiftUI

struct MainTabView: View {
    @State private var selectedTab: Int = 0
    @State private var showFullPlayer: Bool = false

    var body: some View {
        TabView(selection: $selectedTab) {
            SearchView(showFullPlayer: $showFullPlayer)
                .tabItem {
                    Label("搜索", systemImage: "magnifyingglass")
                }
                .tag(0)

            PlaylistsView(showFullPlayer: $showFullPlayer)
                .tabItem {
                    Label("歌单", systemImage: "music.note.list")
                }
                .tag(1)

            CacheView(showFullPlayer: $showFullPlayer)
                .tabItem {
                    Label("缓存", systemImage: "arrow.down.circle")
                }
                .tag(2)

            SettingsView(showFullPlayer: $showFullPlayer)
                .tabItem {
                    Label("设置", systemImage: "gearshape")
                }
                .tag(3)
        }
        .fullScreenCover(isPresented: $showFullPlayer) {
            FullPlayerView()
        }
    }
}
