import Testing

@testable import AgentMonCore

@Suite struct CommandsTests {
    private func found(_ text: String, _ names: String...) -> [String] {
        matches(text, in: names.map { Command(name: $0, detail: "", hint: "") }).map(\.name)
    }

    @Test func aSlashListsAllAsTheyCame() {
        #expect(found("/", "review", "compact", "a:b") == ["review", "compact", "a:b"])
    }

    @Test func theCloserANameIsTheEarlierItComes() {
        let names = found("/re", "store", "core", "pre-commit", "x:review", "code-review", "review", "re", "Reset", "compact")
        #expect(names == ["re", "review", "Reset", "x:review", "code-review", "store", "core", "pre-commit"])
        #expect(found("/code-review", "a-code-review", "x:code-review-all", "code-review") == [
            "code-review", "a-code-review", "x:code-review-all",
        ])
        #expect(found("/RE", "review") == ["review"])
    }

    @Test func twoThatAreTheSameAreListedOnce() {
        #expect(found("/", "review", "compact", "review") == ["review", "compact"])
    }

    @Test(arguments: ["", "a /re", " /re", "/re ", "/review 12", "/re\n", "re", "//", "/etc/hosts"])
    func nothingElsewhere(text: String) {
        #expect(found(text, "review", "re", "etc") == [])
    }
}
