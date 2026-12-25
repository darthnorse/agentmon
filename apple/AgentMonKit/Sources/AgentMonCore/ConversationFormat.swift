import Foundation

// Mirrors agent/internal/conversation/format.go. A conversation keeps running the
// version it was started with, and may be older or newer than this app.

public struct Item: Decodable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Decodable, Sendable { case user, text, step, request, notice }
    /// What a notice has a button for.
    public enum Offer: String, Decodable, Sendable { case terminal, restart }

    public let id: String
    public let kind: Kind
    public var text = ""
    /// A message that the agent has not read yet.
    public var unread = false
    public var offer: Offer?
    public var step: Step?
    public var request: Request?

    public var isWaiting: Bool { request.map { $0.outcome == nil } ?? false }
    /// A /clear that the agent has carried out.
    public var hasCleared: Bool {
        kind == .user && !unread && text.trimmingCharacters(in: .whitespacesAndNewlines) == "/clear"
    }

    public struct Step: Decodable, Hashable, Sendable {
        public enum Verb: String, Word { case read, edit, run, search, web, helper, other }
        public enum State: String, Word {
            case running, done, failed
            static let other = done
        }

        public let verb: Verb
        /// The command, file name or pattern.
        public let title: String
        public let state: State
        public var output: String?
        public var changes: [Change] = []
        /// There is more output, or more of a diff, in the whole item.
        public var cut = false
    }

    public struct Change: Decodable, Hashable, Sendable {
        public let path: String
        /// Unified hunks.
        public let diff: String
    }

    public struct Request: Decodable, Hashable, Sendable {
        public enum Ask: String, Word {
            case command, edit, tool, question, plan, unknown
            static let other = unknown
        }

        public let ask: Ask
        public let title: String
        public var command: String?
        public var changes: [Change] = []
        /// The reason, or the plan.
        public var text: String?
        /// The program's own warning that this is dangerous.
        public var warning: String?
        public var choices: [Choice] = []
        public var questions: [Question] = []
        /// Nil while waiting; else a choice's id, "answered", "refused" or "cancelled".
        public var outcome: String?
        /// One list for each question, of what was picked or typed.
        public var answers: [[String]] = []
    }

    public struct Choice: Decodable, Hashable, Sendable, Identifiable {
        public let id, label, detail: String
        /// Allows this once, and nothing else.
        public var isAllow: Bool { id == "allow" }
        public var isRefusal: Bool { id == "deny" || id == "keep" }
    }

    public struct Question: Decodable, Hashable, Sendable {
        public let title, text: String
        public let options: [Option]
        /// More than one option can be picked.
        public let several: Bool
    }

    public struct Option: Decodable, Hashable, Sendable {
        public let label, detail: String
    }
}

/// Everything about a conversation except its items.
public struct ConversationState: Decodable, Hashable, Sendable {
    public enum Status: String, Word {
        case working, waiting, done, idle, ended
        static let other = idle
    }

    public let agent: String
    public let id: String
    public let model: String
    public let mode: String
    /// How hard the model thinks, in the program's own word. Nil if unknown.
    public var effort: String?
    /// The turn that runs goes on with the model, mode and effort that it began with,
    /// and these apply from the next one. Nil if not, and from an older host.
    public var appliesLater: Bool?
    public let status: Status
    public let endedBecause: String
    public let models: [Model]
    public let modes: [Mode]
    public let commands: [Command]
    public let tasks: [Task]
    /// How much of the plan is used. Nil if unknown.
    public var limits: [Limit]?

    public struct Model: Decodable, Hashable, Sendable, Identifiable {
        public let id, name, detail: String
        /// To choose from, from low to high. Nil if there is no choice.
        public var efforts: [String]?
    }

    public struct Mode: Decodable, Hashable, Sendable, Identifiable {
        public let id, name: String
        public let unsafe: Bool
    }

    public struct Limit: Decodable, Hashable, Sendable {
        public enum Window: String, Word {
            case week, unknown
            case fiveHours = "five_hour"
            static let other = unknown
        }

        public let window: Window
        /// In percent.
        public let used: Int
        /// In unix seconds.
        public let resets: Int
    }

    /// A command or a helper that runs in the background.
    public struct Task: Decodable, Hashable, Sendable, Identifiable {
        public enum Kind: String, Word {
            case shell, helper
            static let other = helper
        }
        public enum State: String, Word {
            case running, done, failed, stopped
            static let other = done
        }

