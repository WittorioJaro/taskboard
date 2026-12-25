import AppKit
import SwiftUI
import UniformTypeIdentifiers

private extension UTType {
    static let taskboardTask = UTType(exportedAs: "com.taskboard.task")
}

struct MainWindowView: View {
    @Bindable var store: TaskBoardStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    @State private var dayKey = TaskBoardStore.dayKey()
    @State private var showingCreateBoardSheet = false
    @State private var showsQueue = false
    @State private var quickTaskTitle = ""
    @State private var quickTaskAttachments: [TaskAttachment] = []
    @State private var isWindowHovered = false
    @AppStorage("didApplyCompactMainWindowSizeV1") private var didApplyCompactWindowSize = false
    @AppStorage(WindowPreferences.openMainWindowInCurrentSpaceDefaultsKey)
    private var openMainWindowInCurrentSpace = WindowPreferences.openMainWindowInCurrentSpaceDefaultValue
    @FocusState private var isQuickEntryFocused: Bool

    var body: some View {
        ZStack {
            TaskBoardBackdrop()

            VStack(alignment: .leading, spacing: 0) {
                CompactWindowHeader(
                    boards: store.boards.compactMap { store.displayBoard(for: $0.id) },
                    selectedBoardID: store.selectedBoardID,
                    showsQueue: showsQueue,
                    queueCount: store.agentTasks(.waiting).count + store.agentTasks(.working).count,
                    needsSignIn: store.needsSignIn,
                    onSelectQueue: { showsQueue = true },
                    onSelectBoard: openBoard,
                    onCreateBoard: { showingCreateBoardSheet = true },
                    onOpenSettings: { openSettings() },
                    onMoveBoard: { boardID, targetIndex, animated in
                        store.moveBoard(id: boardID, toIndex: targetIndex, animated: animated)
                    },
                    showWindowControls: isWindowHovered,
                    onCloseWindow: { mainWindow()?.performClose(nil) },
                    onMinimizeWindow: { mainWindow()?.miniaturize(nil) },
                    onZoomWindow: { mainWindow()?.zoom(nil) }
                )

                if !showsQueue {
                    QuickEntryBar(
                        taskTitle: $quickTaskTitle,
                        attachments: $quickTaskAttachments,
                        boardTitle: store.selectedBoard?.title ?? "board",
                        isQuickEntryFocused: $isQuickEntryFocused,
                        onSubmit: submitQuickTask
                    )
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .padding(.bottom, 12)
                }

                if showsQueue {
                    ScrollView {
                        QueueView(store: store, onOpenBoard: openBoard)
                            .padding(.horizontal, 16)
                            .padding(.bottom, 16)
                    }
                    .scrollIndicators(.hidden)
                } else if let selectedBoardID = store.selectedBoardID,
                   store.board(for: selectedBoardID) != nil {
                    ScrollView {
                        VStack(spacing: 0) {
                            BoardColumnView(
                                store: store,
                                boardID: selectedBoardID
                            )
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 16)
                        .id("\(selectedBoardID)-\(dayKey)")
                        .transition(.opacity.combined(with: .move(edge: .trailing)))
                    }
                    .scrollIndicators(.hidden)
                    .animation(.spring(response: 0.3, dampingFraction: 0.88), value: selectedBoardID)
                } else {
                    ContentUnavailableView(
                        "No board selected",
                        systemImage: "rectangle.stack",
                        description: Text("Create a board to start collecting tasks.")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .foregroundStyle(Color.primary.opacity(0.52))
                }
            }
            .ignoresSafeArea(.container, edges: .top)
        }
        .background {
            WindowHoverSensor { isHovering in
                withAnimation(.easeOut(duration: 0.14)) {
                    isWindowHovered = isHovering
                }
            }
        }
        .sheet(isPresented: $showingCreateBoardSheet) {
            CreateBoardSheet(store: store, isPresented: $showingCreateBoardSheet)
        }
        .task {
            ensureSelectedBoard()
            requestQuickEntryFocus()
        }
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                dayKey = TaskBoardStore.dayKey()
            }
        }
        .onChange(of: showingCreateBoardSheet) { _, isPresented in
            if !isPresented {
                requestQuickEntryFocus()
            }
        }
        .onChange(of: store.selectedBoardID) { _, _ in showsQueue = false }
        .onChange(of: store.boards.count) { _, _ in
            ensureSelectedBoard()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            requestQuickEntryFocus()
        }
        .onReceive(NotificationCenter.default.publisher(for: .cloudKitDataDidChange)) { _ in
            store.handleRemoteNotification()
        }
        .onChange(of: openMainWindowInCurrentSpace) { _, isEnabled in
            guard let mainWindow = mainWindow() else { return }
            MainWindowSpaceBehavior.apply(to: mainWindow, enabled: isEnabled)
        }
        .onAppear {
            Task { @MainActor in
                NSApp.activate(ignoringOtherApps: true)
                configureFloatingWindow()
            }
            QuickCaptureController.shared.installWindowActions(
                openCaptureWindow: {
                    openWindow(id: SceneID.quickCaptureWindow)
                },
                openSettings: {
                    openSettings()
                }
            )
        }
    }

    private func configureFloatingWindow() {
        guard let mainWindow = mainWindow() else { return }

        mainWindow.title = ""
        mainWindow.titleVisibility = .hidden
        mainWindow.titlebarAppearsTransparent = true
        mainWindow.titlebarSeparatorStyle = .none
        mainWindow.styleMask.insert(.fullSizeContentView)
        mainWindow.backgroundColor = NSColor(
            srgbRed: 12.0 / 255.0,
            green: 15.0 / 255.0,
            blue: 19.0 / 255.0,
            alpha: 1
        )
        mainWindow.isMovableByWindowBackground = false
        mainWindow.hasShadow = true
        mainWindow.standardWindowButton(.closeButton)?.isHidden = true
        mainWindow.standardWindowButton(.miniaturizeButton)?.isHidden = true
        mainWindow.standardWindowButton(.zoomButton)?.isHidden = true
        MainWindowSpaceBehavior.apply(to: mainWindow, enabled: openMainWindowInCurrentSpace)

        if !didApplyCompactWindowSize {
            mainWindow.setContentSize(NSSize(width: 390, height: 700))
            mainWindow.center()
            didApplyCompactWindowSize = true
        }
    }

    private func mainWindow() -> NSWindow? {
        MainWindowSpaceBehavior.mainWindow()
            ?? NSApp.keyWindow
            ?? NSApp.windows.first
    }

    private func openBoard(_ id: TaskBoard.ID) {
        showsQueue = false
        store.selectBoard(id: id)
    }

    private func ensureSelectedBoard() {
        if store.selectedBoardID == nil {
            store.selectedBoardID = store.boards.first?.id
        }
    }

    private func requestQuickEntryFocus() {
        guard !showingCreateBoardSheet else {
            return
        }

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(160))
            isQuickEntryFocused = true
        }
    }

    private func submitQuickTask() {
        let trimmed = quickTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            requestQuickEntryFocus()
            return
        }

        guard let boardID = store.selectedBoardID ?? store.boards.first?.id else {
            return
        }

        store.selectBoard(id: boardID)
        store.addTask(to: boardID, title: trimmed, attachments: quickTaskAttachments)
        quickTaskTitle = ""
        quickTaskAttachments = []
        requestQuickEntryFocus()
    }
}

