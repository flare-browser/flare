import SwiftUI

/// The Shift-hover summary of a link, at the bottom of the page: loading, the summary, or why there is none.
struct LinkSummaryCard: View {
    @ObservedObject var model: LinkSummaryModel
    @Environment(\.flareReducedMotion) private var reduced

    var body: some View {
        Group {
            switch model.phase {
            case .idle: EmptyView()
            case .loading(let url): card(url: url, title: url.host ?? url.absoluteString) {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Summarizing…").foregroundStyle(.secondary) }
            }
            case .ready(let url, let title, let summary): card(url: url, title: title) {
                Text(summary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            case .failed(let url, let message): card(url: url, title: url.host ?? url.absoluteString) {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            }
            }
        }
        .animation(FlareMotion.chrome(reduced), value: model.phase)
    }

    private func card<Content: View>(url: URL, title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(url.host ?? url.absoluteString).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Button { model.dismiss() } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)) }
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction).help("Close (Esc)").accessibilityLabel("Close summary")
            }
            content().font(.system(size: 12.5))
        }
        .padding(12)
        .frame(maxWidth: 460, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
        .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
        .padding(.bottom, 18)
        .transition(reduced ? .identity : .move(edge: .bottom).combined(with: .opacity))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Link summary")
    }
}
