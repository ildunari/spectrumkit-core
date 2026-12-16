import Foundation

/// The few parts of an SPE 3.0 XML footer the reader needs, found by scanning the
/// text rather than with an XML parser: `XMLParser` lives in FoundationXML on Linux
/// and needs libxml2, and the footer's layout is fixed by Princeton's SPE 3.0
/// specification. Element names are matched with or without a namespace prefix.
struct SPEXMLFooter {
    let text: String

    /// One element's attributes and, for a non-empty element, its text.
    struct Element {
        var attributes: [String: String]
        var content: String?
    }

    /// Every `<name ...>` element, in document order. `name` is matched against the
    /// element's local name, so `<spe:DataBlock>` matches "DataBlock" as `<DataBlock>`
    /// does (a prefix is only an alias for the namespace).
    func elements(named name: String) -> [Element] {
        var found: [Element] = []
        var searchStart = text.startIndex
        while let open = text.range(of: "<", range: searchStart..<text.endIndex) {
            searchStart = open.upperBound
            let nameEnd = text[open.upperBound...].firstIndex {
                $0 == " " || $0 == ">" || $0 == "/" || $0 == "\n" || $0 == "\r" || $0 == "\t"
            } ?? text.endIndex
            let qualified = text[open.upperBound..<nameEnd]
            let local = qualified.split(separator: ":", omittingEmptySubsequences: false).last ?? ""
            // The local name must match exactly (`DataBlock` must not match `DataBlocks`).
            guard !qualified.isEmpty, local == name, nameEnd < text.endIndex else { continue }
            guard let close = text.range(of: ">", range: nameEnd..<text.endIndex) else { break }
            let tagBody = text[nameEnd..<close.lowerBound]
            let selfClosing = tagBody.hasSuffix("/")
            var element = Element(attributes: Self.attributes(in: tagBody), content: nil)
            if !selfClosing, let end = text.range(of: "</\(qualified)>", range: close.upperBound..<text.endIndex) {
                element.content = String(text[close.upperBound..<end.lowerBound])
            }
            found.append(element)
            searchStart = close.upperBound
        }
        return found
    }

    func first(_ name: String) -> Element? {
        elements(named: name).first
    }

    /// The text of the first `<name>` element, with XML entities decoded and trimmed.
    func value(_ name: String) -> String? {
        guard let content = first(name)?.content else { return nil }
        let value = Self.decodeEntities(content).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    /// The text of the first `<name>` element inside the first `<parent>` element.
    func value(_ name: String, in parent: String) -> String? {
        guard let content = first(parent)?.content else { return nil }
        return SPEXMLFooter(text: content).value(name)
    }

    static func attributes(in tag: Substring) -> [String: String] {
        var result: [String: String] = [:]
        var rest = tag[...]
        while let equals = rest.firstIndex(of: "=") {
            let key = rest[..<equals].split(whereSeparator: { $0.isWhitespace }).last.map(String.init) ?? ""
            let afterEquals = rest[rest.index(after: equals)...].drop(while: { $0.isWhitespace })
            guard let quote = afterEquals.first, quote == "\"" || quote == "'" else { break }
            let valueStart = afterEquals.index(after: afterEquals.startIndex)
            guard let valueEnd = afterEquals[valueStart...].firstIndex(of: quote) else { break }
            if !key.isEmpty { result[key] = decodeEntities(String(afterEquals[valueStart..<valueEnd])) }
            rest = afterEquals[afterEquals.index(after: valueEnd)...]
        }
        return result
    }

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return text.replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
