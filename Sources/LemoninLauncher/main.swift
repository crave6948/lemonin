import AppKit
import Foundation
import LemoninApp
import LemoninCore

let app = NSApplication.shared
let delegate = AppDelegate.shared
app.delegate = delegate

var dragMonitor: GlobalDragMonitor?
var menuBarController: MenuBarController?

delegate.onDidFinishLaunching = { @MainActor in
    InputPromptRegistry.shared.defaultPrompter = AskInputDialogPresenter.shared

    let monitor = GlobalDragMonitor()
    GlobalDragMonitor.shared = monitor
    monitor.start()
    dragMonitor = monitor

    let menuBar = MenuBarController(dragMonitor: monitor)
    menuBarController = menuBar
    print("🍋 lemonin Menu Bar & Global drag monitor started.")
}
delegate.onWillTerminate = { @MainActor in
    dragMonitor?.stop()
    GlobalDragMonitor.shared = nil
}

_ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
