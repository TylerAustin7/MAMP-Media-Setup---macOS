import AppKit

enum MAMPProSSL {
    private static let bundleIdentifier = "de.appsolute.mamppro"

    static func siteNames() throws -> [String] {
        let reply = try request("lial")
        guard let sites = reply.paramDescriptor(forKeyword: code("----")),
              sites.descriptorType == code("list") else {
            throw SSLService.Failure("MAMP PRO did not return its site list.")
        }
        return (0..<sites.numberOfItems).compactMap { sites.atIndex($0 + 1)?.stringValue }
    }

    static func createSite(hostname: String, documentRoot: URL, enableSSL: Bool = true,
                           expectedRoot: PortableBackup.RestoreDestination? = nil) throws {
        let host = try SSLService.hostname(hostname)
        guard host != "localhost" else {
            throw SSLService.Failure("MAMP PRO reserves localhost. Choose a site name such as mysite.test.")
        }
        guard documentRoot.isFileURL, let identity = try PortableBackup.restoreDestination(at: documentRoot) else {
            throw SSLService.Failure("Choose an existing document root folder.")
        }
        if let expectedRoot, identity != expectedRoot {
            throw SSLService.Failure("The restored site folder changed. Check the document root before adding it to MAMP PRO.")
        }
        guard try !siteNames().contains(where: { $0.caseInsensitiveCompare(host) == .orderedSame }) else {
            throw SSLService.Failure("This site already exists. Use its SSL settings to choose a certificate.")
        }
        guard try PortableBackup.restoreDestination(at: documentRoot) == identity else {
            throw SSLService.Failure("The document root changed while waiting for MAMP PRO. Select the folder again.")
        }
        _ = try request("addh", parameters: [
            "----": NSAppleEventDescriptor(string: host),
            "pdoc": NSAppleEventDescriptor(string: documentRoot.path),
            "pssl": NSAppleEventDescriptor(boolean: enableSSL)
        ])
        guard try siteNames().contains(where: { $0.caseInsensitiveCompare(host) == .orderedSame }) else {
            throw SSLService.Failure("MAMP PRO did not confirm site creation. Check the MAMP PRO window for any setup prompts.")
        }
    }

    static var canRestartWebServer: Bool {
        serverEvent(named: "start server") != nil && serverEvent(named: "stop server") != nil
    }

    static func restartWebServer(_ server: SSLWebServer) throws {
        guard let start = serverEvent(named: "start server"), let stop = serverEvent(named: "stop server") else {
            throw SSLService.Failure("This MAMP PRO version can restart its full stack from its own window.")
        }
        let parameters = ["----": NSAppleEventDescriptor(string: server.rawValue)]
        func status() throws -> String {
            try request("stat", parameters: parameters).paramDescriptor(forKeyword: code("----"))?.stringValue ?? ""
        }
        let initial = try status()
        if initial == "running" {
            _ = try request(stop, parameters: parameters)
            try awaitState("stopped", read: status)
        } else if initial != "stopped" {
            throw SSLService.Failure("Wait for MAMP PRO’s \(server.rawValue) to finish its current operation.")
        }
        _ = try request(start, parameters: parameters)
        try awaitState("running", read: status)
    }

    private static func awaitState(_ target: String, read: () throws -> String) throws {
        for _ in 0..<30 {
            if try read() == target { return }
            Thread.sleep(forTimeInterval: 0.5)
        }
        throw SSLService.Failure("MAMP PRO did not report the web server as \(target). Check its server log.")
    }

    private static func serverEvent(named name: String) -> String? {
        let url = URL(fileURLWithPath: "/Applications/MAMP PRO.app/Contents/Resources/mamp-pro.sdef")
        guard let dictionary = try? XMLDocument(contentsOf: url, options: .nodeLoadExternalEntitiesNever),
              let commands = try? dictionary.nodes(forXPath: "/dictionary/suite/command[@name='\(name)']/@code"),
              commands.count == 1, let value = commands.first?.stringValue,
              value.utf8.count == 8, value.hasPrefix("mpcs") else { return nil }
        return String(value.suffix(4))
    }

    private static func request(_ eventID: String, parameters: [String: NSAppleEventDescriptor] = [:]) throws -> NSAppleEventDescriptor {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty else {
            throw SSLService.Failure("Open MAMP PRO, wait for its main window, then try again.")
        }
        let event = NSAppleEventDescriptor(eventClass: code("mpcs"), eventID: code(eventID),
                                           targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: bundleIdentifier),
                                           returnID: -1, transactionID: 0)
        for (key, value) in parameters {
            event.setParam(value, forKeyword: code(key))
        }
        do {
            let reply = try event.sendEvent(options: .waitForReply, timeout: 60)
            if let status = reply.paramDescriptor(forKeyword: code("errn")), status.int32Value != 0 {
                throw NSError(domain: NSOSStatusErrorDomain, code: Int(status.int32Value), userInfo: [
                    NSLocalizedDescriptionKey: reply.paramDescriptor(forKeyword: code("errs"))?.stringValue
                        ?? "MAMP PRO returned error \(status.int32Value)."
                ])
            }
            return reply
        } catch let error as NSError where error.code == -1743 {
            throw SSLService.Failure("Allow MAMP Media Setup to control MAMP PRO in System Settings → Privacy & Security → Automation.")
        }
    }

    private static func code(_ text: String) -> UInt32 {
        text.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }
}
