import Foundation

// Whether this Mac reaches others over their remote API. A Debug build does so while its own osmates-remoted serves the
// remote API, on the port of `defaults write com.osmates.OSMates.Remote OSMATES_REMOTE_TEST_API_PORT -int <port>`.
public enum MacClientSwitch {
    public static var isOn: Bool {
        #if DEBUG
            UserDefaults(suiteName: "com.osmates.OSMates.Remote")?.integer(forKey: "OSMATES_REMOTE_TEST_API_PORT") != 0
        #else
            false
        #endif
    }
}
