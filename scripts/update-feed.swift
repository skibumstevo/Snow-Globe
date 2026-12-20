// Checks a list of updates (appcast.xml) that scripts/update-feed.sh had
// Sparkle's generate_appcast write, the way the app will read it, before it
// takes the place of the repository's.
//
//   update-feed-check FEED EARLIER-FEED IMAGE VERSION BUILD BUNDLE-ID PUBLIC-KEY URL
//
// EARLIER-FEED is the list as it was before ("" when there was none); IMAGE
// is the disk image the new item offers; VERSION, BUILD, BUNDLE-ID and
// PUBLIC-KEY are what the app inside it says (CFBundleShortVersionString,
// CFBundleVersion, CFBundleIdentifier, SUPublicEDKey); URL is the address the
// image is to be downloaded from.
//
// Each check prints one line, "ok: ..." or "FAULT: ...", and the program
// exits 1 if there was a fault. The signatures are checked here with
// CryptoKit against the public key from inside the image, independently of
// the key that signed: the app accepts an update only if both the list and
// the image are signed with the private half of the key it carries, so a list
// signed with any other key offers an update that nobody can install.

import CryptoKit
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 9 else {
    FileHandle.standardError.write(Data("usage: \(arguments[0]) FEED EARLIER-FEED IMAGE VERSION BUILD BUNDLE-ID PUBLIC-KEY URL\n".utf8))
    exit(2)
}
let (feedPath, earlierFeedPath, imagePath) = (arguments[1], arguments[2], arguments[3])
let (version, build, bundleID, publicKeyText, url) = (arguments[4], arguments[5], arguments[6], arguments[7], arguments[8])

var faults = 0
func ok(_ message: String) { print("ok: \(message)") }
func fault(_ message: String) { print("FAULT: \(message)"); faults += 1 }
func finish() -> Never {
    exit(faults == 0 ? 0 : 1)
}

// A signed list ends in a comment holding the signature of everything before
// it, and that content's length, as Sparkle writes it and reads it
// (SPUExtractAppcastContent): the comment is the last one that begins so.
struct SignedFeed {
    let content: Data
    let signature: Data?
    let signedLength: Int?

    init(_ data: Data) {
        let start = Data("<!-- sparkle-signatures:\n".utf8)
        guard let prefix = data.range(of: start, options: .backwards),
              let suffix = data.range(of: Data("-->".utf8), in: prefix.upperBound..<data.endIndex),
              let block = String(data: data[prefix.upperBound..<suffix.lowerBound], encoding: .utf8) else {
            content = data
            signature = nil
            signedLength = nil
            return
        }
        content = data[data.startIndex..<prefix.lowerBound]
        var signature: Data?
        var signedLength: Int?
        for line in block.split(separator: "\n") {
            if line.hasPrefix("edSignature:") {
                signature = Data(base64Encoded: line.dropFirst("edSignature:".count).trimmingCharacters(in: .whitespaces))
            } else if line.hasPrefix("length:") {
                signedLength = Int(line.dropFirst("length:".count).trimmingCharacters(in: .whitespaces))
            }
        }
        self.signature = signature
        self.signedLength = signedLength
    }
}

/// Each item of a list in canonical XML, which is the same for two items that
/// say the same thing. generate_appcast writes an item's empty enclosure as
/// "<enclosure ...></enclosure>" when it makes the item and as
/// "<enclosure .../>" each time it writes the item again, so the bytes of an
/// unchanged item can differ between two lists.
func canonicalItems(_ document: XMLDocument) -> [String] {
    ((try? document.nodes(forXPath: "/rss/channel/item")) ?? []).map { $0.canonicalXMLStringPreservingComments(true) }
}

guard let feedData = FileManager.default.contents(atPath: feedPath) else {
    fault("there is no list of updates at \(feedPath)")
    finish()
}
guard let image = FileManager.default.contents(atPath: imagePath) else {
    fault("there is no disk image at \(imagePath)")
    finish()
}
let feed = SignedFeed(feedData)

let publicKey: Curve25519.Signing.PublicKey?
if publicKeyText.isEmpty {
    fault("the app inside the image has no public key (SUPublicEDKey), so it could check no update it is offered")
    publicKey = nil
} else if let raw = Data(base64Encoded: publicKeyText), let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) {
    publicKey = key
} else {
    fault("the app's public key (SUPublicEDKey) is not an Ed25519 key in base64: \(publicKeyText)")
    publicKey = nil
}

