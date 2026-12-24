import Foundation

enum Links {
    static let osmates = url("https://osmates.com/download")
    static let help = url("https://osmates.com/docs/report-a-problem")
    static let privacy = url("https://osmates.com/privacy")

    private static func url(_ text: StaticString) -> URL {
        guard let url = URL(string: "\(text)") else { preconditionFailure("\(text) is no URL") }
        return url
    }
}
