import SwiftUI

/// Adds a task to the queue another agent works through, or takes it back out.
struct TaskQueueButton: View {
    let board: TaskBoard
    let task: TaskItem
    let store: TaskBoardStore

    @State private var isHovered = false
    @State private var showsError = false

    private var error: String? { store.queueErrors[task.id] }

    var body: some View {
        Button(action: toggle) {
            Group {
                if store.queueUploads.contains(task.id) {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tint)
                }
            }
            .frame(width: 26, height: 26)
            .background(
                task.isQueued ? board.theme.accentColor.opacity(0.16) : Color.clear,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(helpText)
        .accessibilityLabel(task.isQueued ? "Remove from queue" : "Add to queue")
        .onChange(of: error) { _, error in showsError = error != nil }
        .alert("Could not add to queue", isPresented: $showsError) {
            Button("Try Again") { store.queueTask(taskID: task.id, in: board.id) }
            Button("Queue Without Images") {
                store.queueTask(taskID: task.id, in: board.id, skippingImages: true)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    private func toggle() {
        if task.isQueued {
            store.dequeueTask(taskID: task.id, in: board.id)
        } else if error != nil {
            showsError = true
        } else {
            store.queueTask(taskID: task.id, in: board.id)
        }
    }

    private var symbol: String {
        if error != nil { return "exclamationmark.triangle" }
        return task.isQueued ? "tray.full.fill" : "tray.and.arrow.down"
    }

    private var tint: Color {
        if error != nil { return .orange }
        return task.isQueued || isHovered ? board.theme.accentColor : Color.primary.opacity(0.36)
    }

    private var helpText: String {
        if store.queueUploads.contains(task.id) { return "Uploading images…" }
        if let error { return error }
        switch task.agentState {
        case .waiting: return "Queued for your agent · Click to remove"
        case .working: return "Your agent is working on this · Click to put it back in the queue"
        case .finished: return "Finished by your agent · Click to queue it again"
        case nil: return "Add to agent queue"
        }
    }
}
