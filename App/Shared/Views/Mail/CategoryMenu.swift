import SwiftUI
import MailtijdKit

/// Menu om de categorie van de agent met de hand te corrigeren.
struct CategoryMenu: View {
    let store: MailStore
    let message: MessageSummary

    var body: some View {
        let current = AgentCategory.from(flags: message.flags)
        Menu {
            ForEach(AgentCategory.allCases, id: \.self) { cat in
                Button {
                    Task { await store.setCategory(message, to: cat) }
                } label: {
                    if cat == current { Label(cat.title, systemImage: "checkmark") } else { Text(cat.title) }
                }
            }
        } label: {
            Label(current.map { "Categorie: \($0.title)" } ?? "Categorie", systemImage: "tag")
        }
    }
}
