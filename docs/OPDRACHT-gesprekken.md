# Opdracht: gesprekken en gesplitste inbox

Implementeer `Threader.normalizedSubject`, `Threader.threads` en `InboxClassifier.classify` in
`Sources/MailtijdKit/Smart/Threads.swift`. De doc-commentaren zijn de specificatie; de tests in
`Tests/MailtijdKitTests/ThreadsTests.swift` zijn de acceptatie.

Tips: voor union-find een `[String: String]`-ouderkaart op bericht-`id` en Message-ID's. Normaliseer
voorvoegsels met een lus (herhaald strippen) of één reguliere expressie met `^(\s*(re|fwd?|fw|antw|aw|wg|doorst)(\[\d+\])?\s*:\s*|\s*\[(external|extern)\]\s*)+`
(hoofdletterongevoelig).
