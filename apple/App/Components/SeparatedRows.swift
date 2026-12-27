import SwiftUI

/// Rows with a line between them. It holds the values themselves, not positions:
/// a row that SwiftUI updates while the list shrinks must never look up an index that is gone.
struct SeparatedRows<Item: Identifiable, Row: View>: View {
    private let items: [Item]
    private let row: (Item) -> Row

    init(_ items: [Item], @ViewBuilder row: @escaping (Item) -> Row) {
        self.items = items
        self.row = row
    }

    var body: some View {
        ForEach(items) { item in
            if item.id != items.first?.id {
                CardSeparator()
            }
            row(item)
        }
    }
}
