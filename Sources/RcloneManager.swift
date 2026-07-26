import Foundation
import AppKit

class RcloneManager {
    static let shared = RcloneManager()
    
    private init() {}
    
    var appSupportDirectory: URL {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("FilenMount")
    }
    
    var managedRcloneURL: URL {
        return appSupportDirectory.appendingPathComponent("rclone")
    }
    
    var configFileURL: URL {
        return appSupportDirectory.appendingPathComponent("rclone.conf")
    }
    
    // MARK: - Rclone Binary Discovery
    
    var rclonePath: String {
        let fm = FileManager.default
        
        let managedPath = managedRcloneURL.path
        if fm.isExecutableFile(atPath: managedPath) {
            return managedPath
        }
        
        let home = NSHomeDirectory()
        let candidates = [
            "\(home)/.local/bin/rclone",
            "\(home)/.homebrew/bin/rclone",
            "\(home)/rclone/rclone",
            "\(home)/bin/rclone",
            "/opt/homebrew/bin/rclone",
            "/usr/local/bin/rclone",
            "/opt/local/bin/rclone",
            "/usr/bin/rclone",
        ]
        
        for path in candidates {
            if fm.isExecutableFile(atPath: path) {
                return path
            }
        }
        
        let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        for dir in pathEnv.split(separator: ":") {
            let candidate = "\(dir)/rclone"
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        
        let whichProcess = Process()
        whichProcess.executableURL = URL(fileURLWithPath: "/bin/zsh")
        whichProcess.arguments = ["-l", "-c", "which rclone"]
        let pipe = Pipe()
        whichProcess.standardOutput = pipe
        whichProcess.standardError = FileHandle.nullDevice
        do {
            try whichProcess.run()
            let group = DispatchGroup()
            group.enter()
            DispatchQueue.global().async {
                whichProcess.waitUntilExit()
                group.leave()
            }
            _ = group.wait(timeout: .now() + 5)
            if whichProcess.isRunning { whichProcess.terminate() }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !output.isEmpty && fm.isExecutableFile(atPath: output) {
                return output
            }
        } catch {}
        
        return ""
    }
    
    var rcloneAvailable: Bool {
        return !rclonePath.isEmpty
    }
    
    var isManaged: Bool {
        let path = rclonePath
        return !path.isEmpty && path == managedRcloneURL.path
    }
    
    // MARK: - Raw rclone runner (no --config)
    
    func runRcloneRaw(_ arguments: [String]) throws -> (out: String, err: String, status: Int32) {
        let path = rclonePath
        guard !path.isEmpty else {
            throw NSError(domain: "RcloneManager", code: 3, userInfo: [NSLocalizedDescriptionKey: "rclone is not available."])
        }
        
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        
        try process.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        
        return (String(data: outData, encoding: .utf8) ?? "",
                String(data: errData, encoding: .utf8) ?? "",
                process.terminationStatus)
    }
    
    // MARK: - rclone runner with --config
    
    func runRclone(_ arguments: [String]) throws -> (out: String, err: String, status: Int32) {
        let path = rclonePath
        guard !path.isEmpty else {
            throw NSError(domain: "RcloneManager", code: 3, userInfo: [NSLocalizedDescriptionKey: "rclone is not available."])
        }
        
        let fm = FileManager.default
        let configDir = configFileURL.deletingLastPathComponent().path
        if !fm.fileExists(atPath: configDir) {
            try fm.createDirectory(atPath: configDir, withIntermediateDirectories: true)
        }
        
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["--config", configFileURL.path] + arguments
        process.standardInput = FileHandle.nullDevice
        
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        
        try process.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        
        return (String(data: outData, encoding: .utf8) ?? "",
                String(data: errData, encoding: .utf8) ?? "",
                process.terminationStatus)
    }
    
    // MARK: - Obscure helper
    
    func obscure(_ value: String) throws -> String {
        let result = try runRcloneRaw(["obscure", value])
        guard result.status == 0 else {
            throw NSError(domain: "RcloneManager", code: 5,
                          userInfo: [NSLocalizedDescriptionKey: "Failed to obscure value: \(result.err)"])
        }
        return result.out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    
    // MARK: - Version
    
    func getVersion() -> String {
        let path = rclonePath
        guard !path.isEmpty else { return "None" }
        
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["version"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        
        do {
            try process.run()
            process.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(data: data, encoding: .utf8) ?? ""
            if let firstLine = output.split(separator: "\n").first {
                return String(firstLine)
            }
            return "Unknown"
        } catch {
            return "Error: \(error.localizedDescription)"
        }
    }
    
    // MARK: - Managed rclone Download
    
    func downloadRclone(progressHandler: @escaping (Double) -> Void) async throws -> String {
        let armURL = URL(string: "https://downloads.rclone.org/rclone-current-osx-arm64.zip")!
        let amdURL = URL(string: "https://downloads.rclone.org/rclone-current-osx-amd64.zip")!
        
        let fm = FileManager.default
        try fm.createDirectory(at: appSupportDirectory, withIntermediateDirectories: true)
        
        let extractDir = appSupportDirectory.appendingPathComponent("rclone_extract_temp")
        if fm.fileExists(atPath: extractDir.path) {
            try fm.removeItem(at: extractDir)
        }
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
        
        defer { try? fm.removeItem(at: extractDir) }
        
        func extractZip(at zipURL: URL, to destDir: URL) throws {
            let ditto = Process()
            ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            ditto.arguments = ["-x", "-k", zipURL.path, destDir.path]
            ditto.standardOutput = FileHandle.nullDevice
            ditto.standardError = FileHandle.nullDevice
            try ditto.run()
            ditto.waitUntilExit()
            guard ditto.terminationStatus == 0 else {
                throw NSError(domain: "RcloneManager", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Failed to extract zip file (ditto exit \(ditto.terminationStatus))."])
            }
        }
        
        func findRcloneBinary(in dir: URL) throws -> URL {
            let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: nil)
            while let fileURL = enumerator?.nextObject() as? URL {
                if fileURL.lastPathComponent == "rclone" {
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: fileURL.path, isDirectory: &isDir), !isDir.boolValue {
                        return fileURL
                    }
                }
            }
            throw NSError(domain: "RcloneManager", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Could not find rclone binary in extracted archive."])
        }
        
        log("Downloading arm64 rclone...")
        let armExtractDir = extractDir.appendingPathComponent("arm64")
        try fm.createDirectory(at: armExtractDir, withIntermediateDirectories: true)
        let armTempURL = try await downloadFile(from: armURL, progressHandler: { p in progressHandler(p * 0.5) })
        try extractZip(at: armTempURL, to: armExtractDir)
        try? fm.removeItem(at: armTempURL)
        let armBinary = try findRcloneBinary(in: armExtractDir)
        
        log("Downloading amd64 rclone...")
        let amdExtractDir = extractDir.appendingPathComponent("amd64")
        try fm.createDirectory(at: amdExtractDir, withIntermediateDirectories: true)
        let amdTempURL = try await downloadFile(from: amdURL, progressHandler: { p in progressHandler(0.5 + p * 0.5) })
        try extractZip(at: amdTempURL, to: amdExtractDir)
        try? fm.removeItem(at: amdTempURL)
        let amdBinary = try findRcloneBinary(in: amdExtractDir)
        
        log("Creating universal binary via lipo...")
        if fm.fileExists(atPath: managedRcloneURL.path) {
            try fm.removeItem(at: managedRcloneURL)
        }
        
        let lipo = Process()
        lipo.executableURL = URL(fileURLWithPath: "/usr/bin/lipo")
        lipo.arguments = ["-create", armBinary.path, amdBinary.path, "-output", managedRcloneURL.path]
        lipo.standardOutput = FileHandle.nullDevice
        let lipoErr = Pipe()
        lipo.standardError = lipoErr
        try lipo.run()
        lipo.waitUntilExit()
        
        guard lipo.terminationStatus == 0 else {
            let errData = lipoErr.fileHandleForReading.readDataToEndOfFile()
            let errStr = String(data: errData, encoding: .utf8) ?? "unknown error"
            throw NSError(domain: "RcloneManager", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "Failed to create universal binary: \(errStr)"])
        }
        
        let chmod = Process()
        chmod.executableURL = URL(fileURLWithPath: "/bin/chmod")
        chmod.arguments = ["+x", managedRcloneURL.path]
        try chmod.run()
        chmod.waitUntilExit()
        
        log("Managed rclone installed successfully at: \(managedRcloneURL.path)")
        return managedRcloneURL.path
    }
    
    private func downloadFile(from url: URL, progressHandler: @escaping (Double) -> Void) async throws -> URL {
        let delegate = RcloneDownloadDelegate(progressHandler: progressHandler)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        let (tempURL, _) = try await session.download(from: url)
        return tempURL
    }
    
    // MARK: - Uninstall Managed Rclone
    
    func uninstallManagedRclone() throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: managedRcloneURL.path) {
            try fm.removeItem(at: managedRcloneURL)
            log("Uninstalled managed rclone binary.")
        }
    }
    
