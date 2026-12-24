import Foundation
import HTTPTypes
import NIOCore
import OSMatesRemoteAPI
import OSMatesRemoteProtocol

// A refusal as the wire has it, for what no operation answers.
enum RemoteAnswer {
    static func encoded(_ problem: ProblemError, isLast: Bool) throws -> (HTTPResponse, ByteBuffer) {
        let data = try JSONEncoder().encode(problem.problem)
        var (response, _) = try problem.response()
        response.headerFields[.contentLength] = String(data.count)
        response.headerFields[.date] = Date.now.formatted(.http)
        if isLast { response.headerFields[.connection] = "close" }
        return (response, ByteBuffer(bytes: data))
    }
}
