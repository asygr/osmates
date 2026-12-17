import AppKit
import OSMatesExpectations
import OSMatesInterface
import OSMatesPresentation
import OSMatesTesting
import SwiftUI
import Testing

// Finish Updating's sheet grows with what it says, so a failure never hides a row or a button behind a scroll.
@MainActor
@Suite(.serialized)
struct FinishUpdatingLayoutTests {
    @Test func theSheetGrowsForAFailure() async throws {
        let fixture = OnboardingFixtures.Update()
        let model = fixture.model()
        await model.check()
        try #require(model.rows.count == 4)
        let waiting = try await Self.height(of: fixture.sheet(model))

        let finishing = Task { await model.finish() }
        try await observing { model.rows.first?.step == .suspending }
        fixture.failTheDrain()
        await finishing.value
        try #require(model.failure != nil)
        let failed = try await Self.height(of: fixture.sheet(model))

        #expect(failed > waiting, "\(failed) after the failure, \(waiting) before")
    }

    private static func height(of view: some View) async throws -> CGFloat {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await ViewSettling.settle(host)
        return host.fittingSize.height
    }
}