    func openRcloneLocation() {
        NSWorkspace.shared.selectFile(managedRcloneURL.path, inFileViewerRootedAtPath: appSupportDirectory.path)
    }
    
    // MARK: - Config Queries
    
    func isFilenConfigured() -> Bool {
        let result = try? runRclone(["listremotes"])
        guard let out = result?.out else { return false }
        let remotes = out.split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }
        return remotes.contains("filen:")
    }
    
    func getFilenEmail() -> String? {
        guard let content = try? String(contentsOfFile: configFileURL.path, encoding: .utf8) else { return nil }
        
        var inFilenSection = false
        for line in content.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "[filen]" {
                inFilenSection = true
                continue
            }
            if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
                inFilenSection = false
                continue
            }
            if inFilenSection && trimmed.lowercased().hasPrefix("email") {
                let parts = trimmed.components(separatedBy: "=")
                if parts.count >= 2 {
                    return parts[1...].joined(separator: "=").trimmingCharacters(in: .whitespaces)
                }
            }
        }
        return nil
    }
    
    // MARK: - Config Write / Delete
    
    func configureFilenRemote(email: String, password: String, apiKey: String) throws {
        try? deleteFilenRemote()
        
        let obscuredPassword = try obscure(password)
        let obscuredApiKey = try obscure(apiKey)
        
        let fm = FileManager.default
        let configDir = configFileURL.deletingLastPathComponent().path
        if !fm.fileExists(atPath: configDir) {
            try fm.createDirectory(atPath: configDir, withIntermediateDirectories: true)
        }
        
        let config = """
        [filen]
        type = filen
        email = \(email)
        password = \(obscuredPassword)
        api_key = \(obscuredApiKey)
        
        """
        
        try config.write(to: configFileURL, atomically: true, encoding: .utf8)
        log("Wrote filen config to \(configFileURL.path)")
        
        let verify = try runRclone(["listremotes"])
        log("listremotes after config: \(verify.out.trimmingCharacters(in: .whitespacesAndNewlines))")
    }
    
    func deleteFilenRemote() throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: configFileURL.path) {
            try fm.removeItem(at: configFileURL)
            log("Deleted rclone config file.")
        }
    }
}

class RcloneDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    let progressHandler: (Double) -> Void
    
    init(progressHandler: @escaping (Double) -> Void) {
        self.progressHandler = progressHandler
    }
    
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 {
            let progress = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
            progressHandler(progress)
        }
    }
    
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
    }
}
