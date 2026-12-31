import OSMatesDomain

// Send Keys in the words of the app's menus, which the page shows as they are.
enum WebSendKeys {
    static func title(_ keys: SendKeys) -> String {
        switch keys {
        case .controlAltDelete: "Ctrl+Alt+Delete"
        case .taskManager: "Ctrl+Shift+Esc (Task Manager)"
        case .windowsKey: "Windows Key"
        case .windowsV: "Windows+V (Clipboard History)"
        case .windowsL: "Windows+L (Lock)"
        case .windowsR: "Windows+R (Run)"
        case .windowsE: "Windows+E (File Explorer)"
        case .windowsD: "Windows+D (Desktop)"
        case .windowsShiftS: "Windows+Shift+S (Screenshot)"
        case .altTab: "Alt+Tab"
        case .windowsTab: "Windows+Tab (Task View)"
        case .printScreen: "Print Screen"
        case .altPrintScreen: "Alt+Print Screen"
        case .insert: "Insert"
        case .pause: "Pause"
        case .break: "Break (Ctrl+Pause)"
        case .scrollLock: "Scroll Lock"
        case .numLock: "Num Lock"
        case .menu: "Menu"
        case .commandTab: "Command-Tab (App Switcher)"
        case .spotlight: "Command-Space (Spotlight)"
        case .missionControl: "Mission Control"
        case .forceQuit: "Force Quit Applications"
        case .screenshot: "Screenshot"
        case .lockScreen: "Lock Screen"
        case .androidBack: "Back"
        case .androidHome: "Home"
        case .androidRecents: "Recents"
        case .androidVolumeUp: "Volume Up"
        case .androidVolumeDown: "Volume Down"
        case .androidPower: "Power"
        case .console(let number): "Ctrl+Alt+F\(number) (Console \(number))"
        }
    }

    static func help(_ keys: SendKeys, system: GuestOperatingSystem?) -> String? {
        switch (keys, system) {
        case (.controlAltDelete, .linux), (.controlAltDelete, nil):
            "The guest decides what this does; a Linux console usually restarts."
        case (.windowsKey, .linux), (.windowsKey, nil): "The Super key, alone."
        default: nil
        }
    }
}
