// `OSMates/1.2 (iPhone18,1; iOS 27.3)`, whose versions the Mac keeps for its words and lists.
struct UserAgentField: Sendable, Hashable {
    var text: String
    var app: String
    var system: String

    // Nil for another program's.
    init?(_ text: String) {
        let form = #/OSMates\/([0-9][0-9A-Za-z.\-]{0,31}) \([A-Za-z0-9,]{1,32}; ([A-Za-z]{1,16} [0-9][0-9.]{0,15})\)/#
        guard text.utf8.count <= 128, let match = text.wholeMatch(of: form) else { return nil }
        self.text = text
        app = String(match.1)
        system = String(match.2)
    }
}