private struct WindowHoverSensor: NSViewRepresentable {
    let onHoverChanged: (Bool) -> Void

    func makeNSView(context: Context) -> WindowHoverTrackingView {
        let view = WindowHoverTrackingView()
        view.onHoverChanged = onHoverChanged
        return view
    }

    func updateNSView(_ nsView: WindowHoverTrackingView, context: Context) {
        nsView.onHoverChanged = onHoverChanged
    }
}

private final class WindowHoverTrackingView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    private var hoverTrackingArea: NSTrackingArea?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        onHoverChanged?(window.frame.contains(NSEvent.mouseLocation))
    }

    override func updateTrackingAreas() {
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }

        let hoverTrackingArea = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(hoverTrackingArea)
        self.hoverTrackingArea = hoverTrackingArea
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }
}

private struct WindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowDragHandleView {
        WindowDragHandleView()
    }

    func updateNSView(_ nsView: WindowDragHandleView, context: Context) {}
}

private final class WindowDragHandleView: NSView {
    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

private struct BoardTabDragSession {
    let token = UUID()
    let boardID: TaskBoard.ID
    let originIndex: Int
    var targetIndex: Int
    var startLocation: CGPoint
    var latestLocation: CGPoint
    var isReordering = false
    var translationX: CGFloat = 0
    var holdTask: Task<Void, Never>?

    var totalTranslation: CGSize {
        CGSize(
            width: latestLocation.x - startLocation.x,
            height: latestLocation.y - startLocation.y
        )
    }
}

private struct CompactWindowHeader: View {
    nonisolated private static let tabStripCoordinateSpace = "compactBoardTabStrip"

    let boards: [TaskBoard]
    let selectedBoardID: TaskBoard.ID?
    let showsQueue: Bool
    let queueCount: Int
    let needsSignIn: Bool
    let onSelectQueue: () -> Void
    let onSelectBoard: (TaskBoard.ID) -> Void
    let onCreateBoard: () -> Void
    let onOpenSettings: () -> Void
    let onMoveBoard: (TaskBoard.ID, Int, Bool) -> Void
    let showWindowControls: Bool
    let onCloseWindow: () -> Void
    let onMinimizeWindow: () -> Void
    let onZoomWindow: () -> Void

    @State private var isTitleBarHovered = false
    @State private var tabFrames: [TaskBoard.ID: CGRect] = [:]
    @State private var dragSession: BoardTabDragSession?
    @State private var settlingBoardID: TaskBoard.ID?
    @State private var settlingOffsetX: CGFloat = 0
    @State private var didPushDragCursor = false
    @State private var ignoredControlPress = false
    @GestureState private var activeGestureBoardID: TaskBoard.ID?

    private var windowControlsAreVisible: Bool {
        showWindowControls || isTitleBarHovered
    }

    private var boardIDs: [TaskBoard.ID] {
        boards.map(\.id)
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                WindowDragHandle()
                    .frame(width: 180, height: 30)

                Text("taskboard")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.primary.opacity(0.5))
                    .allowsHitTesting(false)

                HStack(spacing: 0) {
                    HStack(spacing: 8) {
                        WindowControlButton(
                            color: Color(red: 1, green: 0.37, blue: 0.34),
                            systemImage: "xmark",
                            help: "Close",
                            action: onCloseWindow
                        )
                        WindowControlButton(
                            color: Color(red: 1, green: 0.74, blue: 0.18),
                            systemImage: "minus",
                            help: "Minimize",
                            action: onMinimizeWindow
                        )
                        WindowControlButton(
                            color: Color(red: 0.16, green: 0.78, blue: 0.29),
                            systemImage: "plus",
                            help: "Zoom",
                            action: onZoomWindow
                        )
                    }
                    .opacity(windowControlsAreVisible ? 1 : 0)
                    .allowsHitTesting(windowControlsAreVisible)

                    Spacer()

                    if needsSignIn {
                        Button(action: onOpenSettings) {
                            Text("Sign in to sync")
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .foregroundStyle(Color.black)
                                .padding(.horizontal, 9)
                                .frame(height: 20)
                                .background(Color.orange, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("This Mac is not syncing. Enter your password under Firebase Sync in Settings.")
                        .padding(.trailing, 6)
                    }

                    UpdateButton()

                    Button(action: onOpenSettings) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color.primary.opacity(0.44))
                            .frame(width: 28, height: 26)
                    }
                    .buttonStyle(.plain)
                    .help("Settings")
                }
                .padding(.horizontal, 12)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .contentShape(Rectangle())
            .onHover { isHovering in
                withAnimation(.easeOut(duration: 0.12)) {
                    isTitleBarHovered = isHovering
                }
            }

