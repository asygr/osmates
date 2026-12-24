import OSMatesInterface
import OSMatesPresentation
import SwiftUI

struct MenuBarHost: View {
    @Environment(LibraryModel.self) private var library
    @Environment(AgentQuestions.self) private var questions
    @Environment(UpdateModel.self) private var update
    @Environment(RemoteViewersModel.self) private var viewers
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let actions = MenuBarActions(library: library, openWindow: openWindow)
        MenuBarMenu(
            MenuBarContent(
                items: library.items, isLoaded: library.isLoaded, isUnreachable: library.connectionProblem != nil,
                isUpdating: library.otherBuild != nil, questions: questions.all, viewers: viewers.names),
            update: update,
            handlers: MenuBarHandlers(
                perform: { action, item in Task { await actions.perform(action, on: item) } },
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
