import Foundation

/// Maakt van een voorbeeldtekst iets leesbaars voor in de lijst: zonder lijnen van streepjes,
/// kale links, onzichtbare tekens en "Verzonden vanaf mijn iPhone".
public enum PreviewText {
    private static let rules: [(NSRegularExpression, String)] = [
        // Onzichtbare opvulling uit nieuwsbrieven.
        (#"[\u00AD\u034F\u200B\u200C\u2060\uFEFF]+"#, ""),
        // [tekst](https://…) → tekst. De link kan zijn afgekapt.
        (#"\[([^\]\n]*)\]\(\s*https?://[^\s)]*\)?"#, "$1"),
        // <https://…>, (https://…) en kale links.
        (#"[<(\[]?\bhttps?://[^\s>)\]]*[>)\]]?"#, " "),
        // Lijnen van ====, ----, ____, ****.
        (#"([=\-_*#~•·])\1{2,}"#, " "),
        // *nadruk* en _nadruk_ zoals in Markdown.
        (#"(?<![\p{L}\p{N}])([*_]{1,2})(?=\S)([^*_\n]+?)(?<=\S)\1(?![\p{L}\p{N}])"#, "$2"),
        (#"(?i)\b(verzonden|verstuurd|sent) (vanuit|vanaf|met|from|via|using) (mijn |my )?(outlook( (voor|for) (ios|android|mac))?|iphone|ipad|android|samsung( \w+)?)\b\.?"#, " "),
        (#"(?i)\b(download|get) outlook (voor|for) (ios|android)\b\.?"#, " "),
        (#"\s+"#, " "),
        // "staat klaar <link>." laat een losse punt achter.
        (#" ([.,;])(?= |$)"#, "$1"),
    ].compactMap { pattern, template in
        (try? NSRegularExpression(pattern: pattern)).map { ($0, template) }
    }

    public static func clean(_ text: String) -> String {
        var s = text
        for (regex, template) in rules {
            s = regex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
