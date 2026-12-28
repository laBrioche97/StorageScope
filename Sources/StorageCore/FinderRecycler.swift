import CoreServices
import Foundation

/// Asks Finder to move one reviewed item to the Trash. Finder shows the system's own
/// administrator dialog when needed: StorageScope never sees the password.
enum FinderRecycler {
    struct Response: Sendable {
        var backend: String = "macOS"
        var url: URL? = nil
        var domain: String? = nil
        var code: Int? = nil
        var message: String? = nil
    }

    static func recycle(_ url: URL, validate: () throws -> Void) -> Response {
        autoreleasepool {
            let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder")
            let permission = AEDeterminePermissionToAutomateTarget(target.aeDesc, FinderRecycleProtocol.eventClass, FinderRecycleProtocol.eventID, true)
            guard permission == noErr else { return Response(backend: "Finder", domain: NSOSStatusErrorDomain, code: Int(permission), message: "Le Finder n’a pas été autorisé.") }
            do {
                try validate() // The authorization dialog may have stayed open.
                let event = FinderRecycleProtocol.deleteEvent(for: url)
                let reply = try event.sendEvent(options: FinderRecycleProtocol.sendOptions, timeout: 120)
                if let error = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber)), error.int32Value != 0 {
                    return Response(backend: "Finder", domain: NSOSStatusErrorDomain, code: Int(error.int32Value),
                        message: reply.paramDescriptor(forKeyword: AEKeyword(keyErrorString))?.stringValue)
                }
                let object = reply.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))
                var address = FinderRecycleProtocol.fileURL(object)
                if address == nil, let object = FinderRecycleProtocol.firstObject(object),
                   object.descriptorType == typeObjectSpecifier,
                   let query = FinderRecycleProtocol.urlPropertyEvent(for: object),
                   let answer = try? query.sendEvent(options: [.waitForReply, .neverInteract], timeout: 10) {
                    address = FinderRecycleProtocol.fileURL(answer.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)))
                }
                return Response(backend: "Finder", url: address,
                    message: address == nil ? "Le Finder n’a fourni aucune destination. Type de réponse : \(reply.descriptorType)." : nil)
            } catch {
                let error = error as NSError
                return Response(backend: "Finder", domain: error.domain, code: error.code, message: error.localizedDescription)
            }
        }
    }
}
