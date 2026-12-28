import CoreGraphics
import CoreVideo

/// A coarse map of brightness and fine detail, cheap enough to build several times a second.
struct LumaGrid: Equatable, Sendable {
    let columns: Int
    let rows: Int
    /// Mean brightness per cell, 0...1.
    let luma: [Double]
    /// Mean brightness change between neighboring pixels per cell. High values mean busy texture.
    let detail: [Double]

    init(columns: Int, rows: Int, luma: [Double], detail: [Double]) {
        precondition(luma.count == columns * rows && detail.count == columns * rows)
        self.columns = columns
        self.rows = rows
        self.luma = luma
        self.detail = detail
    }

    init(columns: Int, rows: Int, uniform value: Double, detail: Double = 0) {
        self.init(
            columns: columns, rows: rows,
            luma: Array(repeating: value, count: columns * rows),
            detail: Array(repeating: detail, count: columns * rows)
        )
    }

    func cellCenter(_ column: Int, _ row: Int) -> CGPoint {
        CGPoint(x: (CGFloat(column) + 0.5) / CGFloat(columns), y: (CGFloat(row) + 0.5) / CGFloat(rows))
    }

    private func mean(_ values: [Double], where include: (CGPoint) -> Bool) -> Double? {
        var sum = 0.0
        var count = 0
        for row in 0..<rows {
            for column in 0..<columns where include(cellCenter(column, row)) {
                sum += values[row * columns + column]
                count += 1
            }
        }
        return count == 0 ? nil : sum / Double(count)
    }

    var meanLuma: Double { luma.reduce(0, +) / Double(max(luma.count, 1)) }

    func meanLuma(inside rect: CGRect) -> Double? { mean(luma) { rect.contains($0) } }
    func meanLuma(outside rect: CGRect) -> Double? { mean(luma) { !rect.contains($0) } }
    func meanDetail(inside rect: CGRect) -> Double? { mean(detail) { rect.contains($0) } }
    func meanDetail(outside rect: CGRect) -> Double? { mean(detail) { !rect.contains($0) } }

    /// Turns a grid measured in the sensor's frame into the photographer's upright frame.
    func upright(for orientation: FrameOrientation) -> LumaGrid {
        if orientation == .landscapeLeft { return self }
        let newColumns = orientation.isPortrait ? rows : columns
        let newRows = orientation.isPortrait ? columns : rows
        var newLuma = [Double](repeating: 0, count: luma.count)
        var newDetail = newLuma
        for row in 0..<newRows {
            for column in 0..<newColumns {
                let point = CGPoint(
                    x: (CGFloat(column) + 0.5) / CGFloat(newColumns),
                    y: (CGFloat(row) + 0.5) / CGFloat(newRows)
                )
                let native = orientation.nativePoint(fromUpright: point)
                let nativeColumn = min(max(Int(native.x * CGFloat(columns)), 0), columns - 1)
                let nativeRow = min(max(Int(native.y * CGFloat(rows)), 0), rows - 1)
                newLuma[row * newColumns + column] = luma[nativeRow * columns + nativeColumn]
                newDetail[row * newColumns + column] = detail[nativeRow * columns + nativeColumn]
            }
        }
        return LumaGrid(columns: newColumns, rows: newRows, luma: newLuma, detail: newDetail)
    }

    /// The most convincing straight horizontal boundary, such as sky meeting land.
    /// Returns nil when no row changes brightness consistently across the whole width.
    func horizon() -> Double? {
        guard rows >= 6 else { return nil }
        var best: (row: Int, strength: Double)?
        for row in 2...(rows - 2) {
            var signed = 0.0
            var absolute = 0.0
            for column in 0..<columns {
                let above = (luma[(row - 1) * columns + column] + luma[(row - 2) * columns + column]) / 2
                let below = (luma[row * columns + column] + luma[(row + 1) * columns + column]) / 2
                signed += below - above
                absolute += abs(below - above)
            }
            guard absolute > 0 else { continue }
            let consistency = abs(signed) / absolute
            let strength = abs(signed) / Double(columns) * consistency
            if consistency > 0.8, strength > 0.12, strength > (best?.strength ?? 0) {
                best = (row, strength)
            }
        }
        return best.map { Double($0.row) / Double(rows) }
    }
}

struct FrameLuma: Sendable {
    let grid: LumaGrid
    /// Share of sampled pixels that are blown out.
    let clipped: Double
    /// Share of sampled pixels that are pure black.
    let crushed: Double

    /// Reads the brightness plane of a bi-planar camera buffer. Returns nil for any other layout.
    static func measure(_ buffer: CVPixelBuffer, columns: Int = 32, rows: Int = 24) -> FrameLuma? {
        guard CVPixelBufferGetPlaneCount(buffer) >= 1 else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }

        let width = CVPixelBufferGetWidthOfPlane(buffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let cellWidth = width / columns
        let cellHeight = height / rows
        guard cellWidth >= 4, cellHeight >= 2 else { return nil }

        let pixels = base.assumingMemoryBound(to: UInt8.self)
        let stepX = max(1, cellWidth / 8)
        let stepY = max(1, cellHeight / 8)
        var luma = [Double](repeating: 0, count: columns * rows)
        var detail = luma
        var clipped = 0
        var crushed = 0
        var total = 0

        for row in 0..<rows {
            for column in 0..<columns {
                var sum = 0
                var change = 0
                var count = 0
                var y = row * cellHeight
                while y < (row + 1) * cellHeight {
                    let line = pixels + y * stride
                    var x = column * cellWidth
                    while x < (column + 1) * cellWidth - 2 {
                        let value = Int(line[x])
                        sum += value
                        change += abs(value - Int(line[x + 2]))
                        if value >= 250 { clipped += 1 }
                        if value <= 5 { crushed += 1 }
                        count += 1
                        x += stepX
                    }
                    y += stepY
                }
                let cells = Double(max(count, 1)) * 255
                luma[row * columns + column] = Double(sum) / cells
                detail[row * columns + column] = Double(change) / cells
                total += count
            }
        }
        let all = Double(max(total, 1))
        return FrameLuma(
            grid: LumaGrid(columns: columns, rows: rows, luma: luma, detail: detail),
            clipped: Double(clipped) / all,
            crushed: Double(crushed) / all
        )
    }
}
