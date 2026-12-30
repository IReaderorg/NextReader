import Flutter
import UIKit
import UniformTypeIdentifiers

/// Persist an opaque directory grant, never a raw path that can go stale or
/// outlive the document provider's approval. Archive bytes stay out of Dart.
final class FolderBridge: NSObject, UIDocumentPickerDelegate {
  private let io = DispatchQueue(label: "dev.omnira.app.backups", qos: .utility)
  private var selection: FlutterResult?
  private let files = FileManager.default
  private enum Failure: Error { case unavailable, unconfirmed }

  init(messenger: FlutterBinaryMessenger) {
    super.init()
    FlutterMethodChannel(name: "dev.omnira.app/folders", binaryMessenger: messenger)
      .setMethodCallHandler { [weak self] call, result in
        guard let self = self else { return result(Self.error()) }
        if call.method == "pick" {
          guard let host = AppDelegate.presenter, self.selection == nil else { return result(Self.error()) }
          let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
          picker.delegate = self
          picker.allowsMultipleSelection = false
          self.selection = result
          host.present(picker, animated: true)
          return
        }
        guard ["prepareWrite", "write", "discardStage", "release"].contains(call.method) else {
          return result(FlutterMethodNotImplemented)
        }
        let args = call.arguments as? [String: String] ?? [String: String]()
        self.io.async {
          let answer: Any?
          do { answer = try self.perform(call.method, args) }
          catch Failure.unconfirmed { answer = Self.error("backup.unconfirmed") }
          catch { answer = Self.error() }
          DispatchQueue.main.async { result(answer) }
        }
      }
  }

  private static func error(_ code: String = "backup.folder") -> FlutterError {
    FlutterError(code: code, message: nil, details: nil)
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    let respond = selection
    selection = nil
    respond?(nil)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let respond = selection else { return }
    selection = nil
    guard urls.count == 1, let folder = urls.first, folder.isFileURL else { return respond(Self.error()) }
    io.async {
      let reply: Any
      do {
        guard folder.startAccessingSecurityScopedResource() else { throw Failure.unavailable }
        defer { folder.stopAccessingSecurityScopedResource() }
        guard try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        else { throw Failure.unavailable }
        let id = UUID().uuidString
        let data = try folder.bookmarkData(options: .minimalBookmark,
                                           includingResourceValuesForKeys: nil, relativeTo: nil)
        try data.write(to: self.bookmark(id), options: [.atomic, .completeFileProtection])
        reply = ["id": id, "label": folder.lastPathComponent]
      } catch { reply = Self.error() }
      DispatchQueue.main.async { respond(reply) }
    }
  }

  private func bookmark(_ id: String) throws -> URL {
    guard UUID(uuidString: id)?.uuidString == id else { throw Failure.unavailable }
    let support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                appropriateFor: nil, create: true)
    var grants = support.appendingPathComponent("folder-grants", isDirectory: true)
    try files.createDirectory(at: grants, withIntermediateDirectories: true)
    var flags = URLResourceValues()
    flags.isExcludedFromBackup = true
    try grants.setResourceValues(flags)
    return grants.appendingPathComponent(id)
  }

  private func resolve(_ id: String) throws -> URL {
    var stale = false
    let data = try Data(contentsOf: bookmark(id))
    let folder = try URL(resolvingBookmarkData: data, options: [.withoutUI],
                         relativeTo: nil, bookmarkDataIsStale: &stale)
    guard folder.isFileURL, !stale else { throw Failure.unavailable }
    return folder
  }

  private func staging() throws -> URL {
    let cache = try files.url(for: .cachesDirectory, in: .userDomainMask,
                              appropriateFor: nil, create: true).resolvingSymlinksInPath()
    let root = cache.appendingPathComponent("omnira-manual-backups", isDirectory: true)
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    let attributes = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    guard attributes.isDirectory == true, attributes.isSymbolicLink == false,
          root.resolvingSymlinksInPath().path == root.path else { throw Failure.unavailable }
    return root
  }

  private func perform(_ method: String, _ args: [String: String]) throws -> Any? {
    let id = args["id"] ?? ""
    if method == "release" {
      let url = try bookmark(id)
      if files.fileExists(atPath: url.path) { try files.removeItem(at: url) }
      return nil
    }
    if method == "prepareWrite" {
      let folder = try resolve(id)
      guard folder.startAccessingSecurityScopedResource() else { throw Failure.unavailable }
      defer { folder.stopAccessingSecurityScopedResource() }
      return try staging().path
    }
    guard let file = args["staging"], let name = args["name"],
          file.range(of: #"^\.omnira-[a-f0-9]{32}\.tmp\z"#, options: .regularExpression) != nil,
          name.range(of: #"^Omnira-[0-9T-]{15,32}\.nrb\z"#, options: .regularExpression) != nil
    else { throw Failure.unavailable }
    let source = try staging().appendingPathComponent(file)
    let info = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    guard info.isRegularFile == true, info.isSymbolicLink == false,
          source.resolvingSymlinksInPath().path == source.path else { throw Failure.unavailable }
    defer { try? files.removeItem(at: source) }
    if method == "discardStage" { return nil }
    let folder = try resolve(id)
    guard folder.startAccessingSecurityScopedResource() else { throw Failure.unavailable }
    defer { folder.stopAccessingSecurityScopedResource() }
    var coordinationError: NSError?
    var copied = false
    NSFileCoordinator().coordinate(writingItemAt: folder, options: .forMerging,
                                   error: &coordinationError) { grant in
      let target = grant.appendingPathComponent(name)
      let partial = grant.appendingPathComponent(".omnira-" + UUID().uuidString + ".tmp")
      do {
        try self.files.copyItem(at: source, to: partial)
        defer { try? self.files.removeItem(at: partial) }
        try self.files.moveItem(at: partial, to: target) // Refuses an existing backup.
        copied = true
      } catch { return }
    }
    guard copied else { throw Failure.unavailable }
    guard coordinationError == nil else { throw Failure.unconfirmed }
    return nil
  }
}
