import SwiftUI

/// Projects fetched from T3 Code, shared by every popover so
/// reopening one shows the last list immediately while it refreshes.
@MainActor
@Observable
final class T3Catalog {
    static let shared = T3Catalog()

    private(set) var projects: [T3Project] = []
    private(set) var projectsError: String?
    private(set) var isLoadingProjects = false
    private(set) var hasLoadedProjects = false

    func refreshProjects() async {
        guard !isLoadingProjects else { return }
        isLoadingProjects = true
        defer { isLoadingProjects = false }
        do {
            projects = try await T3CodeClient.shared.projects()
            projectsError = nil
        } catch {
            projectsError = error.localizedDescription
        }
        hasLoadedProjects = true
    }

    func suggestedProject(forFolder folderPath: String) -> T3Project? {
        let folder = folderPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !folder.isEmpty else { return nil }
        return projects.first { $0.workspaceRoot == folder }
    }
}

// MARK: - Glyph

struct T3Glyph: View {
    var size: CGFloat = 16
    var tint: Color

    var body: some View {
        Text("t3")
            .font(.system(size: size * 0.56, weight: .heavy, design: .rounded))
            .tracking(-0.3)
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                    .stroke(tint, lineWidth: 1.1)
            )
    }
}

private struct ShimmerRow: View {
    let delay: Double
    @State private var phase = false

    var body: some View {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(Color.primary.opacity(phase ? 0.09 : 0.04))
            .frame(height: 34)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.8).repeatForever().delay(delay)) { phase = true }
            }
    }
}

// MARK: - Project linking

/// Lists T3 projects; picking one links the board.
struct T3ProjectList: View {
    let board: TaskBoard
    @Bindable var store: TaskBoardStore
    let caption: String
    var onLinked: () -> Void = {}

    @State private var catalog = T3Catalog.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(caption)
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .tracking(1)
                    .foregroundStyle(Color.primary.opacity(0.4))
                Spacer()
                if catalog.isLoadingProjects { ProgressView().controlSize(.mini) }
            }

            if let error = catalog.projectsError, catalog.projects.isEmpty {
                Text(error)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Retry") { Task { await catalog.refreshProjects() } }
                    .controlSize(.small)
            } else if !catalog.hasLoadedProjects && catalog.projects.isEmpty {
                ForEach(0..<3, id: \.self) { index in
                    ShimmerRow(delay: Double(index) * 0.12)
                }
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(sortedProjects) { project in
                            projectRow(project)
                        }
                    }
                }
                .frame(maxHeight: 260)
            }
        }
        .padding(12)
        .task { await catalog.refreshProjects() }
    }

    private var suggestedID: String? {
        catalog.suggestedProject(forFolder: board.folderPath)?.id
    }

    private var sortedProjects: [T3Project] {
        catalog.projects.sorted { lhs, rhs in
            if lhs.id == suggestedID { return true }
            if rhs.id == suggestedID { return false }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }

    private func projectRow(_ project: T3Project) -> some View {
        let isLinked = board.t3ProjectID == project.id
        return Button {
            withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                store.linkT3Project(id: project.id, title: project.title, folderPath: project.workspaceRoot, for: board.id)
            }
            onLinked()
        } label: {
            HStack(spacing: 9) {
                Image(systemName: isLinked ? "checkmark.circle.fill" : "folder")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isLinked ? board.theme.accentColor : Color.primary.opacity(0.45))
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(project.title)
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                        if project.id == suggestedID {
                            Text("FOLDER MATCH")
                                .font(.system(size: 7, weight: .heavy, design: .monospaced))
                                .foregroundStyle(board.theme.accentColor)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 2)
                                .background(board.theme.accentColor.opacity(0.14), in: Capsule())
                        }
                    }
                    Text(abbreviatedPath(project.workspaceRoot))
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.primary.opacity(0.38))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isLinked ? board.theme.accentColor.opacity(0.1) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func abbreviatedPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}

/// Board header control showing the linked T3 project.
struct T3ProjectLinkButton: View {
    let board: TaskBoard
    @Bindable var store: TaskBoardStore

    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 5) {
                T3Glyph(size: 13, tint: board.t3ProjectID == nil ? Color.orange.opacity(0.8) : board.theme.accentColor)
                if let title = board.t3ProjectTitle {
                    Text(title)
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color.primary.opacity(0.5))
                        .lineLimit(1)
                        .frame(maxWidth: 90)
                }
            }
            .padding(.horizontal, 6)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(board.t3ProjectTitle.map { "Linked to T3 project \($0)" } ?? "Link this board to a T3 Code project")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                T3ProjectList(board: board, store: store, caption: "T3 PROJECT") {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(250))
                        isPresented = false
                    }
                }
                if board.t3ProjectID != nil {
                    Divider().opacity(0.5)
                    Button("Unlink project", role: .destructive) {
                        store.linkT3Project(id: nil, title: nil, for: board.id)
                        isPresented = false
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.red.opacity(0.8))
                    .padding(12)
                }
            }
            .frame(width: 300)
        }
    }
}
