import AppKit
import SwiftUI

enum AgentInstructions {
    /// Uses the tool inside the app, so nothing else has to be installed.
    static let text = """
    Work through my taskboard queue on this Mac, one task at a time. The tool is \
    /Applications/taskboard.app/Contents/Resources/taskboard-cli

    1. Run it with `claim`. If "task" is null, the queue is empty: stop.
    2. Work in the task's project folder. Treat its title as the request, and open every attachment that has a path.
    3. When the work is done, run it with `finish TASK_ID`. If you cannot do it, run it with `release TASK_ID`, tell me why, and stop.
    4. Claim the next task.
    """
}

/// Opens the queue. Stays in front of the board tabs, so it is always in reach.
struct QueueTab: View {
    let count: Int
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: count > 0 ? "tray.full.fill" : "tray")
                    .font(.system(size: 10, weight: .semibold))
                Text("Queue")
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .contentTransition(.numericText())
                }
            }
            .font(.system(size: 11, weight: isSelected ? .semibold : .medium, design: .rounded))
            .foregroundStyle(Color.primary.opacity(isSelected ? 0.94 : count > 0 ? 0.72 : 0.46))
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background(
                Color.primary.opacity(isSelected ? 0.1 : isHovered ? 0.06 : 0.035),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.2), value: count)
        .help("Tasks for your agent")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Every task handed to the agent, from all boards.
struct QueueView: View {
    let store: TaskBoardStore
    let onOpenBoard: (TaskBoard.ID) -> Void

    @State private var didCopy = false

    var body: some View {
        let working = store.agentTasks(.working)
        let waiting = store.agentTasks(.waiting)
        let finished = store.agentTasks(.finished)

        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Agent queue")
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                    Text("Add a task with the \(Image(systemName: "tray.and.arrow.down")) button next to it. It waits here until your agent takes it.")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.primary.opacity(0.5))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button(didCopy ? "Copied" : "Copy agent instructions", action: copyInstructions)
                    .controlSize(.small)
                    .fixedSize()
                    .help("Paste them to the agent on the Mac that should do the work. taskboard must be running there.")
            }
            .padding(.top, 16)

            if !working.isEmpty {
                section("WORKING", "gearshape.fill", .blue, working)
            }
            VStack(alignment: .leading, spacing: 0) {
                TaskSectionHeader(title: "WAITING", count: waiting.count, systemImage: "tray.full.fill", tint: .orange)
                TaskSectionSurface(isEmpty: waiting.isEmpty, emptyText: "Nothing is waiting") { rows(waiting) }
            }
            if !finished.isEmpty {
                section("FINISHED", "checkmark", .green, finished)
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.9), value: (working + waiting + finished).map(\.task))
    }

    private func section(_ title: String, _ symbol: String, _ tint: Color, _ entries: [AgentTask]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            TaskSectionHeader(title: title, count: entries.count, systemImage: symbol, tint: tint)
            rows(entries)
        }
    }

    private func rows(_ entries: [AgentTask]) -> some View {
        ForEach(entries) { entry in
            QueueRow(entry: entry, store: store) { onOpenBoard(entry.board.id) }
        }
    }

    private func copyInstructions() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(AgentInstructions.text, forType: .string)
        didCopy = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            didCopy = false
        }
    }
}

private struct QueueRow: View {
    let entry: AgentTask
    let store: TaskBoardStore
    let onOpenBoard: () -> Void

    private var hasProject: Bool { !entry.board.folderPath.isEmpty || entry.board.t3ProjectID != nil }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                Text(entry.task.title)
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundStyle(.primary.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)

                HStack(spacing: 8) {
                    Button(entry.board.title, action: onOpenBoard)
                        .buttonStyle(.plain)
                        .foregroundStyle(entry.board.theme.accentColor)
                        .help("Open board")
                    if !hasProject && entry.state != .finished {
                        Label("No project folder", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                            .help("Your agent has only the board name to go by. Link a project with the t3 button on the board.")
                    }
                }
                .font(.system(size: 10, weight: .semibold, design: .rounded))

                AttachmentDraftStrip(attachments: entry.task.attachments)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            switch entry.state {
            case .waiting:
                action("xmark", "Remove from queue") { store.dequeueTask(taskID: entry.id, in: entry.board.id) }
            case .working:
                action("arrow.uturn.backward", "Put back in the queue, if your agent stopped") {
                    store.queueTask(taskID: entry.id, in: entry.board.id)
                }
            case .finished:
                action("arrow.uturn.backward", "Queue again") { store.queueTask(taskID: entry.id, in: entry.board.id) }
                action("checkmark", "Mark done") { store.markTaskDone(taskID: entry.id, in: entry.board.id) }
            }
        }
        .padding(.vertical, 10)
        .padding(.leading, 26)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.primary.opacity(0.045)).frame(height: 1).padding(.leading, 26)
        }
    }

    private func action(_ symbol: String, _ label: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.5))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}
