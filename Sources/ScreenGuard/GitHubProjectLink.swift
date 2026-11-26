import SwiftUI

struct GitHubProjectLink: View {
    private static let destination = URL(string: "https://github.com/skyoo/ScreenGuard")!

    var body: some View {
        Link(destination: Self.destination) {
            Label("GitHub", systemImage: "arrow.up.right.square")
        }
        .buttonStyle(.link)
        .help("在浏览器打开 skyoo/ScreenGuard")
        .accessibilityLabel("在浏览器打开 ScreenGuard 的 GitHub 项目主页")
    }
}