        public let id: String
        public let kind: Kind
        /// What it is for, or else the command.
        public let title: String
        public var command: String?
        /// What a helper does now, and its report once it has ended.
        public var activity: String?
        /// In unix milliseconds, as is `ended`.
        public let started: Int
        public var ended: Int?
        public let state: State
    }
}

/// What can be typed after a slash.
public struct Command: Decodable, Hashable, Sendable {
    public let name, detail, hint: String
}

public enum IncomingMessage: Equatable, Sendable {
    /// Without items, those there stay.
    case state(ConversationState, items: [Item]?, earlier: Bool)
    case item(Item)
    /// More text for the item with this id.
    case text(id: String, String)
    case older([Item], earlier: Bool)
    case full(Item)
    /// The end of what a task has written.
    case output(task: String, String)
    /// The id is empty when what was refused had none.
    case refused(id: String, reason: String)

    /// Nil for a message this app does not know.
    init?(_ json: String) {
        guard let message = try? JSONDecoder().decode(Self.self, from: Data(json.utf8)) else { return nil }
        self = message
    }
}

public struct OutgoingMessage: Encodable, Hashable, Sendable {
    public enum Kind: String, Encodable, Sendable {
        case send, answer, stop, restart, stopTask, output, model, mode, effort, older, open
    }

    public let t: Kind
    public let id, text, choice: String?
    public let answers: [[String]]?
    public let value, before: String?
    public let stop: Bool?

    init(
        _ t: Kind, id: String? = nil, text: String? = nil, choice: String? = nil, answers: [[String]]? = nil,
        value: String? = nil, before: String? = nil, stop: Bool? = nil
    ) {
        self.t = t
        self.id = id
        self.text = text
        self.choice = choice
        self.answers = answers
        self.value = value
        self.before = before
        self.stop = stop
    }

    var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        // It has only strings, a flag and lists of strings.
        return String(decoding: try! encoder.encode(self), as: UTF8.self)
    }
}

// MARK: Decoding

/// One of a few words. One that this app does not know counts as `other`.
protocol Word: RawRepresentable<String>, Decodable, Sendable {
    static var other: Self { get }
}

extension Word {
    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
    }
}

/// The host leaves out what is false.
extension KeyedDecodingContainer {
    func decode(_: Bool.Type, forKey key: Key) throws -> Bool {
        try decodeIfPresent(Bool.self, forKey: key) ?? false
    }
}

extension Item {
    private enum Key: CodingKey { case id, kind, text, unread, offer, step, request }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        id = try fields.decode(String.self, forKey: .id)
        kind = try fields.decode(Kind.self, forKey: .kind)
        text = try fields.decodeIfPresent(String.self, forKey: .text) ?? ""
        unread = try fields.decode(Bool.self, forKey: .unread)
        offer = try? fields.decode(Offer.self, forKey: .offer)
        step = try fields.decodeIfPresent(Step.self, forKey: .step)
        request = try fields.decodeIfPresent(Request.self, forKey: .request)
    }
}

extension IncomingMessage: Decodable {
    private enum Key: CodingKey { case t, item, items, earlier, id, text, reason }

    /// An item in a list, unless this app does not know its kind.
    private struct Listed: Decodable {
        let item: Item?
        init(from decoder: any Decoder) { item = try? Item(from: decoder) }
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        func string(_ key: Key) throws -> String { try fields.decode(String.self, forKey: key) }
        func items() throws -> [Item]? {
            try fields.decodeIfPresent([Listed].self, forKey: .items)?.compactMap(\.item)
        }
        let earlier = try fields.decode(Bool.self, forKey: .earlier)

        switch try string(.t) {
        case "state": self = .state(try ConversationState(from: decoder), items: try items(), earlier: earlier)
        case "item": self = .item(try fields.decode(Item.self, forKey: .item))
        case "text": self = .text(id: try string(.id), try string(.text))
        case "older": self = .older(try items() ?? [], earlier: earlier)
        case "full": self = .full(try fields.decode(Item.self, forKey: .item))
        case "output": self = .output(task: try string(.id), try string(.text))
        case "refused": self = .refused(id: try string(.id), reason: try string(.reason))
        case let t: throw DecodingError.dataCorruptedError(forKey: .t, in: fields, debugDescription: "unknown: \(t)")
        }
    }
}
