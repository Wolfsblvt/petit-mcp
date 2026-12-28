import MCP

/// An operation's argument names, types and choices on one line, for a model whose context has no room for the whole schema.
enum ArgumentOutline {
    /// “*” marks a required argument. A repeated group of arguments is written out once.
    static func text(_ schema: Value) -> String {
        var written: [(schema: Value, name: String)] = []
        return describe(schema, named: "arguments", written: &written)
    }

    private static func describe(_ schema: Value, named name: String, written: inout [(schema: Value, name: String)]) -> String {
        guard case .object(let fields) = schema else { return "any" }
        if case .object(let properties)? = fields["properties"] {
            if let first = written.first(where: { $0.schema == schema }) { return "same as \(first.name)" }
            let required = Set(strings(fields["required"]))
            let names = properties.keys.filter(required.contains).sorted() + properties.keys.filter { !required.contains($0) }.sorted()
            var arguments: [String] = []
            for key in names {
                let detail = describe(properties[key] ?? .null, named: key, written: &written)
                arguments.append("\(key)\(required.contains(key) ? "*" : ""): \(detail)")
            }
            let text = "{" + arguments.joined(separator: ", ") + "}"
            if text.count > 80 { written.append((schema, name)) }
            return text
        }
        if case .array(let choices)? = fields["oneOf"] ?? fields["anyOf"] {
            var kinds: [String] = []
            for choice in choices { kinds.append(describe(choice, named: name, written: &written)) }
            return kinds.joined(separator: " or ")
        }
        if case .array(let options)? = fields["enum"] { return options.map(plain).joined(separator: "|") }
        switch fields["type"] {
        case .string("array")?:
            return "[" + describe(fields["items"] ?? .null, named: name, written: &written) + "]"
        case .string("object")?:
            guard let entry = fields["additionalProperties"], case .object = entry else { return "{}" }
            return "{name: " + describe(entry, named: name, written: &written) + "}"
        case .string("integer")?:
            let lowest = number(fields["minimum"]) ?? 0
            if let highest = number(fields["maximum"]) { return "integer \(lowest) to \(highest)" }
            return lowest > 0 ? "integer from \(lowest)" : "integer"
        case .string(let type)?:
            if case .string(let format)? = fields["format"] { return format }
            return type
        case .array(let types)?: return types.map(plain).joined(separator: "|")
        default: return "any"
        }
    }

    private static func strings(_ value: Value?) -> [String] {
        guard case .array(let entries)? = value else { return [] }
        return entries.compactMap { if case .string(let text) = $0 { return text } else { return nil } }
    }

    private static func number(_ value: Value?) -> Int? {
        if case .int(let number)? = value { return number }
        return nil
    }

    private static func plain(_ value: Value) -> String {
        switch value {
        case .string(let text): return text
        case .int(let number): return String(number)
        case .bool(let flag): return String(flag)
        case .null: return "null"
        default: return "any"
        }
    }
}
