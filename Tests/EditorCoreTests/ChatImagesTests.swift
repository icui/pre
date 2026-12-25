import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import EditorCore
@testable import PreAgents

struct ChatImagesTests {
    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "chat-images-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func png(width: Int, height: Int) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func attachment(_ path: String = "/tmp/shot.png") -> ChatAttachment {
        ChatAttachment(kind: .image, title: "Image 1", text: "", path: path)
    }

    @Test func savesDownscaledImagesUnderPreChatsAndDeletesThemWithTheChat() throws {
        let main = try scratch()
        defer { try? FileManager.default.removeItem(at: main) }
        let saved = try #require(try ChatImages.save(png(width: 3000, height: 20), title: "Image 1", main: main))
        let path = try #require(saved.path)
        #expect(saved.kind == .image)
        #expect(path.hasPrefix(ChatImages.folder(main: main).path))
        let source = try #require(CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil))
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        #expect(properties?[kCGImagePropertyPixelWidth] as? Int == ChatImages.maxPixelSize)
        #expect(try ChatImages.save(Data("not an image".utf8), title: "x", main: main) == nil)

        var chats = ChatSessions()
        let chat = chats.add(provider: .claude, permission: .ask)
        chats.update(chat.id) { _ = $0.send(ChatDraft(text: "", attachments: [saved])) }
        let session = try #require(chats.session(chat.id))
        try ChatArchive.save(session, main: main)
        // The archive keeps its JSON files apart from the images folder.
        #expect(ChatArchive.load(main: main).count == 1)
        ChatArchive.delete(chat.id, main: main)
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test func claudeUserMessageSendsBase64ImagesBeforeText() throws {
        let image = ChatImages.Payload(path: "/tmp/a.png", mediaType: "image/png", data: Data([1, 2, 3]))
        let line = try #require(ClaudeControlCodec.userMessage("What is this?", images: [image]))
        let object = try #require(AgentJSON.parseObject(String(decoding: line, as: UTF8.self)))
        let content = try #require(AgentJSON.dict(object, "message")?["content"] as? [[String: Any]])
        #expect(content.map { $0["type"] as? String } == ["image", "text"])
        let source = try #require(content[0]["source"] as? [String: Any])
        #expect(source["type"] as? String == "base64")
        #expect(source["media_type"] as? String == "image/png")
        #expect(source["data"] as? String == Data([1, 2, 3]).base64EncodedString())
        #expect(content[1]["text"] as? String == "What is this?")

        let plain = try #require(ClaudeControlCodec.userMessage("Hi"))
        let plainObject = try #require(AgentJSON.parseObject(String(decoding: plain, as: UTF8.self)))
        #expect(AgentJSON.dict(plainObject, "message")?["content"] as? String == "Hi")
    }

    @Test func promptLeavesImagesOutUnlessAskedForTheirPaths() {
        let request = ChatTurnRequest(history: [], message: ChatDraft(text: "Look", attachments: [attachment()]))
        let prompt = AgentPromptBuilder.prompt(for: request)
        #expect(!prompt.contains("/tmp/shot.png"))
        #expect(!prompt.contains("Attached context"))
        #expect(AgentPromptBuilder.prompt(for: request, imagePaths: true).contains("/tmp/shot.png"))
    }

    @Test func codexTurnStartAddsLocalImageInputs() throws {
        var client = CodexAppServerClient(workingDirectory: "/tmp", resumeSessionID: "thread-1", prompt: "Look")
        client.imagePaths = ["/tmp/shot.png"]
        let step = client.continueOpenSession()
        let line = try #require(step.writes.first)
        let object = try #require(AgentJSON.parseObject(String(decoding: line, as: UTF8.self)))
        let input = try #require(AgentJSON.dict(object, "params")?["input"] as? [[String: Any]])
        #expect(input.map { $0["type"] as? String } == ["text", "localImage"])
        #expect(input[1]["path"] as? String == "/tmp/shot.png")
    }

    @Test func antigravityPromptAddsImageBlocks() throws {
        var client = AntigravityACPClient(workingDirectory: "/tmp", resumeSessionID: "s-1", prompt: "Look")
        client.images = [ChatImages.Payload(path: "/tmp/a.jpg", mediaType: "image/jpeg", data: Data([9]))]
        let step = client.continueOpenSession()
        let line = try #require(step.writes.first)
        let object = try #require(AgentJSON.parseObject(String(decoding: line, as: UTF8.self)))
        #expect(AgentJSON.string(object, "method") == "session/prompt")
        let prompt = try #require(AgentJSON.dict(object, "params")?["prompt"] as? [[String: Any]])
        #expect(prompt.map { $0["type"] as? String } == ["text", "image"])
        #expect(prompt[1]["mimeType"] as? String == "image/jpeg")
        #expect(prompt[1]["data"] as? String == Data([9]).base64EncodedString())
    }
}