            HStack(spacing: 0) {
                QueueTab(count: queueCount, isSelected: showsQueue, action: onSelectQueue)
                    .padding(.leading, 16)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: BoardTabReorderLayout.tabSpacing) {
                        ForEach(Array(boards.enumerated()), id: \.element.id) { index, board in
                            let isReorderingThisTab = dragSession?.boardID == board.id && dragSession?.isReordering == true
                            let isSettlingThisTab = settlingBoardID == board.id && abs(settlingOffsetX) > 0.5
                            let offsetX = tabOffsetX(for: board.id, index: index)

                            BoardTab(
                                board: board,
                                isSelected: !showsQueue && selectedBoardID == board.id,
                                isReordering: isReorderingThisTab,
                                onSelect: { onSelectBoard(board.id) }
                            )
                            .onGeometryChange(for: CGRect.self) { proxy in
                                proxy.frame(in: .named(Self.tabStripCoordinateSpace))
                            } action: { frame in
                                tabFrames[board.id] = frame
                            }
                            .offset(x: offsetX)
                            .scaleEffect(isReorderingThisTab ? 1.04 : 1.0)
                            .zIndex(isReorderingThisTab ? 10 : (isSettlingThisTab ? 5 : 0))
                            .gesture(tabGesture(for: board.id))
                            .contextMenu {
                                if boards.count > 1 {
                                    Button("Move Left") {
                                        onMoveBoard(board.id, index - 1, true)
                                    }
                                    .disabled(index == 0)

                                    Button("Move Right") {
                                        onMoveBoard(board.id, index + 1, true)
                                    }
                                    .disabled(index == boards.count - 1)
                                }
                            }
                        }

                        Button(action: onCreateBoard) {
                            Image(systemName: "plus")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Color.primary.opacity(0.48))
                                .frame(width: 28, height: 28)
                                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                        .help("New board")
                    }
                    .padding(.leading, 8)
                    .padding(.trailing, 16)
                    .padding(.vertical, 9)
                    .coordinateSpace(name: Self.tabStripCoordinateSpace)
                }
            }

            Rectangle()
                .fill(Color.primary.opacity(0.06))
                .frame(height: 1)
        }
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.96))
        .onChange(of: activeGestureBoardID) { oldValue, newValue in
            if oldValue != nil, newValue == nil, dragSession != nil {
                cancelDragSession()
            }
        }
        .onChange(of: boardIDs) { _, newIDs in
            let validIDs = Set(newIDs)
            tabFrames = tabFrames.filter { validIDs.contains($0.key) }
            if dragSession != nil {
                cancelDragSession()
            }
        }
        .onDisappear {
            cancelDragSession()
        }
    }

    private func tabGesture(for boardID: TaskBoard.ID) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.tabStripCoordinateSpace))
            .updating($activeGestureBoardID) { _, state, _ in
                state = boardID
            }
            .onChanged { value in
                handleDragChanged(value, for: boardID)
            }
            .onEnded { value in
                handleDragEnded(value, for: boardID)
            }
    }

    private func currentReorderLayout(for session: BoardTabDragSession) -> BoardTabReorderLayout? {
        let frames = boards.compactMap { tabFrames[$0.id] }
        guard frames.count == boards.count else { return nil }
        return BoardTabReorderLayout(frames: frames, draggedIndex: session.originIndex)
    }

    private func tabOffsetX(for boardID: TaskBoard.ID, index: Int) -> CGFloat {
        if let session = dragSession, session.isReordering {
            if let layout = currentReorderLayout(for: session) {
                return layout.offsetX(for: index, targetIndex: session.targetIndex, translationX: session.translationX)
            }
            return session.boardID == boardID ? session.translationX : 0
        }
        if settlingBoardID == boardID {
            return settlingOffsetX
        }
        return 0
    }

    private func handleDragChanged(_ value: DragGesture.Value, for boardID: TaskBoard.ID) {
        if dragSession == nil {
            if ignoredControlPress {
                return
            }
            if NSEvent.modifierFlags.contains(.control) {
                ignoredControlPress = true
                return
            }
            guard let originIndex = boards.firstIndex(where: { $0.id == boardID }) else {
                return
            }

            settlingBoardID = nil
            settlingOffsetX = 0

            var session = BoardTabDragSession(
                boardID: boardID,
                originIndex: originIndex,
                targetIndex: originIndex,
                startLocation: value.startLocation,
                latestLocation: value.location
            )

            if boards.count > 1 {
                let token = session.token
                session.holdTask = Task { @MainActor in
                    do {
                        try await Task.sleep(for: BoardTabReorderLayout.holdDuration)
                    } catch {
                        return
                    }
                    guard let current = dragSession,
                          current.token == token,
                          !current.isReordering,
                          boards.count > 1,
                          BoardTabReorderLayout.shouldActivateByHold(translation: current.totalTranslation) else {
                        return
                    }
                    activateReordering(initialTranslationX: current.totalTranslation.width)
                }
            }

            dragSession = session
            return
        }

        guard var session = dragSession, session.boardID == boardID else { return }
        session.latestLocation = value.location
        let translation = session.totalTranslation

        if !session.isReordering {
            dragSession = session
            if boards.count > 1, BoardTabReorderLayout.shouldActivateByDrag(translation: translation) {
                activateReordering(initialTranslationX: translation.width)
            }
            return
        }

        if let layout = currentReorderLayout(for: session) {
            let clamped = layout.clampedTranslation(for: translation.width)
            session.translationX = clamped
            let nextTarget = layout.targetIndex(forTranslationX: clamped, currentTargetIndex: session.targetIndex)
            if nextTarget != session.targetIndex {
                dragSession = session
                withAnimation(.spring(response: 0.25, dampingFraction: 0.86)) {
                    dragSession?.targetIndex = nextTarget
                }
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                return
            }
        } else {
            session.translationX = translation.width
        }

        dragSession = session
    }

    private func activateReordering(initialTranslationX: CGFloat) {
        guard var session = dragSession, !session.isReordering else { return }
        session.holdTask?.cancel()
        session.holdTask = nil

        let clamped: CGFloat
        let nextTarget: Int
        if let layout = currentReorderLayout(for: session) {
            clamped = layout.clampedTranslation(for: initialTranslationX)
            nextTarget = layout.targetIndex(forTranslationX: clamped, currentTargetIndex: session.targetIndex)
        } else {
            clamped = initialTranslationX
            nextTarget = session.targetIndex
        }

        session.isReordering = true
        session.translationX = clamped
        session.targetIndex = nextTarget

        setReorderingCursor(true)
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)

        withAnimation(.spring(response: 0.2, dampingFraction: 0.84)) {
            dragSession = session
        }
    }

    private func handleDragEnded(_ value: DragGesture.Value, for boardID: TaskBoard.ID) {
        if ignoredControlPress {
            ignoredControlPress = false
            return
        }

        guard var session = dragSession, session.boardID == boardID else {
            // Trackpad tap-to-click can occasionally deliver onEnded without a preceding onChanged.
            if !NSEvent.modifierFlags.contains(.control),
               BoardTabReorderLayout.shouldSelectOnRelease(
                endLocation: value.location,
                tabFrame: tabFrames[boardID],
                didReorder: false,
                didMoveSlot: false,
                totalTranslation: value.translation
               ) {
                onSelectBoard(boardID)
            }
            return
        }

        session.holdTask?.cancel()
        session.holdTask = nil
        session.latestLocation = value.location
        setReorderingCursor(false)

        let didMoveSlot = session.isReordering && session.targetIndex != session.originIndex
        if didMoveSlot {
            let residual = currentReorderLayout(for: session)?
                .settlingResidualX(forTranslationX: session.translationX, targetIndex: session.targetIndex) ?? 0
            let movedBoardID = session.boardID
            let destinationIndex = session.targetIndex

            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                dragSession = nil
                settlingBoardID = movedBoardID
                settlingOffsetX = residual
            }
            onMoveBoard(movedBoardID, destinationIndex, false)

            Task { @MainActor in
                withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                    settlingOffsetX = 0
                }
            }
            return
        }

        let shouldSelect = BoardTabReorderLayout.shouldSelectOnRelease(
            endLocation: value.location,
            tabFrame: tabFrames[boardID],
            didReorder: session.isReordering,
            didMoveSlot: false,
            totalTranslation: session.totalTranslation
        )

        if session.isReordering {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                dragSession = nil
            }
        } else {
            dragSession = nil
        }

        if shouldSelect {
            onSelectBoard(boardID)
        }
    }

    private func cancelDragSession() {
        ignoredControlPress = false
        dragSession?.holdTask?.cancel()
        setReorderingCursor(false)
        if dragSession?.isReordering == true {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                dragSession = nil
            }
        } else {
            dragSession = nil
        }
    }

    private func setReorderingCursor(_ active: Bool) {
        if active, !didPushDragCursor {
            NSCursor.closedHand.push()
            didPushDragCursor = true
        } else if !active, didPushDragCursor {
            NSCursor.pop()
            didPushDragCursor = false
        }
    }
}

