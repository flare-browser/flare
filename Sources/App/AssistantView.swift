import SwiftUI

/// Ask / Summarize panel for the local model. It owns no page context: `onAsk` receives the question to send and the
/// caller decides which page, endpoint and model go with it, so nothing is sent until the user presses a button.
struct AssistantView: View {
    @ObservedObject var model: AssistantModel
    let onAsk: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                TextField("Ask about this page", text: $model.question, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...4)
                    .onSubmit { if model.canAsk { onAsk(model.question) } }
                Button("Ask") { onAsk(model.question) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canAsk)
            }
            HStack(spacing: 8) {
                Button("Summarize page") { onAsk(AssistantDefaults.summarizeQuestion) }
                    .disabled(model.isLoading)
                if model.isLoading {
                    ProgressView().controlSize(.small)
                    Text("Asking the local model…").font(.system(size: 12)).foregroundStyle(.secondary)
                    Button("Cancel") { model.cancel() }
                }
                Spacer(minLength: 0)
            }
            output
            Text("Page text is sent only when you ask, to your configured loopback server. Answers can be wrong.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(minWidth: 320, minHeight: 220)
    }

    @ViewBuilder
    private var output: some View {
        if let error = model.error {
            Text(verbatim: error)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if !model.answer.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if let answered = model.answered {
                        Text(verbatim: caption(answered))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Text(verbatim: model.answer)
                        .font(.system(size: 13))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 2)
            }
        } else {
            Spacer(minLength: 0)
        }
    }

    private func caption(_ answered: AssistantModel.Answered) -> String {
        var text = "\(answered.pageTitle)\n\(answered.pageURL)\nAnswered by \(answered.model)"
        if answered.pageTruncated { text += " from the first \(AssistantLimits.maxPageCharacters) characters of the page" }
        return text
    }
}
