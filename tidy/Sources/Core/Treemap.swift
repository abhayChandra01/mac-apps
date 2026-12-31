import CoreGraphics
import Foundation

/// Squarified treemap: areas match sizes and tiles stay close to square.
enum Treemap {
    static func layout(_ values: [Double], in rect: CGRect) -> [CGRect] {
        var out = [CGRect](repeating: .zero, count: values.count)
        let total = values.reduce(0, +)
        guard total > 0, rect.width > 0, rect.height > 0 else { return out }
        let scale = Double(rect.width * rect.height) / total
        let order = values.indices.filter { values[$0] > 0 }.sorted { values[$0] > values[$1] }
        var free = rect, i = 0
        while i < order.count {
            let side = Double(min(free.width, free.height))
            guard side > 0 else { break }
            var sum = 0.0, end = i, worst = Double.infinity
            while end < order.count {
                let next = sum + values[order[end]] * scale
                let biggest = values[order[i]] * scale, smallest = values[order[end]] * scale
                let ratio = max(side * side * biggest / (next * next), next * next / (side * side * smallest))
                if ratio > worst { break }
                worst = ratio; sum = next; end += 1
            }
            let thick = CGFloat(sum / side)
            var at: CGFloat = 0
            for k in i..<end {
                let len = CGFloat(values[order[k]] * scale / sum * side)
                out[order[k]] = free.width >= free.height
                    ? CGRect(x: free.minX, y: free.minY + at, width: thick, height: len)
                    : CGRect(x: free.minX + at, y: free.minY, width: len, height: thick)
                at += len
            }
            if free.width >= free.height {
                free = CGRect(x: free.minX + thick, y: free.minY, width: max(0, free.width - thick), height: free.height)
            } else {
                free = CGRect(x: free.minX, y: free.minY + thick, width: free.width, height: max(0, free.height - thick))
            }
            i = end
        }
        return out
    }
}
