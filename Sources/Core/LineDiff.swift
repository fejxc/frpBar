//
//  LineDiff.swift
//  逐行统一 diff（LCS），用于"写入前预览改动"。
//

import Foundation

struct DiffLine: Equatable {
    enum Kind { case context, added, removed }
    let kind: Kind
    let text: String
    /// 旧文件中的 1-based 行号；added 行为 nil。
    let oldNumber: Int?
    /// 新文件中的 1-based 行号；removed 行为 nil。
    let newNumber: Int?
}

struct DiffHunk: Equatable {
    let lines: [DiffLine]
    /// 旧文件中 hunk 首行的 1-based 行号（unified diff 约定）。
    let oldStart: Int
    let oldCount: Int
    /// 新文件中 hunk 首行的 1-based 行号。
    let newStart: Int
    let newCount: Int
}

enum LineDiff {
    /// 计算 old → new 的统一 diff hunks。
    ///
    /// - 参数:
    ///   - old: 旧文本按行拆分（末尾的空字符串视为普通行，不做特殊处理）。
    ///   - new: 新文本按行拆分。
    ///   - context: 每个变更区域前后保留的上下文行数；相邻或重叠的区域会合并成一个 hunk。
    /// - 返回: 按文件顺序排列的 hunks；两份输入完全相同时返回空数组。
    static func hunks(old: [String], new: [String], context: Int = 3) -> [DiffHunk] {
        let context = max(0, context)
        let script = editScript(old: old, new: new)

        // 1. 找出连续的"变更"区段（removed/added 相邻即属同一区段）。
        var regions: [Range<Int>] = []
        var index = 0
        while index < script.count {
            guard script[index].kind != .context else { index += 1; continue }
            let start = index
            while index < script.count, script[index].kind != .context { index += 1 }
            regions.append(start..<index)
        }
        if regions.isEmpty { return [] }

        // 2. 每个区段向两侧各扩展 context 行；扩展后首尾相接或重叠的区段合并。
        var merged: [Range<Int>] = []
        for region in regions {
            let lower = max(0, region.lowerBound - context)
            let upper = min(script.count, region.upperBound + context)
            if let last = merged.last, lower <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, upper)
            } else {
                merged.append(lower..<upper)
            }
        }

        // 3. 把 script 的下标区间转成 hunk。
        return merged.map { range in
            let lines = Array(script[range])
            let oldNumbers = lines.compactMap(\.oldNumber)
            let newNumbers = lines.compactMap(\.newNumber)
            return DiffHunk(
                lines: lines,
                oldStart: oldNumbers.first ?? 0,
                oldCount: oldNumbers.count,
                newStart: newNumbers.first ?? 0,
                newCount: newNumbers.count
            )
        }
    }

    /// LCS 编辑脚本：按文件顺序给出每一行是 removed / added / context。
    /// 变更区域内 removed 行在前、added 行在后。
    private static func editScript(old: [String], new: [String]) -> [DiffLine] {
        let oldCount = old.count
        let newCount = new.count
        if oldCount == 0 && newCount == 0 { return [] }
        if oldCount == 0 {
            return new.enumerated().map { DiffLine(kind: .added, text: $0.element, oldNumber: nil, newNumber: $0.offset + 1) }
        }
        if newCount == 0 {
            return old.enumerated().map { DiffLine(kind: .removed, text: $0.element, oldNumber: $0.offset + 1, newNumber: nil) }
        }

        // table[j] = old[i...].count 与 new[j...].count 的 LCS 长度；用 Int32 行数组存储，行数按 (oldCount + 1) 滚动。
        let width = newCount + 1
        var table = [Int32](repeating: 0, count: (oldCount + 1) * width)
        var i = oldCount - 1
        while i >= 0 {
            let row = i * width
            let nextRow = row + width
            var j = newCount - 1
            while j >= 0 {
                if old[i] == new[j] {
                    table[row + j] = table[nextRow + j + 1] + 1
                } else {
                    table[row + j] = max(table[nextRow + j], table[row + j + 1])
                }
                j -= 1
            }
            i -= 1
        }

        // 回溯：优先匹配，其次删除（旧），最后插入（新）。
        var script: [DiffLine] = []
        script.reserveCapacity(oldCount + newCount)
        var oldIndex = 0
        var newIndex = 0
        var pendingRemoved: [String] = []
        var pendingRemovedStart = 0
        func flushRemoved() {
            for (offset, text) in pendingRemoved.enumerated() {
                script.append(DiffLine(kind: .removed, text: text, oldNumber: pendingRemovedStart + offset, newNumber: nil))
            }
            pendingRemoved.removeAll(keepingCapacity: true)
        }
        while oldIndex < oldCount && newIndex < newCount {
            if old[oldIndex] == new[newIndex] {
                flushRemoved()
                script.append(DiffLine(kind: .context, text: old[oldIndex], oldNumber: oldIndex + 1, newNumber: newIndex + 1))
                oldIndex += 1
                newIndex += 1
            } else if table[(oldIndex + 1) * width + newIndex] >= table[oldIndex * width + newIndex + 1] {
                // 删除：先暂存，等这一轮连续的删除结束后、遇到插入或匹配时统一输出，保证 removed 在 added 之前。
                if pendingRemoved.isEmpty { pendingRemovedStart = oldIndex + 1 }
                pendingRemoved.append(old[oldIndex])
                oldIndex += 1
            } else {
                flushRemoved()
                script.append(DiffLine(kind: .added, text: new[newIndex], oldNumber: nil, newNumber: newIndex + 1))
                newIndex += 1
            }
        }
        flushRemoved()
        while oldIndex < oldCount {
            script.append(DiffLine(kind: .removed, text: old[oldIndex], oldNumber: oldIndex + 1, newNumber: nil))
            oldIndex += 1
        }
        while newIndex < newCount {
            script.append(DiffLine(kind: .added, text: new[newIndex], oldNumber: nil, newNumber: newIndex + 1))
            newIndex += 1
        }
        return script
    }
}
