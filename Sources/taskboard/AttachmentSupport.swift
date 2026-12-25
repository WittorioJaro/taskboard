import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
enum TaskAttachmentStore {
    /// Every image lives here, whether pasted on this Mac or downloaded by sync.
    static var directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        .appendingPathComponent("taskboard/attachments", isDirectory: true)

    /// Where this Mac keeps the image. `path` comes from the device that added it, so
    /// only its file name is used: synced data must not point uploads at other files.
    static func localURL(for attachment: TaskAttachment) -> URL {
        let original = (attachment.path as NSString).lastPathComponent
        if !original.isEmpty {
            let url = directory.appendingPathComponent(original)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return directory.appendingPathComponent(
            "\(attachment.id.uuidString.lowercased()).\(fileExtension(attachment.fileName))")
    }

    static func data(for attachment: TaskAttachment) -> Data? {
        try? Data(contentsOf: localURL(for: attachment))
    }

    static func store(_ data: Data, for attachment: TaskAttachment) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: localURL(for: attachment), options: .atomic)
    }

    static func delete(_ attachment: TaskAttachment) {
        try? FileManager.default.removeItem(at: localURL(for: attachment))
    }

    static func add(_ data: Data, fileExtension: String) -> TaskAttachment? {
        let id = UUID()
        let fileName = "pasted-image-\(id.uuidString.lowercased()).\(fileExtension)"
        let attachment = TaskAttachment(id: id, fileName: fileName, path: directory.appendingPathComponent(fileName).path)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: URL(fileURLWithPath: attachment.path), options: .atomic)
            return attachment
        } catch {
            NSLog("taskboard attachment error: \(error.localizedDescription)")
            return nil
        }
    }

    static func fileExtension(_ fileName: String) -> String {
        let value = (fileName as NSString).pathExtension.lowercased()
        return ["png", "jpg", "jpeg", "gif", "webp"].contains(value) ? value : "png"
    }
}

/// Copies a task with its images, and pastes images or whole tasks into a new one.
@MainActor
enum TaskPasteboard {
    private static let taskType = NSPasteboard.PasteboardType("com.wiktorjarochiewicz.taskboard.copied-task")

    private struct CopiedTask: Codable {
        let title: String
        let attachments: [TaskAttachment]
    }

    static func copy(_ task: TaskItem, to pasteboard: NSPasteboard = .general) {
        let item = NSPasteboardItem()
        item.setString(task.title, forType: .string)

        let images = task.attachments.compactMap { attachment in
            TaskAttachmentStore.data(for: attachment).map { (attachment: attachment, data: $0) }
        }
        if !images.isEmpty {
            // Apps choose the format they support. Chat apps attach the PNG beside the
            // text only when the HTML also has an image; Notes and Mail read RTFD.
            if let png = combinedPNG(images.map(\.data)) { item.setData(png, forType: .png) }
            item.setString(html(title: task.title, images: images), forType: .html)
            if let rtfd = rtfd(title: task.title, images: images) { item.setData(rtfd, forType: .rtfd) }
            let copied = CopiedTask(title: task.title, attachments: images.map(\.attachment))
            if let data = try? JSONEncoder().encode(copied) { item.setData(data, forType: taskType) }
        }
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }

    static func hasImage(on pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.availableType(from: [taskType]) != nil || NSImage(pasteboard: pasteboard) != nil
    }

    /// Adds the pasteboard's image to a draft, or the text and images of a copied task.
    static func paste(
        title: inout String,
        attachments: inout [TaskAttachment],
        from pasteboard: NSPasteboard = .general
    ) {
        if let data = pasteboard.data(forType: taskType),
           let copied = try? JSONDecoder().decode(CopiedTask.self, from: data) {
            title = title.isEmpty ? copied.title : "\(title) \(copied.title)"
            // New files, so removing an image from the draft keeps the original.
            attachments += copied.attachments.compactMap { attachment in
                TaskAttachmentStore.data(for: attachment).flatMap {
                    TaskAttachmentStore.add($0, fileExtension: TaskAttachmentStore.fileExtension(attachment.fileName))
                }
            }
        } else if let image = NSImage(pasteboard: pasteboard),
                  let png = png(from: image),
                  let attachment = TaskAttachmentStore.add(png, fileExtension: "png") {
            attachments.append(attachment)
        }
    }

