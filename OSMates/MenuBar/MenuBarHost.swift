import OSMatesInterface
import OSMatesPresentation
import SwiftUI

struct MenuBarHost: View {
    let model: MenuBarModel
    let library: LibraryModel
    let questions: AgentQuestions
    let update: UpdateModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let actions = MenuBarActions(library: library, openWindow: openWindow)
        MenuBarMenu(
            model.content,
            handlers: MenuBarHandlers(
                perform: { action, machine in Task { await actions.perform(action, on: machine) } },
                answer: { questions.show($0.id) },
                finishUpdate: {
                    Task {
                        await actions.showLibrary()
                        update.change()
                    }
                },
                showLibrary: { Task { await actions.showLibrary() } }))
    }
}
