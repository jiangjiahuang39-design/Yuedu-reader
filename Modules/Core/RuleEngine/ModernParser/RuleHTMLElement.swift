import Foundation
import SwiftSoup

/// A jsoup element a rule step selected, carried to the next step as the element itself.
///
/// Legado's `AnalyzeByJSoup(doc)` uses an `Element` it is handed as it is, and parses
/// anything else — a page string, or an `Elements` list's joined outer HTML. Every fork
/// agrees (legado-E/MD3 `AnalyzeByJSoup.parse`, upstream `AnalyzeByJSoup`). The rule
/// engine used to hand each list item to the next rule as its outer HTML, and every field
/// rule re-parsed that string as a page:
///
/// - The HTML parser drops a `<tr>`/`<td>` outside a table, so a search list of table rows
///   came back with no cells and every book was discarded (全本小說網 `www.qbxs.net`:
///   100 rows, 6 `td` each, 0 after the round trip — YCK1330 report, 2026-11-05).
/// - `children`, an index step or an attribute read ran against the synthetic
///   `<html><body>` wrapper instead of the element.
/// - Source JS received a string where Legado hands it the Element, so `result.attr(…)`,
///   `result.select(…)` and `list[i].text()` threw.
///
/// # Ownership
///
/// SwiftSoup mutates nodes while it reads them (see `JsoupDocumentCache`), so a tree
/// belongs to the thread that parsed it. A `RuleHTMLElement` is only read by the rule
/// engine call that produced it. A script reads the context's copy of the element's whole
/// tree (`LegadoScriptTrees`), and an element a script hands back is copied out
/// (`detachedCopy()`), so no tree is ever reachable from two owners.
final class RuleHTMLElement: CustomStringConvertible {
    let element: Element
    /// SwiftSoup's parent links are weak: holding the root keeps the element's ancestors —
    /// and with them `parent()` and the document's output settings — alive.
    private let root: Node

    init(_ element: Element) {
        self.element = element
        var top: Node = element
        while let parent = top.parent() { top = parent }
        self.root = top
    }

    private init(_ element: Element, retaining root: Node) {
        self.element = element
        self.root = root
    }

    // Only for selector results from a single search tree. Keep the full tree alive.
    static func wrapSelection(_ elements: [Element], from searchRoot: Element) -> [RuleHTMLElement] {
        guard !elements.isEmpty else { return [] }
        var top: Node = searchRoot
        while let parent = top.parent() { top = parent }
        return elements.map { RuleHTMLElement($0, retaining: top) }
    }
    /// The element's outer HTML — its string form in Legado (`Element.toString()`), and
    /// what every non-jsoup reader (XPath, JSONPath, regex) receives.
    var outerHTML: String {
        do {
            return try element.outerHtml()
        } catch {
            AppLogger.parse("RuleHTMLElement outerHtml failed", context: ["error": "\(error)"])
            return ""
        }
    }

    var description: String { outerHTML }

    /// A deep copy in a tree of its own, under a document of its own: nothing it holds is
    /// reachable from the original's owner. The copy keeps the element's own structure —
    /// it is not re-parsed — so a `<td>` stays a `<td>`.
    func detachedCopy() -> RuleHTMLElement {
        RuleHTMLElement(Self.detachedElement(element))
    }

    /// `element` copied under a fresh document.
    static func detachedElement(_ element: Element) -> Element {
        // Default output settings, like every document the rule engine parses; sharing the
        // source document's settings object would share mutable state across owners.
        let document = Document(element.getBaseUri())
        guard let clone = element.copy() as? Element else { return document }
        do {
            try document.appendChild(clone)
        } catch {
            AppLogger.parse("RuleHTMLElement detach failed", context: ["error": "\(error)"])
        }
        return clone
    }
}

// MARK: - Fast DOM Extraction

/// One navigation step in `SimpleDOMField`, executed directly on `SwiftSoup.Element`
/// without re-parsing outer HTML or entering the full `ModernRuleEngine` pipeline.
enum FastDOMStep: Equatable {
    case tag(String, index: Int?)
    case className(String, index: Int?)
    case id(String)
    case css(String)
}

extension RuleHTMLElement {
    /// Walk `steps` directly on the underlying `SwiftSoup.Element` and read `attr`
    /// (`text`, `ownText`, `textNodes`, or an HTML attribute such as `href`, `title`, `value`).
    func evaluateFastDOM(steps: [FastDOMStep], attr: String) -> String {
        if steps.isEmpty, let value = Self.singleValue(element, attr) { return value }
        return Self.readFastDOM(selectFastDOM(steps), attr: attr)
    }

    func evaluateFastDOMPair(steps: [FastDOMStep], first: String, second: String) -> (String, String) {
        let nodes = selectFastDOM(steps)
        return (Self.readFastDOM(nodes, attr: first), Self.readFastDOM(nodes, attr: second))
    }

    private func selectFastDOM(_ steps: [FastDOMStep]) -> [Element] {
        var current: [Element] = [element]
        do {
            for step in steps {
                var next: [Element] = []
                next.reserveCapacity(current.count)
                for node in current {
                    switch step {
                    case .tag(let name, let index):
                        let matched = try node.getElementsByTag(name).array()
                        if let index {
                            if index >= 0 && index < matched.count {
                                next.append(matched[index])
                            }
                        } else {
                            next.append(contentsOf: matched)
                        }
                    case .className(let name, let index):
                        let matched = try node.getElementsByClass(name).array()
                        if let index {
                            if index >= 0 && index < matched.count {
                                next.append(matched[index])
                            }
                        } else {
                            next.append(contentsOf: matched)
                        }
                    case .id(let identifier):
                        if let found = try node.getElementById(identifier) {
                            next.append(found)
                        }
                    case .css(let selector):
                        let matched = try node.select(selector).array()
                        next.append(contentsOf: matched)
                    }
                }
                if next.isEmpty { return [] }
                current = next
            }

            return current
        } catch {
            return []
        }
    }

    // Singleton reads need neither map/filter/join nor an intermediate array.
    private static func singleValue(_ node: Element, _ attr: String) -> String? {
        switch attr {
        case "text": return (try? node.text()) ?? ""
        case "ownText": return node.ownText()
        case "textNodes": return nil
        default: return (try? node.attr(attr)) ?? ""
        }
    }

    private static func readFastDOM(_ current: [Element], attr: String) -> String {
        if current.count == 1, let value = singleValue(current[0], attr) { return value }
        do {
            switch attr {
            case "text":
                return try current.map { try $0.text() }
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n")
            case "ownText":
                return try current.map { $0.ownText() }
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n")
            case "textNodes":
                var parts: [String] = []
                for node in current {
                    for textNode in node.textNodes() {
                        let trimmed = textNode.text().trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { parts.append(trimmed) }
                    }
                }
                return parts.joined(separator: "\n")
            default:
                for node in current {
                    let value = try node.attr(attr)
                    if !value.isEmpty { return value }
                }
                return ""
            }
        } catch {
            return ""
        }
    }
}
