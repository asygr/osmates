// The page browsers get at the Mac's tailnet name (docs/remote-protocol.md, Browsers), inside the program that serves it.
public enum BrowserPage {
    public struct File: Sendable {
        public var type: String
        public var bytes: [UInt8]
    }

    // For every address of the page. Its script reads the address.
    public static let document = File(type: "text/html; charset=utf-8", bytes: PackageResources.index_html)

    public static let files: [String: File] = {
        var files = [
            "/app/app.css": File(type: "text/css; charset=utf-8", bytes: PackageResources.app_css),
            "/app/icon.svg": File(type: "image/svg+xml", bytes: PackageResources.icon_svg),
            "/manifest.webmanifest": File(
                type: "application/manifest+json", bytes: PackageResources.manifest_webmanifest),
        ]
        for (name, bytes) in scripts {
            files["/app/\(name).js"] = File(type: "text/javascript; charset=utf-8", bytes: bytes)
        }
        return files
    }()

    private static let scripts: [(String, [UInt8])] = [
        ("actions", PackageResources.actions_js), ("api", PackageResources.api_js), ("app", PackageResources.app_js),
        ("authorize", PackageResources.authorize_js), ("dom", PackageResources.dom_js),
        ("events", PackageResources.events_js), ("input-window", PackageResources.input_window_js),
        ("keys", PackageResources.keys_js), ("machines", PackageResources.machines_js),
        ("notifications", PackageResources.notifications_js), ("passkeys", PackageResources.passkeys_js),
        ("picture", PackageResources.picture_js), ("questions", PackageResources.questions_js),
        ("screen", PackageResources.screen_js), ("screen-connection", PackageResources.screen_connection_js),
        ("screen-wire", PackageResources.screen_wire_js), ("screen-words", PackageResources.screen_words_js),
        ("sign-in", PackageResources.sign_in_js), ("sound", PackageResources.sound_js),
        ("touch", PackageResources.touch_js), ("viewer", PackageResources.viewer_js),
        ("worker", PackageResources.worker_js),
    ]
}
