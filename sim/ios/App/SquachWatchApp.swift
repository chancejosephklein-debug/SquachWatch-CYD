import SwiftUI
import UIKit

@main
struct SquachWatchApp: App {
    init() {
        SquachWatchApp.configureBars()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(.dark)
        }
    }

    // One quiet dark chrome for the tab bar and the sheet title bars, with
    // mint for the selected tab, so they match the app background.
    private static func configureBars() {
        let mint = UIColor(red: 0.33, green: 0.90, blue: 0.72, alpha: 1)
        let idle = UIColor.white.withAlphaComponent(0.45)
        let barFill = UIColor(red: 0.035, green: 0.051, blue: 0.060, alpha: 1)

        let tab = UITabBarAppearance()
        tab.configureWithOpaqueBackground()
        tab.backgroundColor = barFill
        tab.shadowColor = UIColor.white.withAlphaComponent(0.08)
        for item in [tab.stackedLayoutAppearance, tab.inlineLayoutAppearance, tab.compactInlineLayoutAppearance] {
            item.selected.iconColor = mint
            item.selected.titleTextAttributes = [.foregroundColor: mint]
            item.normal.iconColor = idle
            item.normal.titleTextAttributes = [.foregroundColor: idle]
        }
        UITabBar.appearance().standardAppearance = tab
        UITabBar.appearance().scrollEdgeAppearance = tab

        let nav = UINavigationBarAppearance()
        nav.configureWithOpaqueBackground()
        nav.backgroundColor = barFill
        nav.shadowColor = .clear
        nav.titleTextAttributes = [.foregroundColor: UIColor.white]
        UINavigationBar.appearance().standardAppearance = nav
        UINavigationBar.appearance().scrollEdgeAppearance = nav
        UINavigationBar.appearance().compactAppearance = nav
    }
}
