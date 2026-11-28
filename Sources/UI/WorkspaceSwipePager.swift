import SwiftUI

/// Pages of Spaces that follow a `WorkspaceSwipeModel`. Only the current Space and its neighbours are built, keyed by
/// stable Space identity. `content(index)` must present existing records only; it is rebuilt while dragging, so it
/// must not create or reload pages. Neighbours take no hits and are hidden from accessibility; the current page also
/// takes no hits while a horizontal drag is in flight. Space identities must be unique. An unknown `selection` renders
/// no pages rather than guessing one.
private struct SwipePage: Identifiable { let index: Int; let id: UUID }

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
                    // Released pages finish with a short, well-damped spring from where the finger left them.
                    let motion: Animation? = dragging || systemReduced || reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.9)
                    let nearby: [Int] = Array(max(0, current - 1)...min(spaces.count - 1, current + 1))
                    ForEach(nearby.map { SwipePage(index: $0, id: spaces[$0]) }) { page in
                        let index = page.index
                        content(index)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .offset(x: pageOffset(index: index, current: current, width: geometry.size.width))
                            .animation(motion, value: selection)
                            .animation(motion, value: model.translation)
                            .allowsHitTesting(index == current && !dragging)
                            .accessibilityHidden(index != current)
                    }
                }
            }.clipped()
        }
    }

    private func pageOffset(index: Int, current: Int, width: CGFloat) -> CGFloat {
        CGFloat(index - current) * width + CGFloat(model.translation)
    }
}