private struct WindowControlButton: View {
    let color: Color
    let systemImage: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(color)
                .frame(width: 11, height: 11)
                .overlay {
                    Image(systemName: systemImage)
                        .font(.system(size: 5, weight: .black))
                        .foregroundStyle(Color.black.opacity(0.58))
                }
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

private struct BoardTab: View {
    let board: TaskBoard
    let isSelected: Bool
    let isReordering: Bool
    let onSelect: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(board.theme.accentColor)
                .frame(width: 6, height: 6)
                .shadow(color: board.theme.accentColor.opacity(isSelected || isReordering ? 0.8 : 0), radius: 4)

            Text(board.title)
                .lineLimit(1)

            if board.openTasks.count > 0 {
                Text("\(board.openTasks.count)")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(isSelected || isReordering ? board.theme.accentColor : Color.primary.opacity(0.3))
            }
        }
        .font(.system(size: 11, weight: isSelected || isReordering ? .semibold : .medium, design: .rounded))
        .foregroundStyle(isSelected || isReordering ? Color.primary.opacity(0.94) : Color.primary.opacity(0.46))
        .padding(.horizontal, 11)
        .frame(height: 28)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(
                    isReordering
                        ? Color(nsColor: .windowBackgroundColor)
                        : (isSelected ? Color.primary.opacity(0.075) : (isHovered ? Color.primary.opacity(0.035) : Color.clear))
                )
                .overlay {
                    if isReordering {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.11))
                    }
                }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(
                    isReordering
                        ? board.theme.accentColor.opacity(0.55)
                        : (isSelected ? Color.primary.opacity(0.08) : Color.clear),
                    lineWidth: 1
                )
        }
        .shadow(color: isReordering ? Color.black.opacity(0.26) : .clear, radius: isReordering ? 8 : 0, y: isReordering ? 3 : 0)
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { hovering in
            isHovered = hovering
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "Select \(board.title)", onSelect)
    }
}

private struct QuickEntryBar: View {
    @Binding var taskTitle: String
    @Binding var attachments: [TaskAttachment]
    let boardTitle: String
    let isQuickEntryFocused: FocusState<Bool>.Binding
    let onSubmit: () -> Void

    private var isSubmitDisabled: Bool {
        taskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.primary.opacity(0.32))
                    .frame(width: 28, height: 28)

                taskComposer

                Button(action: pasteAttachment) {
                    Image(systemName: "paperclip")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.42))
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .help("Paste image from clipboard")

                submitButton
            }

            AttachmentDraftStrip(attachments: attachments) { attachment in
                attachments.removeAll { $0.id == attachment.id }
                TaskAttachmentStore.delete(attachment)
            }
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Color.primary.opacity(0.045))
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .stroke(Color.primary.opacity(0.07), lineWidth: 1)
                )
        )
    }

    private var taskComposer: some View {
        TextField("Add a task to \(boardTitle)", text: $taskTitle, axis: .vertical)
            .textFieldStyle(.plain)
            .font(.system(size: 13, weight: .medium, design: .rounded))
            .foregroundStyle(.primary)
            .focused(isQuickEntryFocused)
            .lineLimit(1...3)
            .taskSubmitBehavior(onSubmit: onSubmit)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 30, alignment: .topLeading)
        .onKeyPress("v", phases: [.down]) { keyPress in
            guard keyPress.modifiers == .command, TaskPasteboard.hasImage() else {
                return .ignored
            }
            pasteAttachment()
            return .handled
        }
    }

    private func pasteAttachment() {
        TaskPasteboard.paste(title: &taskTitle, attachments: &attachments)
    }

    private var submitButton: some View {
        Button(action: onSubmit) {
            Image(systemName: "arrow.up")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                .frame(width: 30, height: 30)
                .background(Color.primary, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isSubmitDisabled)
        .opacity(isSubmitDisabled ? 0.45 : 1)
    }

}

private struct BoardColumnView: View {
    @Bindable var store: TaskBoardStore
    let boardID: TaskBoard.ID

    @State private var inlineTaskTitle = ""
    @State private var inlineTaskAttachments: [TaskAttachment] = []
    @State private var isAddingInlineTask = false
    @State private var draggedTaskID: TaskItem.ID?
    @State private var targetedStatus: TaskStatus?
    @State private var showingDeleteConfirmation = false
    @FocusState private var isInlineTaskFocused: Bool

    private var board: TaskBoard? {
        store.displayBoard(for: boardID)
    }

