import Cocoa

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var status: StatusController?
    private var openedWithFiles = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMainMenu()
        status = StatusController()
        _ = Api.shared

        // Avvio automatico: attivo di default al primo avvio; il percorso dell'app viene aggiornato a ogni avvio.
        let d = UserDefaults.standard
        if !d.bool(forKey: "loginSetupDone") {
            LoginItem.setEnabled(true)
            d.set(true, forKey: "loginSetupDone")
        } else if LoginItem.isEnabled {
            LoginItem.setEnabled(true)
        }

        // Aperta a mano: mostra la finestra. Aperta all'avvio del Mac: solo l'icona in alto.
        let atLogin = CommandLine.arguments.contains("--login")
        if !atLogin && !openedWithFiles {
            MainWindow.shared.show()
        }
    }

    /// PDF aperti con "Apri con > Print+" o trascinati sull'icona dell'app.
    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        openedWithFiles = true
        MainWindow.shared.open(filenames.map { URL(fileURLWithPath: $0) })
        sender.reply(toOpenOrPrint: .success)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainWindow.shared.show()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false   // resta l'icona nella barra in alto
    }

    /// Menu dell'app: serve per copia/incolla e per le scorciatoie.
    private func buildMainMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Chiudi finestra", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(withTitle: "Esci da Print+", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        main.addItem(editItem)
        let edit = NSMenu(title: "Modifica")
        edit.addItem(withTitle: "Annulla", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Ripeti", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(NSMenuItem.separator())
        edit.addItem(withTitle: "Taglia", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copia", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Incolla", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Seleziona tutto", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit

        NSApp.mainMenu = main
    }
}

if let i = CommandLine.arguments.firstIndex(of: "--selftest") {
    let dir = i + 1 < CommandLine.arguments.count ? CommandLine.arguments[i + 1] : NSTemporaryDirectory() + "printplus-selftest"
    exit(SelfTest.run(dir))
}

let app = NSApplication.shared
let appDelegate = AppDelegate()
app.delegate = appDelegate
app.setActivationPolicy(.accessory)
app.run()
