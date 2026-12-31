import Foundation

/// The arrow keys in the picture grid: each day starts on a new row.
public enum GridMove: Sendable {
    case left, right, up, down

    public func from(_ current: URL?, in days: [PictureDay], columns: Int) -> URL? {
        let columns = max(columns, 1)
        let rows = days.flatMap { day in
            stride(from: 0, to: day.pictures.count, by: columns).map { day.pictures[$0..<min($0 + columns, day.pictures.count)].map(\.url) }
        }
        guard let current, let row = rows.firstIndex(where: { $0.contains(current) }), let column = rows[row].firstIndex(of: current) else { return rows.first?.first }
        switch self {
        case .left: return column > 0 ? rows[row][column - 1] : row > 0 ? rows[row - 1].last : current
        case .right: return column + 1 < rows[row].count ? rows[row][column + 1] : row + 1 < rows.count ? rows[row + 1].first : current
        case .up: return row > 0 ? rows[row - 1][min(column, rows[row - 1].count - 1)] : current
        case .down: return row + 1 < rows.count ? rows[row + 1][min(column, rows[row + 1].count - 1)] : current
        }
    }
}
