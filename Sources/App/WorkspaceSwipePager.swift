import SwiftUI

/// Pages of Spaces that follow a `WorkspaceSwipeModel`. Only the current Space and its neighbours are built, keyed by
/// stable Space identity. `content(index)` must present existing records only; it is rebuilt while dragging, so it
/// must not create or reload pages. Neighbours take no hits and are hidden from accessibility; the current page also
/// takes no hits while a horizontal drag is in flight. Space identities must be unique. An unknown `selection` renders
/// no pages rather than guessing one.
struct WorkspaceSwipePager<Page: View>: View {
    @ObservedObject var model: WorkspaceSwipeModel
    let spaces: [UUID]
    let selection: UUID
    var reduceMotion = false
    let content: (Int) -> Page
    @Environment(\.accessibilityReduceMotion) private var systemReduced

    init(model: WorkspaceSwipeModel, spaces: [UUID], selection: UUID, reduceMotion: Bool = false,
         @ViewBuilder content: @escaping (Int) -> Page) {
        self.model = model
        self.spaces = spaces
        self.selection = selection
        self.reduceMotion = reduceMotion
        self.content = content
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                if let current = spaces.firstIndex(of: selection) {
                    let dragging = model.isHorizontal
                    ForEach((max(0, current - 1)...min(spaces.count - 1, current + 1)).map { (index: $0, id: spaces[$0]) }, id: \.id) { index, _ in
                        content(index)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .offset(x: CGFloat(index - current) * geometry.size.width + CGFloat(model.translation))
                            .animation(dragging ? nil : FlareMotion.chrome(systemReduced || reduceMotion), value: selection)
                            .animation(dragging ? nil : FlareMotion.chrome(systemReduced || reduceMotion), value: model.translation)
                            .allowsHitTesting(index == current && !dragging)
                            .accessibilityHidden(index != current)
                    }
                }
            }.clipped()
        }
    }
}
