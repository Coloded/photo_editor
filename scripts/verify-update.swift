import Foundation
import CryptoKit

enum VerificationError: Error, CustomStringConvertible {
    case invalid(String)
    var description: String { switch self { case .invalid(let message): return message } }
}

final class FeedParser: NSObject, XMLParserDelegate {
    var values: [String: String] = [:]
    var enclosure: [String: String] = [:]
    var current = ""
    var text = ""
    var itemCount = 0
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String]) {
        if elementName == "item" { itemCount += 1 }
        current = elementName
        text = ""
        if elementName == "enclosure" { enclosure = attributes }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == current { values[elementName] = text.trimmingCharacters(in: .whitespacesAndNewlines) }
        current = ""
        text = ""
    }
}

func verify() throws {
    let args = CommandLine.arguments
    guard (4...5).contains(args.count) else { throw VerificationError.invalid("Usage: verify-update appcast.xml archive.dmg Info.plist [vVERSION]") }
    let feed = try Data(contentsOf: URL(fileURLWithPath: args[1]))
    let archive = try Data(contentsOf: URL(fileURLWithPath: args[2]), options: .mappedIfSafe)
    let plistData = try Data(contentsOf: URL(fileURLWithPath: args[3]))
    guard let plist = try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
          let keyText = plist["SUPublicEDKey"] as? String, let keyData = Data(base64Encoded: keyText),
          let version = plist["CFBundleShortVersionString"] as? String,
          let build = plist["CFBundleVersion"] as? String else { throw VerificationError.invalid("Missing application metadata") }
    let key = try Curve25519.Signing.PublicKey(rawRepresentation: keyData)
    let marker = Data("<!-- sparkle-signatures:".utf8)
    guard let range = feed.range(of: marker, options: .backwards),
          let footer = String(data: feed[range.upperBound...], encoding: .utf8) else { throw VerificationError.invalid("Missing feed signature") }
    var signatureFields: [String: String] = [:]
    for line in footer.split(separator: "\n") {
        let pair = line.split(separator: ":", maxSplits: 1)
        if pair.count == 2 { signatureFields[String(pair[0]).trimmingCharacters(in: .whitespaces)] = String(pair[1]).trimmingCharacters(in: .whitespaces) }
    }
    let content = Data(feed[..<range.lowerBound])
    guard let signatureText = signatureFields["edSignature"], let signature = Data(base64Encoded: signatureText),
          signatureFields["length"].flatMap(Int.init) == content.count,
          key.isValidSignature(signature, for: content) else { throw VerificationError.invalid("Invalid feed signature or length") }
    let parser = XMLParser(data: content)
    parser.shouldResolveExternalEntities = false
    let delegate = FeedParser()
    parser.delegate = delegate
    guard parser.parse(), delegate.itemCount == 1,
          delegate.values["sparkle:shortVersionString"] == version,
          delegate.values["sparkle:version"] == build else { throw VerificationError.invalid("Feed version/build does not match the application") }
    if args.count == 5, args[4] != "v" + version { throw VerificationError.invalid("Release tag does not match application version") }
    guard let signatureText = delegate.enclosure["sparkle:edSignature"], let signature = Data(base64Encoded: signatureText),
          delegate.enclosure["length"].flatMap(Int.init) == archive.count,
          key.isValidSignature(signature, for: archive) else { throw VerificationError.invalid("Invalid archive signature or length") }
    guard delegate.enclosure["url"] == "https://github.com/Coloded/photo_editor/releases/latest/download/Photo_Editor-stable.dmg" else { throw VerificationError.invalid("Unexpected stable archive URL") }
    print("Verified feed and archive signatures; version \(version), build \(build)")
}

do { try verify() }
catch {
    FileHandle.standardError.write(Data("Update verification failed: \(error)\n".utf8))
    exit(1)
}