    var body: some View {
        if let board {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(board.title)
                            .font(.system(size: 16, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color.primary.opacity(0.94))
                            .lineLimit(1)

                        Text(board.isTodayBoard ? "Selected from your projects · drag to prioritize" : "\(board.openTasks.count) active · \(board.completedCount) archived")
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color.primary.opacity(0.34))
                    }

                    Spacer(minLength: 8)

                    if !board.isTodayBoard {
                        T3ProjectLinkButton(board: board, store: store)
                    }

                    Menu {
                        if let boardIndex = store.boards.firstIndex(where: { $0.id == board.id }),
                           store.boards.count > 1 {
                            Button("Move board left") {
                                store.moveBoard(id: board.id, toIndex: boardIndex - 1)
                            }
                            .disabled(boardIndex == 0)

                            Button("Move board right") {
                                store.moveBoard(id: board.id, toIndex: boardIndex + 1)
                            }
                            .disabled(boardIndex == store.boards.count - 1)

                            Divider()
                        }

                        Button(board.isPinned ? "Unpin board" : "Pin board") {
                            store.toggleBoardPin(id: board.id)
                        }

                        Button("Delete board", role: .destructive) {
                            showingDeleteConfirmation = true
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Color.primary.opacity(0.4))
                            .frame(width: 28, height: 28)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
                .padding(.top, 13)
                .padding(.bottom, 13)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(Color.primary.opacity(0.055))
                        .frame(height: 1)
                }

                let doneTasks = tasks(in: .done, for: board)
                let runningTasks = tasks(in: .running, for: board)
                let todoTasks = tasks(in: .todo, for: board)

                TaskLaneDropZone(
                    tint: .green,
                    isTargeted: laneTargetBinding(for: .done),
                    onEnter: { moveDraggedTask(to: .done) },
                    onDrop: { performStatusDrop(to: .done) }
                ) {
                    TaskSectionHeader(
                        title: "DONE",
                        count: doneTasks.count,
                        systemImage: "checkmark",
                        tint: .green
                    )
                    TaskSectionSurface(
                        isEmpty: doneTasks.isEmpty,
                        emptyText: emptyText(for: .done)
                    ) {
                        ForEach(doneTasks) { task in
                            MinimalTaskRow(
                                board: store.sourceBoard(for: task.id) ?? board,
                                task: task,
                                showsProject: board.isTodayBoard,
                                isCopied: store.copiedTaskID == task.id,
                                onCopy: { store.copyTask(task) },
                                store: store,
                                onDone: {
                                    store.markTaskDone(taskID: task.id, in: store.sourceBoard(for: task.id)?.id ?? board.id)
                                },
                                onRename: { newTitle in
                                    store.renameTask(taskID: task.id, in: store.sourceBoard(for: task.id)?.id ?? board.id, title: newTitle)
                                },
                                isDragged: draggedTaskID == task.id,
                                onDragStart: { draggedTaskID = task.id }
                            )
                        }
                    }
                }

                TaskLaneDropZone(
                    tint: board.theme.accentColor,
                    isTargeted: laneTargetBinding(for: .running),
                    onEnter: { moveDraggedTask(to: .running) },
                    onDrop: { performStatusDrop(to: .running) }
                ) {
                    TaskSectionHeader(
                        title: "RUNNING",
                        count: runningTasks.count,
                        systemImage: "waveform.path",
                        tint: board.theme.accentColor
                    )
                    TaskSectionSurface(
                        isEmpty: runningTasks.isEmpty,
                        emptyText: emptyText(for: .running)
                    ) {
                        ForEach(runningTasks) { task in
                            MinimalTaskRow(
                                board: store.sourceBoard(for: task.id) ?? board,
                                task: task,
                                showsProject: board.isTodayBoard,
                                isCopied: store.copiedTaskID == task.id,
                                onCopy: { store.copyTask(task) },
                                store: store,
                                onDone: {
                                    store.markTaskDone(taskID: task.id, in: store.sourceBoard(for: task.id)?.id ?? board.id)
                                },
                                onRename: { newTitle in
                                    store.renameTask(taskID: task.id, in: store.sourceBoard(for: task.id)?.id ?? board.id, title: newTitle)
                                },
                                isDragged: draggedTaskID == task.id,
                                onDragStart: { draggedTaskID = task.id }
                            )
                        }
                    }
                }

                TaskLaneDropZone(
                    tint: Color.primary.opacity(0.48),
                    isTargeted: laneTargetBinding(for: .todo),
                    onEnter: { moveDraggedTask(to: .todo) },
                    onDrop: { performStatusDrop(to: .todo) }
                ) {
                    TaskSectionHeader(
                        title: "TODO",
                        count: todoTasks.count,
                        systemImage: "circle",
                        tint: Color.primary.opacity(0.48)
                    )
                    TaskSectionSurface(
                        isEmpty: todoTasks.isEmpty,
                        emptyText: emptyText(for: .todo)
                    ) {
                        ForEach(todoTasks) { task in
                            MinimalTaskRow(
                                board: store.sourceBoard(for: task.id) ?? board,
                                task: task,
                                showsProject: board.isTodayBoard,
                                isCopied: store.copiedTaskID == task.id,
                                onCopy: { store.copyTask(task) },
                                store: store,
                                onDone: {
                                    store.markTaskDone(taskID: task.id, in: store.sourceBoard(for: task.id)?.id ?? board.id)
                                },
                                onRename: { newTitle in
                                    store.renameTask(taskID: task.id, in: store.sourceBoard(for: task.id)?.id ?? board.id, title: newTitle)
                                },
                                isDragged: draggedTaskID == task.id,
                                onDragStart: { draggedTaskID = task.id }
                            )
                            .onDrop(
                                of: [UTType.taskboardTask],
                                delegate: TaskReorderDropDelegate(
                                    store: store,
                                    boardID: board.id,
                                    targetTaskID: task.id,
                                    draggedTaskID: $draggedTaskID
                                )
                            )
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                }

                InlineTaskEntryRow(
                    board: board,
                    taskTitle: $inlineTaskTitle,
                    attachments: $inlineTaskAttachments,
                    isAdding: $isAddingInlineTask,
                    isFocused: $isInlineTaskFocused,
                    onBegin: beginInlineEntry,
                    onSubmit: submitInlineTask,
                    onCancel: cancelInlineEntry
                )
                .padding(.top, 8)
                .padding(.bottom, 10)
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.9), value: board.tasks)
            .onChange(of: draggedTaskID) { _, newValue in
                guard let newValue else { return }
                let originLane = currentLane(of: newValue)
                Task { @MainActor in
                    while draggedTaskID == newValue, NSEvent.pressedMouseButtons & 0x1 != 0 {
                        try? await Task.sleep(for: .milliseconds(120))
                    }
                    try? await Task.sleep(for: .milliseconds(200))
                    if draggedTaskID == newValue {
                        if let originLane {
                            store.moveTask(taskID: newValue, in: store.sourceBoard(for: newValue)?.id ?? boardID, to: originLane)
                        }
                        draggedTaskID = nil
                        targetedStatus = nil
                    }
                }
            }
            .alert("Delete board?", isPresented: $showingDeleteConfirmation) {
                Button("Delete", role: .destructive) {
                    store.deleteBoard(id: board.id)
                }

                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This will permanently remove \"\(board.title)\" and every task inside it.")
            }
            .onChange(of: isInlineTaskFocused) { _, isFocused in
                if !isFocused && inlineTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    isAddingInlineTask = false
                }
            }
        }
    }

    private func tasks(in lane: TaskStatus, for board: TaskBoard) -> [TaskItem] {
        board.openTasks.filter { ($0.statusOverride ?? .todo) == lane }
    }

    private func laneTargetBinding(for status: TaskStatus) -> Binding<Bool> {
        Binding(
            get: { targetedStatus == status },
            set: { isTargeted in
                if isTargeted {
                    targetedStatus = status
                } else if targetedStatus == status {
                    targetedStatus = nil
                }
            }
        )
    }

    private func moveDraggedTask(to status: TaskStatus) {
        guard let draggedTaskID else { return }
        store.moveTask(taskID: draggedTaskID, in: store.sourceBoard(for: draggedTaskID)?.id ?? boardID, to: status)
    }

    private func performStatusDrop(to status: TaskStatus) -> Bool {
        guard let draggedTaskID else { return false }
        store.moveTask(taskID: draggedTaskID, in: store.sourceBoard(for: draggedTaskID)?.id ?? boardID, to: status)
        self.draggedTaskID = nil
        targetedStatus = nil
        return true
    }

    private func currentLane(of taskID: TaskItem.ID) -> TaskStatus? {
        guard let board else { return nil }
        for lane in [TaskStatus.done, .running, .todo]
        where tasks(in: lane, for: board).contains(where: { $0.id == taskID }) {
            return lane
        }
        return nil
    }

    private func emptyText(for lane: TaskStatus) -> String {
        switch lane {
        case .todo: "Nothing waiting. You’re clear."
        case .running: "No tasks are running right now."
        case .done: "Drop finished tasks here."
        }
    }

    private func beginInlineEntry() {
        store.selectBoard(id: boardID)
        if let board, !board.isExpanded {
            store.toggleBoardExpansion(id: board.id)
        }

        isAddingInlineTask = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            isInlineTaskFocused = true
        }
    }

    private func cancelInlineEntry() {
        inlineTaskAttachments.forEach(TaskAttachmentStore.delete)
        inlineTaskTitle = ""
        inlineTaskAttachments = []
        isAddingInlineTask = false
        isInlineTaskFocused = false
    }

    private func submitInlineTask() {
        let trimmed = inlineTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            cancelInlineEntry()
            return
        }

        store.selectBoard(id: boardID)
        store.addTask(to: boardID, title: trimmed, attachments: inlineTaskAttachments)
        inlineTaskTitle = ""
        inlineTaskAttachments = []

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            isInlineTaskFocused = true
        }
    }
}