    private static func png(from image: NSImage) -> Data? {
        image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:])
    }

    /// The pasteboard offers one picture per item to most apps, so several are stacked into one.
    private static func combinedPNG(_ images: [Data]) -> Data? {
        let pictures = images.compactMap { NSBitmapImageRep(data: $0)?.cgImage }
        guard pictures.count > 1 else {
            return images.first.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:])
        }
        let gap = 24
        let width = pictures.map(\.width).max()!
        let height = pictures.map(\.height).reduce(0, +) + gap * (pictures.count - 1)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        var top = height
        for picture in pictures {
            top -= picture.height
            context.draw(picture, in: CGRect(x: 0, y: top, width: picture.width, height: picture.height))
            top -= gap
        }
        return context.makeImage().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }

    private static func html(title: String, images: [(attachment: TaskAttachment, data: Data)]) -> String {
        let text = title
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\n", with: "<br>")
        let pictures = images.map { image in
            let type = UTType(filenameExtension: TaskAttachmentStore.fileExtension(image.attachment.fileName))?
                .preferredMIMEType ?? "image/png"
            return "<img src=\"data:\(type);base64,\(image.data.base64EncodedString())\">"
        }
        return "<p>\(text)</p>\(pictures.joined())"
    }

    private static func rtfd(title: String, images: [(attachment: TaskAttachment, data: Data)]) -> Data? {
        let text = NSMutableAttributedString(string: title)
        for image in images {
            let wrapper = FileWrapper(regularFileWithContents: image.data)
            wrapper.preferredFilename = "\(image.attachment.id.uuidString).\(TaskAttachmentStore.fileExtension(image.attachment.fileName))"
            text.append(NSAttributedString(string: "\n"))
            text.append(NSAttributedString(attachment: NSTextAttachment(fileWrapper: wrapper)))
        }
        return text.rtfd(from: NSRange(location: 0, length: text.length), documentAttributes: [:])
    }
}

struct AttachmentDraftStrip: View {
    let attachments: [TaskAttachment]
    var onRemove: ((TaskAttachment) -> Void)?

    var body: some View {
        if !attachments.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(attachments) { attachment in
                        AttachmentThumbnail(attachment: attachment, onRemove: onRemove)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }
}

struct AttachmentThumbnail: View {
    let attachment: TaskAttachment
    var onRemove: ((TaskAttachment) -> Void)?
    @State private var isExpanded = false
    @State private var loadedImage: NSImage?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button { isExpanded = true } label: {
                image
                    .resizable()
                    .scaledToFill()
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(0.14)))
            }
            .buttonStyle(.plain)
            .help("Open \(attachment.fileName)")

            if let onRemove {
                Button { onRemove(attachment) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 7, weight: .black))
                        .foregroundStyle(.primary)
                        .frame(width: 16, height: 16)
                        .background(.black.opacity(0.72), in: Circle())
                }
                .buttonStyle(.plain)
                .offset(x: 5, y: -5)
            }
        }
        .task(id: attachment.id) {
            // An image added on another device appears once sync has downloaded it.
            while !Task.isCancelled {
                loadedImage = NSImage(contentsOf: TaskAttachmentStore.localURL(for: attachment))
                if loadedImage != nil { return }
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .sheet(isPresented: $isExpanded) {
            ZStack(alignment: .topTrailing) {
                Color(nsColor: .windowBackgroundColor)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { isExpanded = false }
                image
                    .resizable()
                    .scaledToFit()
                    .padding(28)
                    .onTapGesture { }
                Button { isExpanded = false } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .frame(width: 30, height: 30)
                        .background(Color.primary.opacity(0.1), in: Circle())
                }
                .buttonStyle(.plain)
                .padding(14)
            }
            .frame(minWidth: 640, minHeight: 480)
        }
    }

    private var image: Image {
        if let loadedImage {
            Image(nsImage: loadedImage)
        } else {
            Image(systemName: "photo.badge.arrow.down")
        }
    }
}

struct PasteAttachmentButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "paperclip")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.primary.opacity(0.72))
                .frame(width: 44, height: 44)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("Paste image from clipboard")
    }
}
