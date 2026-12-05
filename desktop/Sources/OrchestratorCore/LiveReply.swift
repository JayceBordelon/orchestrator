import Foundation

/// The orchestrator's reply while it is written, from the stream its host keeps in
/// `master-live.jsonl`. A block is known by its message id and its text, so the finished
/// reply from the transcript takes the place of the live one and nothing moves.
public struct LiveReply: Equatable, Sendable {
    public struct Block: Equatable, Sendable, Identifiable {
        public let id: String
        public var text: String
        /// The turn it was written in, by the count of turns ended before it.
        var turn = 0

        public init(id: String, text: String) {
            self.id = id
            self.text = text
        }
    }

    /// A message of the person that waits in Claude's queue while it works, as the
    /// host says it. Claude takes it in after the running tool calls.
    public struct Waiting: Equatable, Sendable, Identifiable {
        public let id: String
        public let text: String
        public let files: [String]

        public init(id: String, text: String, files: [String] = []) {
            self.id = id
            self.text = text
            self.files = files
        }

        /// As the app keeps a message: the files, then the text.
        public var encoded: String { Outgoing(files: files, text: text).encoded }
    }

    /// Oldest first. Finished blocks stay until the transcript has them.
    public private(set) var blocks: [Block] = []
    /// What waits in Claude's queue, oldest first.
    public private(set) var waiting: [Waiting] = []
    /// The orchestrator runs in the stream host, which keeps Claude Code's queue:
    /// what is sent while it works goes in at once and waits there.
    public private(set) var hosted = false
    /// The turn ended: the transcript has it now, or will soon.
    public private(set) var turnsEnded = 0
    private var message: String?
    /// Messages Claude finished. One cut off by Escape never reaches the transcript.
    private var finished: Set<String> = []
    /// At most this many blocks wait for the transcript.
    static let most = 20

    public init() {}

