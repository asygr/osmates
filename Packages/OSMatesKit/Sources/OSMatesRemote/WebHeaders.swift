import OSMatesApplication
import OSMatesDomain

// What every answer to a browser says of itself: never cached, never framed, and only this origin's files (ADR-0174).
enum WebHeaders {
    static func csp(_ site: TailnetName) -> String {
        "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; "
            + "connect-src 'self' wss://\(TailnetListener.host(site)); manifest-src 'self'; worker-src 'self'; "
            + "frame-ancestors 'none'; base-uri 'none'; form-action 'self'"
    }

    static func fields(type: String, site: TailnetName? = nil) -> [HTTPField] {
        var fields = [
            HTTPField("Content-Type", type), HTTPField("Cache-Control", "no-store"),
            HTTPField("X-Content-Type-Options", "nosniff"), HTTPField("Referrer-Policy", "no-referrer"),
            HTTPField("Cross-Origin-Opener-Policy", "same-origin"),
            HTTPField("Cross-Origin-Resource-Policy", "same-origin"), HTTPField("X-Frame-Options", "DENY"),
        ]
        fields.append(
            HTTPField(
                "Content-Security-Policy",
                site.map(csp) ?? "default-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"))
        return fields
    }
}
