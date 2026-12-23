import OSMatesDomain

// Puts an encoder on the API's JSON, as MCP and the command line do, with an error's text for its object.
public struct PublishedErrorForm: ExplanationForm {
    public init() {}

    public func encode(_ explanation: Explanation, to encoder: any Encoder) throws {
        try explanation.text.encode(to: encoder)
    }
}
