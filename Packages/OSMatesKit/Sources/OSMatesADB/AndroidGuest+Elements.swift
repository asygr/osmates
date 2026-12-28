import Foundation
import OSMatesApplication
import OSMatesDomain

extension AndroidGuest {
    public func accessibilityTree(
        _ request: AccessibilityTreeRequest, epoch: UInt64, display: (width: Int, height: Int)?
    ) async throws -> AccessibilityTree {
        guard let display else { throw ServiceError.elementsWithoutAScreen }
        let started = ContinuousClock.now
        let dump = try await screen(within: request.timeout)
        // Android's bounds are of the screen as it is turned, and so is what the display shows, a moment later.
        let turned = try await dump.turn?.turned(panel(within: request.timeout + AccessibilityLimits.lateness))
        let (roots, scope) = try roots(of: request, in: dump, epoch: epoch)
        var tree = refs.withLock { refs in
            refs.makeRoom(for: epoch)
            return Self.tree(
                dump, from: roots, scope: scope, request: request, display: display,
                hasPlaces: turned.map { $0 == display } ?? false
            ) {
                refs.ref(for: $0, epoch: epoch)
            }
        }
        let most = request.timeout + AccessibilityLimits.lateness
        tree.elapsed = Milliseconds(Int64(min(ContinuousClock.now - started, most) / .milliseconds(1)))
        do {
            try tree.validate(against: request)
        } catch let error as AccessibilityError {
            throw connection.violation(error.description)
        }
        return tree
    }

    // A tap where the element is now. Another element in its place is stale rather than tapped.
    public func act(_ action: ElementAction, epoch: UInt64) async throws -> ElementActionResult {
        let pattern: ElementPattern
        switch action.kind {
        case .invoke: pattern = .invoke
        case .toggle: pattern = .toggle
        case .focus: pattern = .setFocus
        case .select, .setValue, .expand, .collapse, .scrollIntoView:
            throw ServiceError.guestFeatureUnavailable(
                "Android's elements can be tapped alone: invoke, toggle or focus one, or use the pointer and keys")
        }
        let dump = try await screen(within: action.timeout)
        let node = dump.nodes[try index(of: action.ref, in: dump, epoch: epoch)]
        guard Self.actions(of: node).contains(action.kind), let box = node.box else {
            throw ServiceError.guestRequestFailed("\(action.ref) doesn't take \(action.kind.rawValue).")
        }
        let x = max(0, box.left + (box.right - box.left) / 2)
        let y = max(0, box.top + (box.bottom - box.top) / 2)
        _ = try await shell.succeed("input tap \(x) \(y)", within: action.timeout + AccessibilityLimits.lateness)
        return ElementActionResult(pattern: pattern, effect: .unknown)
    }

    // One dump at a time: Android has one UiAutomation, and a second fails.
    private func screen(within timeout: Duration) async throws -> UIDump {
        let script = """
            f=/data/local/tmp/osmates-$$.xml
            trap 'rm -f $f' EXIT
            trap 'exit 1' HUP TERM
            uiautomator dump --windows $f >/dev/null
            [ -s $f ] || uiautomator dump $f >/dev/null
            [ -s $f ] || exit 1
            cat $f
            """
        let xml = try await dumps.through {
            try await shell.succeed(
                script, limit: UIDump.maximumSize, within: timeout + AccessibilityLimits.lateness)
        }
        do {
            return try UIDump(xml)
        } catch {
            throw ServiceError.guestRequestFailed("Android gave \(error.words).")
        }
    }

    private func index(of ref: String, in dump: UIDump, epoch: UInt64) throws -> Int {
        guard let key = refs.withLock({ $0.key(of: ref, epoch: epoch) }) else {
            throw ServiceError.staleElement(ref: ref, reason: "it is from another listing")
        }
        guard let index = dump.nodes.firstIndex(where: { $0.key == key }) else {
            throw ServiceError.staleElement(ref: ref, reason: "it is no longer on the screen as it was listed")
        }
        return index
    }

    private func roots(of request: AccessibilityTreeRequest, in dump: UIDump, epoch: UInt64) throws
        -> ([Int], AccessibilityScope)
    {
        if request.scope == .element {
            return ([try index(of: request.ref ?? "", in: dump, epoch: epoch)], .element)
        }
        let all = dump.nodes.indices.filter { dump.nodes[$0].depth == 0 }
        guard request.scope == .focused else { return (all, .screen) }
        // A plain dump is the active window's.
        let focused = all.filter { index in
            let node = dump.nodes[index]
            return !node.isWindow || node.holds("focused") || node.holds("active")
        }
        return focused.isEmpty ? (all, .screen) : (focused, .focused)
    }

