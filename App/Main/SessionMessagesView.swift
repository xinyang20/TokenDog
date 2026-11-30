import SwiftUI
import TokenDogCore

struct SessionMessagesView: View {
    let source: LocalSource
    let sessionID: String
    var hidesCodexAutoReview = false
    @State private var page = 0
    @State private var result: TranscriptPage?
    @State private var total: Int?
    @State private var failed = false
    @State private var retry = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let result, !result.messages.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(result.messages.indices, id: \.self) { i in
                            let message = result.messages[i]
                            VStack(alignment: .leading, spacing: 5) {
                                Text(message.role == "user" ? String(localized: "用户") : String(localized: "助手"))
                                    .font(Theme.small.weight(.semibold)).foregroundStyle(Theme.accent)
                                Text(verbatim: message.text).textSelection(.enabled).font(Theme.label)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            Divider()
                        }
                    }.padding(14)
                }.background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius))
                    .id(page)
                PagingControls(page: $page, hasMore: result.hasMore, count: result.messages.count, total: total, pageSize: SessionTranscript.pageSize)
            } else if failed {
                ContentUnavailableView {
                    Label("会话消息暂时无法读取", systemImage: "bubble.left")
                } actions: { Button(String(localized: "重试")) { retry += 1 } }
            } else if result != nil {
                ContentUnavailableView("此来源没有可读取的对话文本", systemImage: "bubble.left")
            } else {
                ProgressView("读取会话消息…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.task(id: [page, retry]) {
            result = nil; failed = false
            do {
                let batch = try await SessionTranscript.read(source: source, sessionID: sessionID, offset: page * SessionTranscript.pageSize, hidesCodexAutoReview: hidesCodexAutoReview, countsTotal: total == nil)
                if !Task.isCancelled { result = batch; total = batch.total ?? total }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}
