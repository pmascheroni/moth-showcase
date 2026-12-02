import SwiftUI

/// The tab bar, drawn here rather than by the system so its three items
/// share the width evenly: from iOS 26 the system bar sizes each item to
/// its label, and "Dashboard" and "Challenges" crowd the rest — and it
/// ignores `UITabBar.itemPositioning` and `itemWidth`. A glass capsule like
/// the system's, the selected item on a lighter pill, a red count where
/// something waits. `ContentView` hides the system bar under it.
struct EvenTabBar: View {
    struct Item: Identifiable {
        let tab: DeepLinkRouter.Tab
        let title: LocalizedStringKey
        let symbol: String
        var badge: Int = 0
        var id: DeepLinkRouter.Tab { tab }
    }

    static let height: CGFloat = 62
    /// How far the bar sits into the bottom safe area, as the system's does.
    static let dip: CGFloat = 12
    /// The room every tab's content leaves above the safe area's bottom.
    static var reservedHeight: CGFloat { height - dip + 6 }

    /// Nil while Settings covers the tabs: no item is
    /// lit, and any of them is the way out.
    let selection: DeepLinkRouter.Tab?
    let items: [Item]
    /// A tap on an item: the caller switches to that tab and takes it back
    /// to its home (`DeepLinkRouter.goHome`).
    let onSelect: (DeepLinkRouter.Tab) -> Void
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items) { item in
                button(item)
            }
        }
        .padding(4)
        .frame(height: Self.height)
        .modifier(GlassCapsule())
        .padding(.horizontal, 20)
        .offset(y: Self.dip)
    }

    private func button(_ item: Item) -> some View {
        let selected = item.tab == selection
        return Button {
            switch item.tab {
            case .dashboard: Track.tap("tabbar.dashboard")
            case .challenges: Track.tap("tabbar.leaderboard")
            case .history: Track.tap("tabbar.history")
            }
            withAnimation(.snappy(duration: 0.25)) { onSelect(item.tab) }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: item.symbol)
                    .font(.system(size: 19, weight: .medium))
                    .frame(height: 24)
                    .overlay(alignment: .topTrailing) {
                        if item.badge > 0 {
                            Text("\(item.badge)")
                                .font(.system(size: 12, weight: .semibold))
                                .monospacedDigit()
                                .foregroundColor(.white)
                                .padding(.horizontal, 5)
                                .frame(minWidth: 18, minHeight: 18)
                                .background(Capsule().fill(.red))
                                .offset(x: 12, y: -7)
                        }
                    }
                Text(item.title)
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(selected ? Color.accentColor : Color.primary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if selected {
                    Capsule()
                        .fill(Color.primary.opacity(0.08))
                        .matchedGeometryEffect(id: "selection", in: pill)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(item.title))
        .accessibilityValue(item.badge > 0 ? Text("\(item.badge) new") : Text(verbatim: ""))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Liquid Glass where the system has it; a material capsule before.
private struct GlassCapsule: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: .capsule)
        } else {
            content
                .background(Capsule().fill(.regularMaterial))
                .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        }
    }
}