    static func tree(
        _ dump: UIDump, from roots: [Int], scope: AccessibilityScope, request: AccessibilityTreeRequest,
        display: (width: Int, height: Int), hasPlaces: Bool, ref: (Int) -> String
    ) -> AccessibilityTree {
        var elements: [AccessibilityElement] = []
        var walked = 0
        var truncation: AccessibilityTruncation?
        walk: for root in roots {
            let base = dump.nodes[root].depth
            var range = dump.subtree(of: root)
            while let index = range.first {
                guard walked < request.maximumElements else {
                    truncation = .elements
                    break walk
                }
                walked += 1
                let node = dump.nodes[index]
                let rest = dump.subtree(of: index)
                guard node.box != nil || request.includesOffscreen else {
                    range = rest.upperBound..<range.upperBound
                    continue
                }
                var element = element(
                    node, ref: ref(node.key), depth: node.depth - base,
                    box: hasPlaces ? box(of: node, on: display) : nil)
                if element.name.isEmpty, node.holds("clickable") {
                    element.name = clean(words(under: index, in: dump), AccessibilityLimits.maximumName)
                }
                if index == root || node.text("package") != elements.last(where: { $0.app != nil })?.app {
                    element.app = clean(node.text("package"), AccessibilityLimits.maximumApp)
                }
                if element.depth == request.maximumDepth, rest.count > 1 {
                    element.isCut = true
                    truncation = truncation ?? .depth
                    range = rest.upperBound..<range.upperBound
                } else {
                    range = (index + 1)..<range.upperBound
                }
                elements.append(element)
            }
        }
        return AccessibilityTree(
            displayWidth: display.width, displayHeight: display.height, scope: scope, elements: elements,
            walked: walked, truncation: truncation)
    }

    // A row that takes the tap has its words in the views under it, as Android's screen reader says them.
    private static func words(under index: Int, in dump: UIDump) -> String {
        var words: [String] = []
        var range = dump.subtree(of: index).dropFirst()
        while let next = range.first, words.count < 4 {
            let node = dump.nodes[next]
            guard !node.holds("clickable"), !node.holds("password") else {
                range = range[dump.subtree(of: next).upperBound...]
                continue
            }
            if let own = [node.text("content-desc"), node.text("text")].first(where: { !$0.isEmpty }) {
                words.append(own)
            }
            range = range.dropFirst()
        }
        return words.joined(separator: ", ")
    }

    private static func element(
        _ node: UIDump.Node, ref: String, depth: Int, box: ElementBox?
    ) -> AccessibilityElement {
        let text = node.text("text")
        let label =
            [node.text("content-desc"), node.isWindow ? node.text("title") : node.isTextBox ? "" : text]
            .first { !$0.isEmpty } ?? node.text("hint")
        let value =
            node.holds("password") || text.isEmpty || text == label
            ? nil : GuestText.cut(text, maximumBytes: AccessibilityLimits.maximumValue)
        let identifier = clean(node.text("resource-id"), AccessibilityLimits.maximumIdentifier)
        var states: [AccessibilityState] = []
        if node.holds("focused") { states.append(.focused) }
        if node.holds("focusable") { states.append(.focusable) }
        if node.attributes["enabled"] == "false" { states.append(.disabled) }
        if node.holds("selected") { states.append(.selected) }
        if node.holds("checked") { states.append(.checked) }
        if node.holds("password") { states.append(.password) }
        if node.box == nil { states.append(.offscreen) }
        return AccessibilityElement(
            ref: ref, depth: depth, role: role(of: node),
            native: clean(node.text(node.isWindow ? "type" : "class"), AccessibilityLimits.maximumNative),
            name: clean(label, AccessibilityLimits.maximumName), identifier: identifier.isEmpty ? nil : identifier,
            value: value?.text, isValueCut: value?.isCut ?? false, box: box, states: states,
            actions: actions(of: node))
    }

    private static func box(of node: UIDump.Node, on display: (width: Int, height: Int)) -> ElementBox? {
        guard let box = node.box else { return nil }
        let left = max(0, box.left)
        let top = max(0, box.top)
        let width = min(display.width, box.right) - left
        let height = min(display.height, box.bottom) - top
        guard width > 0, height > 0 else { return nil }
        return ElementBox(x: left, y: top, width: width, height: height)
    }

    private static func actions(of node: UIDump.Node) -> [ElementActionKind] {
        guard !node.isWindow, node.box != nil, node.holds("enabled") else { return [] }
        var actions: [ElementActionKind] = []
        if node.holds("clickable") {
            actions.append(.invoke)
            if node.holds("checkable") { actions.append(.toggle) }
        }
        if node.holds("focusable"), node.isTextBox { actions.append(.focus) }
        return actions
    }

    private static func role(of node: UIDump.Node) -> AccessibilityRole {
        if node.isWindow { return .window }
        return switch node.text("class").split(separator: ".").last ?? "" {
        case "Button", "ImageButton", "ToggleButton": .button
        case "CheckBox": .checkbox
        case "Switch": .switch
        case "RadioButton": .radio
        case "EditText", "AutoCompleteTextView": .textbox
        case "TextView": .text
        case "ImageView": .img
        case "ProgressBar": .progressbar
        case "SeekBar": .slider
        case "Spinner": .combobox
        case "ListView", "RecyclerView": .list
        case "GridView": .grid
        case "WebView": .document
        default: .generic
        }
    }

    private static func clean(_ text: String, _ limit: Int) -> String {
        GuestText.cut(GuestText.printable(text), maximumBytes: limit).text
    }
}