struct TaskSectionHeader: View {
    let title: String
    let count: Int
    let systemImage: String
    let tint: Color

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 16, height: 16)

            Text(title)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .tracking(1.1)
                .foregroundStyle(Color.primary.opacity(0.48))

            Spacer()

            Text("\(count)")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(count == 0 ? Color.primary.opacity(0.24) : tint)
        }
        .padding(.bottom, 7)
    }
}

struct TaskSectionSurface<Content: View>: View {
    let isEmpty: Bool
    let emptyText: String
    @ViewBuilder let content: Content

    var body: some View {
        Group {
            if isEmpty {
                Text(emptyText)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.primary.opacity(0.25))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 26)
                    .padding(.vertical, 9)
            } else {
                VStack(spacing: 0) {
                    content
                }
            }
        }
    }
}

private struct TaskLaneDropZone<Content: View>: View {
    let tint: Color
    @Binding var isTargeted: Bool
    let onEnter: () -> Void
    let onDrop: () -> Bool
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(tint.opacity(isTargeted ? 0.065 : 0))
                .padding(.horizontal, -8)
        }
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(tint)
                .frame(width: 3)
                .padding(.vertical, 3)
                .offset(x: -11)
                .opacity(isTargeted ? 1 : 0)
        }
        .padding(.top, 16)
        .animation(.easeOut(duration: 0.14), value: isTargeted)
        .onDrop(
            of: [UTType.taskboardTask],
            delegate: TaskLaneDropDelegate(
                isTargeted: $isTargeted,
                onEnter: onEnter,
                onFinish: onDrop
            )
        )
    }
}

private struct TaskLaneDropDelegate: DropDelegate {
    @Binding var isTargeted: Bool
    let onEnter: () -> Void
    let onFinish: () -> Bool

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [UTType.taskboardTask])
    }

    func dropEntered(info: DropInfo) {
        isTargeted = true
        onEnter()
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        return onFinish()
    }
}

private struct InlineTaskEntryRow: View {
    let board: TaskBoard
    @Binding var taskTitle: String
    @Binding var attachments: [TaskAttachment]
    @Binding var isAdding: Bool
    let isFocused: FocusState<Bool>.Binding
    let onBegin: () -> Void
    let onSubmit: () -> Void
    let onCancel: () -> Void