    /// Takes one line of the stream. True when something that is seen changed.
    @discardableResult
    public mutating func take(_ line: [String: Any]) -> Bool {
        switch line["type"] as? String {
        case "stream_event":
            // A subagent's text is never the orchestrator's reply.
            guard line["parent_tool_use_id"] == nil || line["parent_tool_use_id"] is NSNull,
                let event = line["event"] as? [String: Any]
            else { return false }
            switch event["type"] as? String {
            case "message_start":
                message = (event["message"] as? [String: Any])?["id"] as? String
                return false
            case "content_block_delta":
                guard let message, let index = event["index"] as? Int,
                    let delta = event["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                    let text = delta["text"] as? String, !text.isEmpty
                else { return false }
                let id = "\(message) \(index)"
                if let at = blocks.lastIndex(where: { $0.id == id }) {
                    blocks[at].text += text
                } else {
                    var block = Block(id: id, text: text)
                    block.turn = turnsEnded
                    blocks.append(block)
                    if blocks.count > Self.most { blocks.removeFirst(blocks.count - Self.most) }
                }
                return true
            default:
                return false
            }
        case "assistant":
            if line["parent_tool_use_id"] == nil || line["parent_tool_use_id"] is NSNull,
                let id = (line["message"] as? [String: Any])?["id"] as? String
            {
                finished.insert(id)
            }
            return false
        case "orchestrator_queue":
            let now = (line["waiting"] as? [[String: Any]] ?? []).compactMap { item -> Waiting? in
                guard let id = item["uuid"] as? String else { return nil }
                return Waiting(id: id, text: item["text"] as? String ?? "", files: item["files"] as? [String] ?? [])
            }
            let changed = now != waiting || !hosted
            waiting = now
            hosted = true
            return changed
        case "orchestrator_host":
            guard line["ended"] as? Bool == true else { return false }
            let changed = hosted || !waiting.isEmpty
            hosted = false
            waiting = []
            return changed
        case "result":
            // What was cut off goes, and what the transcript did not take in a whole turn.
            let ended = turnsEnded
            blocks.removeAll { block in
                let message = String(block.id.split(separator: " ").first ?? "")
                return (block.turn == ended && !finished.contains(message)) || block.turn < ended - 1
            }
            finished = []
            turnsEnded += 1
            message = nil
            return true
        default:
            return false
        }
    }

    /// What is shown of a block: the same text the transcript reader keeps.
    public static func shown(_ text: String) -> String {
        Conversation.cleanLines(text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What the conversation has, as message id and text. The index of a block is no key:
    /// the transcript writes thinking and text as lines of their own, and the reader
    /// counts within a line, the stream within the message.
    public static func said(_ messages: [Conversation.Message]) -> Set<String> {
        Set(messages.compactMap { message in
            guard message.kind == .reply else { return nil }
            return key(String(message.id.split(separator: " ").first ?? ""), message.text)
        })
    }

    static func key(_ message: String, _ shownText: String) -> String { message + "\n" + shownText }

    private func isSaid(_ block: Block, in said: Set<String>) -> Bool {
        said.contains(Self.key(String(block.id.split(separator: " ").first ?? ""), Self.shown(block.text)))
    }

    /// The blocks the conversation does not have yet, as they are shown.
    public func pending(besides said: Set<String>) -> [Block] {
        blocks.compactMap { block in
            guard !isSaid(block, in: said) else { return nil }
            let text = Self.shown(block.text)
            guard !text.isEmpty, !Conversation.isNoise(text) else { return nil }
            return Block(id: block.id, text: text)
        }
    }

    /// Forgets what the conversation has.
    public mutating func drop(_ said: Set<String>) {
        let gone = Set(blocks.filter { isSaid($0, in: said) }.map(\.id))
        blocks.removeAll { gone.contains($0.id) }
    }

    /// The file was started anew.
    public mutating func reset() {
        blocks = []
        waiting = []
        finished = []
        message = nil
    }
}

/// Follows `master-live.jsonl` with a file watch, off the main thread, and reads
/// each byte once. A file that shrank was started anew.
public final class LiveTail: @unchecked Sendable {
    public let url: URL
    private let queue = DispatchQueue(label: "orchestrator.live", qos: .userInitiated)
    private var handle: FileHandle?
    private var source: DispatchSourceFileSystemObject?
    private var offset: UInt64 = 0
    private var rest = Data()
    private var reply = LiveReply()
    private var reopen: DispatchSourceTimer?
    private let onChange: @Sendable (LiveReply) -> Void
    /// A start in the middle of a long file reads only its end.
    static let firstRead: UInt64 = 256 * 1024

    public init(url: URL, onChange: @escaping @Sendable (LiveReply) -> Void) {
        self.url = url
        self.onChange = onChange
    }

    public func start() {
        queue.async { [self] in
            open()
            // The host may start after the app, and starts the file anew each time.
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 2, repeating: 2)
            timer.setEventHandler { [weak self] in self?.check() }
            timer.resume()
            reopen = timer
        }
    }

    public func stop() {
        queue.async { [self] in
            reopen?.cancel()
            reopen = nil
            close()
        }
    }

    /// Forgets the blocks the conversation has.
    public func drop(_ said: Set<String>) {
        queue.async { [self] in reply.drop(said) }
    }

    private func open() {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        self.handle = handle
        let size = (try? handle.seekToEnd()) ?? 0
        offset = size > Self.firstRead ? size - Self.firstRead : 0
        rest = Data()
        reply.reset()
        let fd = open(url.path, O_EVTONLY)
        if fd >= 0 {
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename], queue: queue)
            source.setEventHandler { [weak self] in
                guard let self else { return }
                if source.data.contains(.delete) || source.data.contains(.rename) {
                    self.close()
                    self.open()
                } else {
                    self.read()
                }
            }
            source.setCancelHandler { Darwin.close(fd) }
            source.resume()
            self.source = source
        }
        read(skipPartialFirst: offset > 0)
    }

    private func close() {
        source?.cancel()
        source = nil
        try? handle?.close()
        handle = nil
    }

    private func check() {
        guard handle == nil || !FileManager.default.fileExists(atPath: url.path) || isReplaced else {
            read()
            return
        }
        close()
        open()
    }

    /// The host made a new file with the same name.
    private var isReplaced: Bool {
        guard let handle, let now = try? FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? UInt64 else { return false }
        var info = stat()
        return fstat(handle.fileDescriptor, &info) == 0 && UInt64(info.st_ino) != now
    }

    private func open(_ path: String, _ flags: Int32) -> Int32 { Darwin.open(path, flags) }

    private func read(skipPartialFirst: Bool = false) {
        guard let handle else { return }
        let size = (try? handle.seekToEnd()) ?? 0
        if size < offset {
            offset = 0
            rest = Data()
            reply.reset()
            onChange(reply)
        }
        guard size > offset else { return }
        try? handle.seek(toOffset: offset)
        let data = handle.readData(ofLength: Int(size - offset))
        offset += UInt64(data.count)
        var bytes = rest + data
        if skipPartialFirst, let newline = bytes.firstIndex(of: 0x0A) {
            bytes = bytes.subdata(in: bytes.index(after: newline)..<bytes.endIndex)
        }
        var changed = false
        var start = bytes.startIndex
        while let newline = bytes[start...].firstIndex(of: 0x0A) {
            let line = bytes[start..<newline]
            start = bytes.index(after: newline)
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            if reply.take(object) { changed = true }
        }
        rest = bytes.subdata(in: start..<bytes.endIndex)
        if changed { onChange(reply) }
    }
}
