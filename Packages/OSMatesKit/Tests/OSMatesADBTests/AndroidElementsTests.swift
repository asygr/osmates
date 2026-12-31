import Foundation
import OSMatesApplication
import OSMatesDomain
import Synchronization
import Testing

@testable import OSMatesADB

@Suite(.timeLimit(.minutes(1))) struct AndroidElementsTests {
    static func node(
        _ kind: String, text: String = "", id: String = "", bounds: String, extra: String = "", children: String = ""
    ) -> String {
        """
        <node index="0" text="\(text)" resource-id="\(id)" class="android.widget.\(kind)" package="com.example.app" \
        content-desc="" checkable="false" checked="false" enabled="true" focusable="true" focused="false" \
        password="false" selected="false" bounds="\(bounds)" \(extra)>\(children)</node>
        """
    }

    static func screen(button: String = "Đăng nhập", rotation: Int = 0) -> String {
        let children =
            node("Button", text: button, id: "app:id/go", bounds: "[100,200][300,260]", extra: "clickable=\"true\"")
            + node("EditText", text: "typed &amp; &lt;b&gt;&#10;two", bounds: "[0,300][720,400]")
            + node("TextView", text: "below", bounds: "[0,1200][720,1400]")
            + node("TextView", text: "gone", bounds: "[0,0][0,0]")
        return """
            <?xml version='1.0' encoding='UTF-8' standalone='yes' ?><displays><display id="0">\
            <window index="0" title="Status" bounds="[0,0][720,50]" active="false" focused="false" id="3" \
            type="TYPE_SYSTEM"><hierarchy rotation="\(rotation)">\
            \(node("TextView", text: "12:00", bounds: "[0,0][100,50]"))</hierarchy></window>\
            <window index="1" title="Example" bounds="[0,0][720,1280]" active="true" focused="true" id="7" \
            type="TYPE_APPLICATION"><hierarchy rotation="\(rotation)">\
            \(node("FrameLayout", bounds: "[0,0][720,1280]", children: children))</hierarchy></window>\
            </display><display id="2"><window title="Other" bounds="[0,0][9,9]" id="9" type="TYPE_SYSTEM"/>\
            </display></displays>
            """
    }

    final class Phone: Sendable {
        let shown: Mutex<String>
        let scripts = Mutex<[String]>([])

        init(_ shown: String) { self.shown = Mutex(shown) }

        func connect() async throws -> any GuestAgent {
            try await AndroidGuestTests.connect { name in
                if name.hasSuffix(":wm size") { return { $0.answer("Physical size: 720x1280\n") } }
                guard name.contains("uiautomator") || name.contains("input tap") else { return nil }
                self.scripts.withLock { $0.append(name) }
                let answer = name.contains("uiautomator") ? self.shown.withLock(\.self) : ""
                return { $0.answer(answer) }
            }.0
        }
    }

    static let display = (width: 720, height: 1280)

    @Test func theFocusedWindowsElementsAreListed() async throws {
        let guest = try await Phone(Self.screen()).connect()
        let tree = try await guest.accessibilityTree(AccessibilityTreeRequest(), epoch: 1, display: Self.display)
        #expect(tree.scope == .focused)
        #expect(tree.elements.map(\.role) == [.window, .generic, .button, .textbox, .text])
        #expect(tree.elements.map(\.depth) == [0, 1, 2, 2, 2])
        #expect(tree.elements[0].name == "Example")
        let button = tree.elements[2]
        #expect(button.name == "Đăng nhập" && button.identifier == "app:id/go" && button.actions == [.invoke])
        #expect(button.box == ElementBox(x: 100, y: 200, width: 200, height: 60))
        #expect(tree.elements[3].value == "typed & <b>\ntwo" && tree.elements[3].actions == [.focus])
        // The box ends at the display's edge.
        #expect(tree.elements[4].box == ElementBox(x: 0, y: 1200, width: 720, height: 80))
        #expect(tree.elements[1].app == "com.example.app" && tree.elements[2].app == nil)
        let all = try await guest.accessibilityTree(
            AccessibilityTreeRequest(scope: .screen, includesOffscreen: true), epoch: 1, display: Self.display)
        #expect(all.elements.count == 8)
        #expect(all.elements.last?.states.contains(.offscreen) == true)
        // The same elements keep their refs.
        #expect(all.elements.contains { $0.ref == button.ref && $0.name == button.name })
    }

    @Test func limitsAndSubtreesHold() async throws {
        let guest = try await Phone(Self.screen()).connect()
        let few = try await guest.accessibilityTree(
            AccessibilityTreeRequest(maximumElements: 3), epoch: 1, display: Self.display)
        #expect(few.elements.count == 3 && few.truncation == .elements)
        let shallow = try await guest.accessibilityTree(
            AccessibilityTreeRequest(maximumDepth: 1), epoch: 1, display: Self.display)
        #expect(shallow.elements.map(\.isCut) == [false, true] && shallow.truncation == .depth)
        let part = try await guest.accessibilityTree(
            AccessibilityTreeRequest(scope: .element, ref: shallow.elements[1].ref), epoch: 1, display: Self.display)
        #expect(part.elements.map(\.role) == [.generic, .button, .textbox, .text])
        let turned = try await Phone(Self.screen(rotation: 1)).connect()
        let tree = try await turned.accessibilityTree(AccessibilityTreeRequest(), epoch: 1, display: Self.display)
        #expect(tree.elements.count > 1 && tree.elements.allSatisfy { $0.box == nil }, "the picture has yet to turn")
    }

    // The boxes are the picture's, as an agent sees it and clicks on it.
    @Test func aTurnedScreensElementsAreWhereItsPictureHasThem() async throws {
        let turned = (width: 1280, height: 720)
        let guest = try await Phone(Self.screen(rotation: 1)).connect()
        let tree = try await guest.accessibilityTree(AccessibilityTreeRequest(), epoch: 1, display: turned)
        #expect(tree.displayWidth == 1280)
        #expect(tree.elements.first { $0.role == .button }?.box == ElementBox(x: 100, y: 200, width: 200, height: 60))
        let upright = try await Phone(Self.screen()).connect()
        let old = try await upright.accessibilityTree(AccessibilityTreeRequest(), epoch: 1, display: turned)
        #expect(old.elements.allSatisfy { $0.box == nil })
        for quarters in ["4", "-1", "x"] {
            #expect(try UIDump(Data("<hierarchy rotation=\"\(quarters)\"/>".utf8)).turn == nil)
        }
    }

    @Test func anActionTapsTheElementWhereItIsNow() async throws {
        let phone = Phone(Self.screen())
        let guest = try await phone.connect()
        let tree = try await guest.accessibilityTree(AccessibilityTreeRequest(), epoch: 1, display: Self.display)
        let button = tree.elements[2].ref
        // Each dump numbers the windows anew, and here another came in front.
        phone.shown.withLock { shown in
            shown = shown.replacing("[100,200][300,260]", with: "[100,600][300,660]").replacing(
                "id=\"7\"", with: "id=\"12\""
            )
            .replacing(
                "<display id=\"0\">",
                with: "<display id=\"0\"><window title=\"Volume\" type=\"TYPE_SYSTEM\" id=\"11\"/>")
        }
        let result = try await guest.act(ElementAction(ref: button, kind: .invoke), epoch: 1)
        #expect(result.pattern == .invoke && result.effect == .unknown)
        #expect(phone.scripts.withLock { $0.last } == "shell,v2,raw:input tap 200 630")
        // Another element in its place, another epoch and a ref never given are stale, and none is tapped.
        phone.shown.withLock { $0 = Self.screen(button: "Delete all") }
        for (ref, epoch) in [(button, UInt64(1)), (button, 2), ("aaaaa1", 1)] {
            await #expect {
                _ = try await guest.act(ElementAction(ref: ref, kind: .invoke), epoch: epoch)
            } throws: { if case ServiceError.staleElement(ref, _) = $0 { true } else { false } }
        }
        await #expect(throws: ServiceError.self) {
            _ = try await guest.act(ElementAction(ref: tree.elements[4].ref, kind: .invoke), epoch: 1)
        }
        await #expect {
            _ = try await guest.act(ElementAction(ref: button, kind: .setValue, value: "x"), epoch: 1)
        } throws: { if case ServiceError.guestFeatureUnavailable = $0 { true } else { false } }
        #expect(phone.scripts.withLock { $0.filter { $0.contains("input tap") }.count } == 1)
    }

    @Test func aRowThatTakesTheTapHasTheWordsUnderIt() async throws {
        let tap = "clickable=\"true\""
        let row = Self.node(
            "LinearLayout", bounds: "[0,0][720,100]", extra: tap,
            children: Self.node("TextView", text: "Network", bounds: "[0,0][300,50]")
                + Self.node("Switch", text: "On", bounds: "[600,0][720,100]", extra: tap)
                + Self.node("TextView", text: "Wi-Fi, hotspot", bounds: "[0,50][300,100]"))
        let guest = try await Phone("<hierarchy rotation=\"0\">\(row)</hierarchy>").connect()
        let tree = try await guest.accessibilityTree(AccessibilityTreeRequest(), epoch: 1, display: Self.display)
        #expect(tree.elements.map(\.name) == ["Network, Wi-Fi, hotspot", "Network", "On", "Wi-Fi, hotspot"])
    }

    @Test(arguments: [
        "", "<hierarchy>", "not xml", "<a><b></a></b>",
        "<!DOCTYPE a [<!ENTITY x \"y\">]><hierarchy><node text=\"&x;\"/></hierarchy>",
        "<!DOCTYPE a SYSTEM \"file:///etc/passwd\"><a/>",
        String(repeating: "<node>", count: 300) + String(repeating: "</node>", count: 300),
        "<h>" + String(repeating: "<node/>", count: 10_001) + "</h>",
    ]) func aScreenThatIsntADumpIsRefused(_ xml: String) {
        #expect(throws: UIDump.Failure.self) { _ = try UIDump(Data(xml.utf8)) }
    }

    @Test func boundsThatArentARectangleAreNone() {
        #expect(UIDump.box("[-5,0][10,20]") == UIDump.Box(left: -5, top: 0, right: 10, bottom: 20))
        for text in ["", "[1,2]", "[5,5][5,9]", "[9999999999999999999,0][1,1]", "[1,1][0,0]", "[٣,1][9,9]"] {
            #expect(UIDump.box(text) == nil)
        }
    }
}
