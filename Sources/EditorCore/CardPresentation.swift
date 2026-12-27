/// Which cards the main area shows, derived from the committed `MainAreaState`, and which moves
/// are still settling. It never decides a result: it compares layouts, gives each showing of an
/// entry its own identity, and tells a current move's completion from a stale one.
public struct CardPresentation: Equatable, Sendable {
    /// One showing of an entry as a pane or a popup. Closing and reopening an entry, or turning
    /// a pane into a popup, makes a new one, so an old gesture can't act on it.
    public struct ID: Hashable, Sendable { let value: Int }

    public enum Role: Equatable, Sendable {
        case pane(MainAreaLayout.PaneID)
        case popup
    }

    public struct Card: Equatable, Identifiable, Sendable {
        public let id: ID
        public var entry: String
        public var role: Role
        public var isPopup: Bool { role == .popup }
    }

    public struct Change: Equatable, Sendable {
        public var arrived: [Card] = []
        /// Still shown, but as a popup instead of a pane, the reverse, or in another pane.
        public var moved: [Card] = []
        public var left: [Card] = []
        public var isEmpty: Bool { arrived.isEmpty && moved.isEmpty && left.isEmpty }
    }

    public struct Move: Equatable, Sendable {
        public let id: Int
        /// The card as it was, for a move out of the main area; nil for one coming in.
        public let leaving: Card?
    }

    /// Panes in layout order, then popups, oldest first.
    public private(set) var cards: [Card] = []
    /// Moves that haven't settled, one at most per entry.
    public private(set) var moves: [String: Move] = [:]
    private var lastID = 0

    public init() {}

    public var topPopup: Card? { cards.last.flatMap { $0.isPopup ? $0 : nil } }

    /// Cards nothing covers: the top popup, or every pane when there is none.
    public var uncovered: [Card] { topPopup.map { [$0] } ?? cards }

    /// Closed cards whose move out hasn't settled. Their views stay, hidden, so reopening one
    /// gets the same editor back.
    public var leaving: [Card] { moves.values.compactMap(\.leaving).sorted { $0.id.value < $1.id.value } }

    public func card(_ id: ID) -> Card? { cards.first { $0.id == id } }
    public func card(showing entry: String) -> Card? { cards.last { $0.entry == entry } }

    private mutating func nextID() -> Int {
        lastID += 1
        return lastID
    }

    /// Follows `area`. An entry shown again stops leaving at once, whatever its old move does.
    public mutating func reconcile(with area: MainAreaState) -> Change {
        var change = Change()
        let shown: [(entry: String, role: Role)] = area.layout.leaves.map { ($0.entry, .pane($0.pane)) }
            + area.popups.map { ($0.entry, .popup) }
        var next: [Card] = []
        for (entry, role) in shown {
            if var card = card(showing: entry) {
                if card.role != role {
                    if card.isPopup != (role == .popup) { card = Card(id: ID(value: nextID()), entry: entry, role: role) }
                    card.role = role
                    change.moved.append(card)
                }
                next.append(card)
            } else {
                let card = Card(id: ID(value: nextID()), entry: entry, role: role)
                change.arrived.append(card)
                next.append(card)
            }
        }
        let entries = Set(shown.map(\.entry))
        change.left = cards.filter { !entries.contains($0.entry) }
        cards = next
        for card in change.arrived { moves[card.entry] = nil }
        for card in change.left { moves[card.entry] = nil }
        return change
    }

    /// Starts a move for `entry`, replacing its earlier one. Pass the card it had when leaving.
    public mutating func beginMove(of entry: String, leaving card: Card? = nil) -> Int {
        let id = nextID()
        moves[entry] = Move(id: id, leaving: card)
        return id
    }

    /// Ends a move. False for one that was replaced or cancelled: its completion must do nothing.
    public mutating func finishMove(_ id: Int) -> Bool {
        guard let entry = moves.first(where: { $0.value.id == id })?.key else { return false }
        moves[entry] = nil
        return true
    }

    public mutating func cancelMove(of entry: String) { moves[entry] = nil }
    public mutating func cancelMoves() { moves = [:] }

    /// An entry changed its ID (a renamed file, a terminal that started): its card stays.
    public mutating func rename(_ old: String, to new: String) {
        guard old != new else { return }
        moves[old] = nil
        for index in cards.indices where cards[index].entry == old { cards[index].entry = new }
    }
}