    var body: some View {
        Group {
            if isAdding {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "circle")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(Color.primary.opacity(0.28))
                        .frame(width: 14)
                        .padding(.top, 10)

                    VStack(alignment: .leading, spacing: 8) {
                        TextField("New task", text: $taskTitle, axis: .vertical)
                            .textFieldStyle(.plain)
                            .font(.system(size: 14, weight: .medium, design: .rounded))
                            .foregroundStyle(.primary.opacity(0.92))
                            .focused(isFocused)
                            .lineLimit(1...8)
                            .taskSubmitBehavior(onSubmit: onSubmit)
                            .onKeyPress("v", phases: [.down]) { keyPress in
                                guard keyPress.modifiers == .command, TaskPasteboard.hasImage() else {
                                    return .ignored
                                }
                                pasteAttachment()
                                return .handled
                            }
                            .padding(.top, 7)

                        AttachmentDraftStrip(attachments: attachments) { attachment in
                            attachments.removeAll { $0.id == attachment.id }
                            TaskAttachmentStore.delete(attachment)
                        }
                    }

                    Button(action: pasteAttachment) {
                        Image(systemName: "paperclip")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Color.primary.opacity(0.56))
                            .frame(width: 28, height: 28)
                            .background(Color.primary.opacity(0.05), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Paste image from clipboard")
                    .padding(.top, 6)

                    Button(action: onSubmit) {
                        Text("ADD")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(board.theme.accentColor, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .opacity(taskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.55 : 1)
                    .padding(.top, 6)

                    Button(action: onCancel) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color.primary.opacity(0.42))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 8)
                }
                .padding(.vertical, 10)
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(Color.primary.opacity(0.055))
                        .frame(height: 1)
                }
            } else {
                Button(action: onBegin) {
                    HStack(spacing: 12) {
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color.primary.opacity(0.36))
                            .frame(width: 14)

                        Text("Click to add a task")
                            .font(.system(size: 13, weight: .medium, design: .rounded))
                            .foregroundStyle(Color.primary.opacity(0.42))

                        Spacer()
                    }
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(Color.primary.opacity(0.045))
                        .frame(height: 1)
                }
            }
        }
    }

    private func pasteAttachment() {
        TaskPasteboard.paste(title: &taskTitle, attachments: &attachments)
    }
}

private struct MinimalTaskRow: View {
    let board: TaskBoard
    let task: TaskItem
    var showsProject: Bool = false
    let isCopied: Bool
    let onCopy: () -> Void
    @Bindable var store: TaskBoardStore
    let onDone: () -> Void
    let onRename: (String) -> Void
    let isDragged: Bool
    let onDragStart: () -> Void

    @State private var draftTitle = ""
    @State private var isEditingTitle = false
    @FocusState private var isTitleFocused: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Button(action: onDone) {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(Color.primary.opacity(0.4))
            }
            .buttonStyle(.plain)
            .help("Mark done")

            VStack(alignment: .leading, spacing: 8) {
                Group {
                    if isEditingTitle {
                    TextField("Task title", text: $draftTitle, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(.primary.opacity(0.96))
                        .focused($isTitleFocused)
                        .lineLimit(2...10)
                        .onExitCommand(perform: cancelTitleEdit)
                    } else {
                    Text(task.title)
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(.primary.opacity(0.92))
                        .lineLimit(nil)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2, perform: beginTitleEdit)
                        .help("Double-click to edit · Drag to change status or copy text")
                        .accessibilityAddTraits(.isButton)
                    }
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        projectLabel
                        deadlineButton
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        projectLabel
                        deadlineButton
                    }
                }

                AttachmentDraftStrip(attachments: task.attachments)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 10)

            Button(action: onCopy) {
                Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(isCopied ? Color.black : board.theme.accentColor)
                    .frame(width: 26, height: 26)
                    .background(
                        isCopied ? board.theme.accentColor : Color.clear,
                        in: RoundedRectangle(cornerRadius: 8)
                    )
            }
            .buttonStyle(.plain)
            .help(isCopied ? "Copied" : "Copy task")

            if !board.isTodayBoard {
                Button {
                    store.planTask(taskID: task.id, in: board.id,
                                   for: task.plannedFor == TaskBoardStore.dayKey() ? nil : .now)
                } label: {
                    Image(systemName: task.plannedFor == TaskBoardStore.dayKey() ? "sun.max.fill" : "sun.max")
                        .font(.system(size: 11))
                        .foregroundStyle(task.plannedFor == TaskBoardStore.dayKey() ? board.theme.accentColor : Color.primary.opacity(0.35))
                }
                .buttonStyle(.plain)
                .help(task.plannedFor == TaskBoardStore.dayKey() ? "Remove from Today" : "Plan for Today")
            }

            TaskQueueButton(board: board, task: task, store: store)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.primary.opacity(0.045))
                .frame(height: 1)
                .padding(.leading, 26)
        }
        .opacity(isDragged ? 0.3 : 1)
        .animation(.easeOut(duration: 0.15), value: isDragged)
        .onDrag {
            onDragStart()
            ExternalDragPreviewController.shared.begin(
                title: task.title,
                accent: board.theme.accentColor
            )
            return taskDragProvider()
        } preview: {
            DragPreview()
        }
        .onAppear {
            draftTitle = task.title
        }
        .onChange(of: task.title) { _, newValue in
            if !isEditingTitle {
                draftTitle = newValue
            }
        }
        .onChange(of: isTitleFocused) { _, isFocused in
            if !isFocused && isEditingTitle {
                commitTitleEdit()
            }
        }
    }

    @ViewBuilder private var projectLabel: some View {
        if showsProject {
            Text(board.isTodayBoard ? "Personal" : board.title)
                .font(.system(size: 9, weight: .semibold, design: .rounded))
                .foregroundStyle(board.theme.accentColor)
        }
    }

    private var deadlineButton: some View {
        TaskDeadlineButton(dueDate: task.dueDate, accent: board.theme.accentColor) { date in
            store.setTaskDeadline(taskID: task.id, in: board.id, date: date)
        }
    }

    private func taskDragProvider() -> NSItemProvider {
        let provider = NSItemProvider(object: task.title as NSString)
        provider.registerDataRepresentation(
            forTypeIdentifier: UTType.taskboardTask.identifier,
            visibility: .ownProcess
        ) { completion in
            completion(task.id.uuidString.data(using: .utf8), nil)
            return nil
        }
        return provider
    }

    private func beginTitleEdit() {
        draftTitle = task.title
        isEditingTitle = true

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(40))
            isTitleFocused = true
        }
    }

    private func commitTitleEdit() {
        let trimmed = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)

        if !trimmed.isEmpty && trimmed != task.title {
            onRename(trimmed)
        } else {
            draftTitle = task.title
        }

        isEditingTitle = false
        isTitleFocused = false
    }

    private func cancelTitleEdit() {
        draftTitle = task.title
        isEditingTitle = false
        isTitleFocused = false
    }
}