// The list as the app reads it: what was signed, without the signature.
let document: XMLDocument
do {
    document = try XMLDocument(data: feed.content, options: [.nodeLoadExternalEntitiesNever])
} catch {
    fault("the list of updates cannot be read as XML: \(error.localizedDescription)")
    finish()
}
func strings(_ path: String, in node: XMLNode) -> [String] {
    ((try? node.nodes(forXPath: path)) ?? []).compactMap { $0.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
}

// The new item: the one for this build.
let items = (try? document.nodes(forXPath: "/rss/channel/item")) ?? []
let newItems = items.filter { strings("sparkle:version", in: $0) == [build] }
if newItems.count != 1 {
    fault("the list should hold one item for build \(build); it holds \(newItems.count)")
} else {
    let item = newItems[0]
    let shortVersion = strings("sparkle:shortVersionString", in: item)
    if shortVersion == [version] {
        ok("the new item offers version \(version), build \(build)")
    } else {
        fault("the new item for build \(build) names version \(shortVersion.joined(separator: ", ")), not \(version)")
    }
    let enclosures = (try? item.nodes(forXPath: "enclosure")) as? [XMLElement] ?? []
    if enclosures.count != 1 {
        fault("the new item should have one enclosure; it has \(enclosures.count)")
    } else {
        let enclosure = enclosures[0]
        let length = enclosure.attribute(forName: "length")?.stringValue ?? ""
        if length == String(image.count) {
            ok("the new item gives the image's length, \(image.count) bytes")
        } else {
            fault("the new item gives the length \(length.isEmpty ? "nothing" : length), the image has \(image.count) bytes")
        }
        let address = enclosure.attribute(forName: "url")?.stringValue ?? ""
        if address == url {
            ok("the new item is downloaded from \(url)")
        } else {
            fault("the new item is downloaded from \(address.isEmpty ? "nowhere" : address), not from \(url)")
        }
        let signatureText = enclosure.attribute(forName: "sparkle:edSignature")?.stringValue ?? ""
        if signatureText.isEmpty {
            fault("the new item carries no signature of the image (sparkle:edSignature), so the app would refuse the update")
        } else if let publicKey {
            if let signature = Data(base64Encoded: signatureText), publicKey.isValidSignature(signature, for: image) {
                ok("the new item's signature is this image's, under the public key inside the image's app")
            } else {
                fault("the new item's signature does not hold for this image under the public key inside the image's app, so the app would refuse the update")
            }
        }
    }
}

let bundleIDs = strings("/rss/channel/sparkle:bundleIdentifier", in: document)
if bundleIDs.contains(bundleID) {
    ok("the list names the app's bundle identifier, \(bundleID)")
} else {
    fault("the list does not name the app's bundle identifier \(bundleID) (sparkle:bundleIdentifier), so the app would reject it")
}

// The list's own signature.
if let signature = feed.signature {
    if feed.signedLength != feed.content.count {
        fault("the list's signature is for \(feed.signedLength.map(String.init) ?? "an unknown number of") bytes, the list has \(feed.content.count)")
    } else if let publicKey {
        if publicKey.isValidSignature(signature, for: feed.content) {
            ok("the list's own signature holds under the public key inside the image's app")
        } else {
            fault("the list's own signature does not hold under the public key inside the image's app, so the app would reject the list")
        }
    }
} else {
    fault("the list carries no signature of its own, so the app would reject it")
}

// The items that were there before, unchanged, and all of an earlier build.
if earlierFeedPath.isEmpty {
    ok("there was no list before, so no earlier item to keep")
} else if let earlierData = FileManager.default.contents(atPath: earlierFeedPath),
          let earlierDocument = try? XMLDocument(data: SignedFeed(earlierData).content, options: [.nodeLoadExternalEntitiesNever]) {
    // The app takes an update only if its build number is higher than its
    // own, so a release offered below the latest one reaches nobody who has
    // that one. Build numbers are compared as Sparkle does for plain numbers.
    let earlierBuilds = strings("/rss/channel/item/sparkle:version", in: earlierDocument)
    let notBelow = earlierBuilds.filter { $0.compare(build, options: .numeric) != .orderedAscending }
    if notBelow.isEmpty {
        ok("build \(build) is later than every build the list offered before")
    } else {
        fault("build \(build) is not later than every build the list offered before (it offered \(notBelow.joined(separator: ", "))); a release needs a higher build number")
    }
    let earlier = canonicalItems(earlierDocument)
    let now = Set(canonicalItems(document))
    let missing = earlier.filter { !now.contains($0) }
    if missing.isEmpty {
        ok("every earlier item is still there, unchanged (\(earlier.count) in all)")
    } else {
        fault("\(missing.count) of the \(earlier.count) earlier items are missing or changed")
    }
} else {
    fault("the earlier list at \(earlierFeedPath) cannot be read")
}

finish()
