import SwiftUI

@MainActor
final class EditorAppDelegate: NSObject, NSApplicationDelegate {
    var openEditor: (() -> Void)?

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let openEditor else { return true }
        openEditor()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct PhotoPrintEditorApp: App {
    @NSApplicationDelegateAdaptor(EditorAppDelegate.self) private var delegate
    @Environment(\.openWindow) private var openWindow
    @StateObject private var editorModel = EditorModel()
    @StateObject private var mosaicModel = MosaicModel()
    @State private var section: WorkspaceSection = .editor
    @StateObject private var settings = AppSettings()
    @StateObject private var updateController = UpdateController()

    var body: some Scene {
        Window("Photo_Editor", id: "editor") {
            ContentView(section: $section, editorModel: editorModel, mosaicModel: mosaicModel)
                .onAppear {
                    delegate.openEditor = { [openWindow] in openWindow(id: "editor") }
                }
                .environmentObject(settings)
                .environment(\.locale, settings.language.locale)
                .frame(minWidth: 920, minHeight: 650)
        }
        .windowStyle(.titleBar)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(settings.text("О программе Photo_Editor", "About Photo_Editor")) {
                    AboutPanel.show(settings: settings, updateController: updateController)
                }
                Button(settings.text("Проверить обновления…", "Check for Updates…")) {
                    updateController.checkForUpdates()
                }
            }
            CommandGroup(replacing: .newItem) {
                Button(settings.text("Показать редактор", "Show Editor")) {
                    openWindow(id: "editor")
                }
                .keyboardShortcut("n")
            }
            CommandMenu(settings.text("Язык", "Language")) {
                Button(settings.language == .ru ? "✓ Русский" : "Русский") {
                    settings.language = .ru
                }
                Button(settings.language == .en ? "✓ English" : "English") {
                    settings.language = .en
                }
            }
        }
    }
}