private struct TaskDeadlineButton: View {
    let dueDate: String?
    let accent: Color
    let onSave: (Date?) -> Void
    @State private var isPresented = false

    private var tint: Color {
        if TaskDeadline.isOverdue(dueDate) { return .red }
        if dueDate == TaskDeadline.key(for: .now) { return .orange }
        return Color.primary.opacity(0.44)
    }

    var body: some View {
        Button {
            isPresented = true
        } label: {
            Label(TaskDeadline.label(for: dueDate) ?? "Set deadline", systemImage: "calendar")
                .font(.system(size: 9, weight: .medium, design: .rounded))
                .foregroundStyle(tint)
                .fixedSize()
        }
        .buttonStyle(.plain)
        .help(dueDate.map { "Edit deadline: \($0)" } ?? "Set a deadline")
        .popover(isPresented: $isPresented) {
            TaskDeadlinePicker(dueDate: dueDate, accent: accent) { date in
                onSave(date)
                isPresented = false
            } onCancel: {
                isPresented = false
            }
        }
    }
}

private struct TaskReorderDropDelegate: DropDelegate {
    let store: TaskBoardStore
    let boardID: TaskBoard.ID
    let targetTaskID: TaskItem.ID
    @Binding var draggedTaskID: TaskItem.ID?

    func dropEntered(info: DropInfo) {
        guard let draggedTaskID else {
            return
        }

        store.moveTask(taskID: draggedTaskID, in: store.sourceBoard(for: draggedTaskID)?.id ?? boardID, to: .todo)
        if store.board(for: boardID)?.isTodayBoard == true {
            store.prioritizeTodayTask(taskID: draggedTaskID, before: targetTaskID)
        } else {
            store.moveOpenTask(draggedID: draggedTaskID, in: boardID, to: targetTaskID)
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedTaskID = nil
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {}
}

private struct DragPreview: View {
    var body: some View {
        // A fully transparent preview makes macOS fall back to snapshotting
        // the dragged view; keep a single near-invisible pixel instead.
        Rectangle()
            .fill(Color.black.opacity(0.02))
            .frame(width: 2, height: 2)
    }
}

@MainActor
private final class ExternalDragPreviewController {
    static let shared = ExternalDragPreviewController()

    private var panel: NSPanel?
    private var monitorTask: Task<Void, Never>?
    private var sourceWindowFrame: NSRect = .zero

    func begin(title: String, accent: Color) {
        stop()

        sourceWindowFrame = NSApp.keyWindow?.frame ?? .zero
        let preview = ExternalTaskDragPreview(title: title, accent: accent)
        let hostingView = NSHostingView(rootView: preview)
        hostingView.frame = NSRect(x: 0, y: 0, width: 280, height: 72)

        let panel = NSPanel(
            contentRect: hostingView.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.contentView = hostingView
        self.panel = panel

        monitorTask = Task { [weak self] in
            while !Task.isCancelled, NSEvent.pressedMouseButtons & 0x1 != 0 {
                self?.updatePanelPosition()
                try? await Task.sleep(for: .milliseconds(16))
            }
            self?.stop()
        }
    }

    private func updatePanelPosition() {
        guard let panel else { return }
        let pointer = NSEvent.mouseLocation

        guard !sourceWindowFrame.contains(pointer) else {
            panel.orderOut(nil)
            return
        }

        panel.setFrameOrigin(NSPoint(x: pointer.x + 16, y: pointer.y - 36))
        panel.orderFrontRegardless()
    }

    private func stop() {
        monitorTask?.cancel()
        monitorTask = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

private struct ExternalTaskDragPreview: View {
    let title: String
    let accent: Color

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.up.forward.app")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(accent)

            Text(title)
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(Color(hex: "FFFFFF").opacity(0.94))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .frame(width: 280, height: 72)
        .background(Color(hex: "171A1F"), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(accent.opacity(0.55), lineWidth: 1)
        }
    }
}

private struct TaskBoardBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        (colorScheme == .light ? Color(hex: "FCFCFD") : Color(hex: "080A0D"))
            .ignoresSafeArea()
    }
}

private struct CreateBoardSheet: View {
    @Bindable var store: TaskBoardStore
    @Binding var isPresented: Bool

    @State private var boardTitle = ""
    @State private var selectedProject: T3Project?
    @State private var catalog = T3Catalog.shared
    @FocusState private var isBoardNameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("New Board")
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .foregroundStyle(.primary)

            Text("Keep it short. You can add tasks from the top bar or directly inside the list.")
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(Color.primary.opacity(0.54))

            TextField("Board name", text: $boardTitle)
                .textFieldStyle(.plain)
                .font(.system(size: 15, weight: .medium, design: .rounded))
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                )
                .focused($isBoardNameFocused)
                .onSubmit(createBoard)

            HStack(spacing: 10) {
                T3Glyph(size: 16, tint: selectedProject == nil ? Color.primary.opacity(0.42) : Color.primary.opacity(0.8))

                Menu {
                    Button("No T3 project") { selectedProject = nil }
                    if !catalog.projects.isEmpty { Divider() }
                    ForEach(catalog.projects.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }) { project in
                        Button(project.title) { selectedProject = project }
                    }
                } label: {
                    Text(selectedProject?.title ?? (catalog.projectsError == nil ? "Link a T3 Code project" : "T3 Code unavailable"))
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.primary.opacity(selectedProject == nil ? 0.42 : 0.72))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .menuStyle(.borderlessButton)

                if catalog.isLoadingProjects {
                    ProgressView().controlSize(.small)
                }
            }
            .task { await catalog.refreshProjects() }

            HStack {
                Button("Cancel") {
                    isPresented = false
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.primary.opacity(0.62))

                Spacer()

                Button("Create", action: createBoard)
                    .buttonStyle(.borderedProminent)
                    .tint(.primary)
                    .foregroundStyle(Color(nsColor: .windowBackgroundColor))
            }
        }
        .padding(24)
        .frame(width: 440)
        .background(Color(nsColor: .windowBackgroundColor))
        .task {
            try? await Task.sleep(for: .milliseconds(100))
            isBoardNameFocused = true
        }
    }

    private func createBoard() {
        store.addBoard(
            named: boardTitle,
            folderPath: selectedProject?.workspaceRoot ?? "",
            t3Project: selectedProject.map { ($0.id, $0.title) }
        )
        boardTitle = ""
        selectedProject = nil
        isPresented = false
    }
}
