import AppKit
import XCTest
@testable import taskboard

@MainActor
final class TaskQueueTests: XCTestCase {
    private var directory: URL!
    private var originalImages: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        originalImages = TaskAttachmentStore.directory
        TaskAttachmentStore.directory = directory
    }

    override func tearDown() async throws {
        TaskAttachmentStore.directory = originalImages
        try? FileManager.default.removeItem(at: directory)
    }

    func testQueueingReturnsATaskToTodoAndPersists() throws {
        let task = TaskItem(title: "Build it", statusOverride: .running)
        let board = TaskBoard(title: "Project", tasks: [task])
        let store = try makeStore(board)

        store.queueTask(taskID: task.id, in: board.id)
        XCTAssertTrue(store.task(for: task.id, in: board.id)!.isQueued)
        XCTAssertTrue(try savedTask().isQueued)

        store.dequeueTask(taskID: task.id, in: board.id)
        XCTAssertNil(try savedTask().queuedAt)

        store.queueTask(taskID: task.id, in: board.id)
        store.markTaskDone(taskID: task.id, in: board.id)
        XCTAssertNil(try savedTask().queuedAt)
    }

    func testAgentTasksFollowATaskFromWaitingToFinished() throws {
        let older = TaskItem(title: "Older", queuedAt: Date(timeIntervalSinceReferenceDate: 1))
        let newer = TaskItem(title: "Newer", queuedAt: Date(timeIntervalSinceReferenceDate: 2))
        let working = TaskItem(title: "Working", statusOverride: .running, queuedAt: .now)
        let finished = TaskItem(title: "Finished", statusOverride: .done, queuedAt: .now)
        let mine = TaskItem(title: "Mine", statusOverride: .running)
        let board = TaskBoard(title: "Project", tasks: [newer, older, working, finished, mine])
        let store = try makeStore(board)

        XCTAssertEqual(store.agentTasks(.waiting).map(\.task.title), ["Older", "Newer"])
        XCTAssertEqual(store.agentTasks(.working).map(\.task.title), ["Working"])
        XCTAssertEqual(store.agentTasks(.finished).map(\.task.title), ["Finished"])

        store.moveTask(taskID: working.id, in: board.id, to: .todo)
        XCTAssertEqual(store.agentTasks(.waiting).count, 2, "moving a task by hand must not queue it again")
        store.queueTask(taskID: finished.id, in: board.id)
        XCTAssertEqual(store.agentTasks(.waiting).last?.task.title, "Finished")
    }

    func testSavedSignInsAreReadableOnlyByTheUser() throws {
        let file = PrivateFile(url: directory.appendingPathComponent("new/session.json"))
        XCTAssertNil(file.load())
        try file.save(["token": "one"])
        try file.save(["token": "two"])
        XCTAssertEqual(file.load([String: String].self), ["token": "two"])
        let mode = try FileManager.default.attributesOfItem(atPath: file.url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: file.url.deletingLastPathComponent().path), ["session.json"])
        file.clear()
        XCTAssertNil(file.load())
    }

    func testClaimSurvivesAnUnrelatedLocalEdit() {
        let task = TaskItem(title: "Original", queuedAt: .now)
        let base = TaskBoardSnapshot(boards: [TaskBoard(title: "Project", tasks: [task])])
        var local = base
        local.boards[0].tasks[0].title = "Renamed"
        var claimed = base
        claimed.boards[0].tasks[0].queuedAt = nil
        claimed.boards[0].tasks[0].statusOverride = .running

        let merged = local.mergingExternalChanges(from: claimed, since: base).boards[0].tasks[0]
        XCTAssertEqual(merged.title, "Renamed")
        XCTAssertEqual(merged.statusOverride, .running)
        XCTAssertNil(merged.queuedAt)
    }

    func testImagesUploadBeforeTheTaskJoinsTheQueue() async throws {
        let (store, board, task) = try makeStoreWithImage()
        var uploaded: [String: String]?
        let service = await connect(store) { request in
            let path = "/taskboardAttachments/owner/\(task.attachments[0].id.uuidString)"
            XCTAssertFalse(store.task(for: task.id, in: board.id)!.isQueued)
            if request.httpMethod == "PUT" {
                XCTAssertEqual(request.url?.path, path + ".json")
                uploaded = try JSONDecoder().decode([String: String].self, from: request.httpBody!)
            } else {
                XCTAssertEqual(request.url?.path, path + "/fileName.json")
            }
            return (200, "null")
        }
        defer { service.stop() }

        store.queueTask(taskID: task.id, in: board.id)
        try await waitForUpload(store)
        XCTAssertTrue(store.task(for: task.id, in: board.id)!.isQueued)
        XCTAssertEqual(uploaded, ["fileName": "shot.png", "data": Data("png".utf8).base64EncodedString()])
    }

    func testRefusedImageKeepsTheTaskOutOfTheQueueUntilSkipped() async throws {
        let (store, board, task) = try makeStoreWithImage()
        let service = await connect(store) { _ in (401, "null") }
        defer { service.stop() }

        store.queueTask(taskID: task.id, in: board.id)
        try await waitForUpload(store)
        XCTAssertFalse(store.task(for: task.id, in: board.id)!.isQueued)
        XCTAssertTrue(try XCTUnwrap(store.queueErrors[task.id]).contains("database.rules.json"))
        XCTAssertFalse(service.requiresSignIn, "a missing rule must not stop normal sync")

        store.queueTask(taskID: task.id, in: board.id, skippingImages: true)
        XCTAssertTrue(store.task(for: task.id, in: board.id)!.isQueued)
        XCTAssertNil(store.queueErrors[task.id])
    }

    func testDownloadsImagesAddedOnAnotherDevice() async throws {
        let image = TaskAttachment(fileName: "photo.jpg", path: "")
        let board = TaskBoard(title: "Project", tasks: [TaskItem(title: "From phone", attachments: [image])])
        let store = try makeStore(board)
        let service = await connect(store) { request in
            XCTAssertEqual(request.httpMethod, "GET")
            return (200, "\"\(Data("jpg".utf8).base64EncodedString())\"")
        }
        defer { service.stop() }

        store.beginAttachmentSync(service, interval: .milliseconds(10))
        for _ in 0..<200 where TaskAttachmentStore.data(for: image) == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(TaskAttachmentStore.data(for: image), Data("jpg".utf8))
        XCTAssertEqual(TaskAttachmentStore.localURL(for: image).lastPathComponent, "\(image.id.uuidString.lowercased()).jpg")
    }

    func testSyncedPathsCannotReachFilesOutsideTheImageFolder() throws {
        let secret = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        try Data("secret".utf8).write(to: secret)
        defer { try? FileManager.default.removeItem(at: secret) }
        XCTAssertNil(TaskAttachmentStore.data(for: TaskAttachment(fileName: "a.png", path: secret.path)))
    }

    func testCopiedTaskCarriesItsImages() throws {
        let pasteboard = NSPasteboard(name: .init(UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        let images = try [NSSize(width: 4, height: 3), NSSize(width: 2, height: 5)].map { size in
            let bitmap = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            return try XCTUnwrap(TaskAttachmentStore.add(bitmap.representation(using: .png, properties: [:])!, fileExtension: "png"))
        }
        TaskPasteboard.copy(TaskItem(title: "Fix <this>", attachments: images), to: pasteboard)

        XCTAssertEqual(pasteboard.string(forType: .string), "Fix <this>")
        let html = try XCTUnwrap(pasteboard.string(forType: .html))
        XCTAssertTrue(html.hasPrefix("<p>Fix &lt;this&gt;</p><img src=\"data:image/png;base64,"))
        XCTAssertEqual(html.components(separatedBy: "<img").count, 3)
        let combined = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(pasteboard.data(forType: .png))))
        XCTAssertEqual([combined.pixelsWide, combined.pixelsHigh], [4, 3 + 24 + 5])
        XCTAssertNotNil(pasteboard.data(forType: .rtfd))

        var title = ""
        var pasted: [TaskAttachment] = []
        TaskPasteboard.paste(title: &title, attachments: &pasted, from: pasteboard)
        XCTAssertEqual(title, "Fix <this>")
        XCTAssertEqual(pasted.compactMap(TaskAttachmentStore.data), images.compactMap(TaskAttachmentStore.data))
        TaskAttachmentStore.delete(pasted[0])
        XCTAssertNotNil(TaskAttachmentStore.data(for: images[0]), "removing a pasted image must keep the original")

        TaskPasteboard.copy(TaskItem(title: "Text only"), to: pasteboard)
        XCTAssertFalse(TaskPasteboard.hasImage(on: pasteboard))
    }

    // MARK: Helpers

    private var storage: URL { directory.appendingPathComponent("boards.json") }

    private func makeStore(_ board: TaskBoard) throws -> TaskBoardStore {
        try JSONEncoder().encode(TaskBoardSnapshot(boards: [board], selectedBoardID: board.id)).write(to: storage)
        return TaskBoardStore(enablesCloudSync: false, storageURL: storage, watchesExternalEdits: false)
    }

    private func makeStoreWithImage() throws -> (TaskBoardStore, TaskBoard, TaskItem) {
        let image = directory.appendingPathComponent("shot.png")
        try Data("png".utf8).write(to: image)
        let task = TaskItem(title: "Match this", attachments: [TaskAttachment(fileName: "shot.png", path: image.path)])
        let board = TaskBoard(title: "Project", tasks: [task])
        return (try makeStore(board), board, task)
    }

    private func savedTask() throws -> TaskItem {
        try JSONDecoder().decode(TaskBoardSnapshot.self, from: Data(contentsOf: storage)).boards[0].tasks[0]
    }

    /// Connects to an empty cloud; `onImage` returns the status and body for image requests.
    private func connect(
        _ store: TaskBoardStore,
        onImage: @escaping @MainActor (URLRequest) throws -> (Int, String)
    ) async -> FirebaseSyncService {
        let service = FirebaseSyncService(
            databaseURL: URL(string: "https://example.invalid")!,
            apiKey: "key",
            session: FirebaseAuthSession(idToken: "id", refreshToken: "refresh", userID: "owner"),
            requestData: { request in
                var status = 200
                var body = "null"
                if request.url?.host == "securetoken.googleapis.com" {
                    body = "{\"id_token\":\"new\",\"refresh_token\":\"new\",\"user_id\":\"owner\"}"
                } else if request.url?.path.hasPrefix("/taskboardAttachments/") == true {
                    (status, body) = try onImage(request)
                }
                let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                               headerFields: ["ETag": "\"v\""])!
                return (Data(body.utf8), response)
            }
        )
        await store.startFirebaseSync(service, enablesRealtime: false)
        return service
    }

    private func waitForUpload(_ store: TaskBoardStore) async throws {
        for _ in 0..<200 where !store.queueUploads.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(store.queueUploads.isEmpty)
    }
}
