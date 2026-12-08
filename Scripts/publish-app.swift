import Foundation
import CoreServices
import Darwin

// Preserve the root app directory (and the Dock bookmark that points to it).
// Only publish a complete, signed Contents tree; never expose half-copied resources.
let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count == 2 else { fatalError("Usage: publish-app.swift STAGED.app DESTINATION.app") }
let staged = URL(fileURLWithPath: arguments[0]).standardizedFileURL
let destination = URL(fileURLWithPath: arguments[1]).standardizedFileURL
let manager = FileManager.default
let stagedContents = staged.appendingPathComponent("Contents")
let destinationContents = destination.appendingPathComponent("Contents")
guard staged != destination, manager.fileExists(atPath: stagedContents.path),
      staged.pathExtension == "app", destination.pathExtension == "app" else {
    fatalError("Invalid staged application")
}
if manager.fileExists(atPath: destinationContents.path) {
    // Both directories are on the same volume. The caller owns/removes the old
    // Contents tree after the swap; a failed swap leaves the installed app intact.
    guard renameatx_np(AT_FDCWD, stagedContents.path, AT_FDCWD, destinationContents.path, UInt32(RENAME_SWAP)) == 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
} else {
    guard !manager.fileExists(atPath: destination.path) else { fatalError("Destination is not a complete application") }
    try manager.moveItem(at: staged, to: destination)
}
try manager.setAttributes([.modificationDate: Date()], ofItemAtPath: destination.path)
let status = LSRegisterURL(destination as CFURL, true)
guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
print("Published complete app and refreshed Launch Services registration")
