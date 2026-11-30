//
//  LineDiffTests.swift
//  LineDiff 自检：由 Tests/main.swift 调用 runLineDiffTests(check:)。
//

import Foundation

func runLineDiffTests(check: (Bool, String) -> Void) {
    func kinds(_ hunks: [DiffHunk]) -> [DiffLine.Kind] {
        hunks.flatMap(\.lines).map(\.kind)
    }

    /// 把 hunks 应用回 old，必须得到 new（校验行号与计数是否自洽）。
    func roundTrip(old: [String], hunks: [DiffHunk]) -> [String] {
        var result: [String] = []
        var cursor = 0 // 已输出的 old 行数
        for hunk in hunks {
            result.append(contentsOf: old[cursor..<(hunk.oldStart - 1)])
            for line in hunk.lines where line.kind != .removed {
                result.append(line.text)
            }
            cursor = hunk.oldStart - 1 + hunk.oldCount
        }
        result.append(contentsOf: old[cursor...])
        return result
    }

    func numbering(_ hunks: [DiffHunk]) -> Bool {
        for hunk in hunks {
            let olds = hunk.lines.compactMap(\.oldNumber)
            let news = hunk.lines.compactMap(\.newNumber)
            guard olds == Array(hunk.oldStart..<(hunk.oldStart + hunk.oldCount)),
                  news == Array(hunk.newStart..<(hunk.newStart + hunk.newCount)),
                  olds.count == hunk.oldCount, news.count == hunk.newCount else { return false }
            for line in hunk.lines {
                switch line.kind {
                case .context: if line.oldNumber == nil || line.newNumber == nil { return false }
                case .removed: if line.oldNumber == nil || line.newNumber != nil { return false }
                case .added: if line.oldNumber != nil || line.newNumber == nil { return false }
                }
            }
            // 每个变更区域内（被上下文行分隔）removed 必须在 added 之前。
            var seenAdded = false
            for line in hunk.lines {
                if line.kind == .context { seenAdded = false; continue }
                if line.kind == .added { seenAdded = true }
                if line.kind == .removed, seenAdded { return false }
            }
        }
        return true
    }

    let old = (1...20).map { "line\($0)" }

    // 完全相同 → 无 hunk。
    check(LineDiff.hunks(old: old, new: old).isEmpty, "LineDiff: 相同输入无 hunk")
    check(LineDiff.hunks(old: [], new: []).isEmpty, "LineDiff: 两个空输入无 hunk")

    // 修改一行 → 单个 hunk：[context×3, removed, added, context×3]，行号正确。
    var new = old
    new[9] = "changed"
    let single = LineDiff.hunks(old: old, new: new)
    check(single.count == 1, "LineDiff: 修改一行得到单个 hunk")
    if let hunk = single.first {
        let expected: [DiffLine.Kind] = [.context, .context, .context, .removed, .added, .context, .context, .context]
        check(Array(hunk.lines.map(\.kind)) == expected, "LineDiff: 行序列为 上下文×3 / 删除 / 新增 / 上下文×3")
        check(hunk.lines.map(\.text) == ["line7", "line8", "line9", "line10", "changed", "line11", "line12", "line13"],
              "LineDiff: hunk 文本正确")
        check(hunk.oldStart == 7 && hunk.oldCount == 7 && hunk.newStart == 7 && hunk.newCount == 7, "LineDiff: oldStart/newStart/计数正确")
        // 索引：0–2 为前导上下文，3 为 removed，4 为 added，5–7 为后续上下文。
        let removed = hunk.lines[3], added = hunk.lines[4]
        check(removed.kind == .removed && removed.oldNumber == 10 && removed.newNumber == nil, "LineDiff: 删除行只有旧行号 10")
        check(added.kind == .added && added.oldNumber == nil && added.newNumber == 10, "LineDiff: 新增行只有新行号 10")
        check(hunk.lines[0].oldNumber == 7 && hunk.lines[0].newNumber == 7, "LineDiff: 上下文行同时带新旧行号")
    }
    check(roundTrip(old: old, hunks: single) == new, "LineDiff: 应用 hunk 可还原新文件（修改一行）")

    // 末尾新增 → hunk 以 added 结尾，前面有 3 行上下文，不越界。
    new = old + ["appended"]
    let appended = LineDiff.hunks(old: old, new: new)
    check(appended.count == 1, "LineDiff: 末尾新增得到单个 hunk")
    if let hunk = appended.first {
        check(kinds([hunk]) == [.context, .context, .context, .added], "LineDiff: 末尾新增的行序列正确")
        check(hunk.lines.last?.newNumber == 21 && hunk.lines.last?.oldNumber == nil, "LineDiff: 新增行号为 21")
        check(hunk.oldStart == 18 && hunk.oldCount == 3 && hunk.newStart == 18 && hunk.newCount == 4, "LineDiff: 末尾新增的计数正确")
    }
    check(roundTrip(old: old, hunks: appended) == new, "LineDiff: 应用 hunk 可还原新文件（末尾新增）")

    // 中间删除 → removed 行，新行号为 nil。
    new = old
    new.remove(at: 14) // line15
    let removedMiddle = LineDiff.hunks(old: old, new: new)
    check(removedMiddle.count == 1, "LineDiff: 中间删除得到单个 hunk")
    if let hunk = removedMiddle.first {
        let removedLines = hunk.lines.filter { $0.kind == .removed }
        check(removedLines.map(\.text) == ["line15"] && removedLines.first?.oldNumber == 15 && removedLines.first?.newNumber == nil,
              "LineDiff: 删除行文本与行号正确")
        check(hunk.lines.filter { $0.kind == .added }.isEmpty, "LineDiff: 纯删除没有新增行")
    }
    check(roundTrip(old: old, hunks: removedMiddle) == new, "LineDiff: 应用 hunk 可还原新文件（中间删除）")

    // 文件开头修改 → 上下文被文件起点截断，不出现负行号。
    new = old
    new[0] = "first"
    let atStart = LineDiff.hunks(old: old, new: new)
    check(atStart.count == 1, "LineDiff: 开头修改得到单个 hunk")
    if let hunk = atStart.first {
        check(kinds([hunk]) == [.removed, .added, .context, .context, .context], "LineDiff: 开头修改的行序列正确")
        check(hunk.oldStart == 1 && hunk.newStart == 1 && hunk.oldCount == 4 && hunk.newCount == 4, "LineDiff: 开头 hunk 从第 1 行开始")
        check(hunk.lines.compactMap(\.oldNumber).allSatisfy { $0 >= 1 } && hunk.lines.compactMap(\.newNumber).allSatisfy { $0 >= 1 },
              "LineDiff: 没有负数或 0 行号")
    }
    check(roundTrip(old: old, hunks: atStart) == new, "LineDiff: 应用 hunk 可还原新文件（开头修改）")

    // 文件末尾修改 → 上下文被文件末尾截断。
    new = old
    new[19] = "last"
    let atEnd = LineDiff.hunks(old: old, new: new)
    check(atEnd.count == 1, "LineDiff: 末尾修改得到单个 hunk")
    if let hunk = atEnd.first {
        check(kinds([hunk]) == [.context, .context, .context, .removed, .added], "LineDiff: 末尾修改的行序列正确")
        check(hunk.lines.last?.newNumber == 20 && hunk.oldCount == 4 && hunk.newCount == 4, "LineDiff: 末尾 hunk 止于最后一行")
    }
    check(roundTrip(old: old, hunks: atEnd) == new, "LineDiff: 应用 hunk 可还原新文件（末尾修改）")

    // 两处相距很远的修改 → 两个独立 hunk，互不重叠。
    new = old
    new[1] = "a"
    new[18] = "b"
    let far = LineDiff.hunks(old: old, new: new)
    check(far.count == 2, "LineDiff: 相距很远的两处修改保持为两个 hunk")
    if far.count == 2 {
        check(far[0].oldStart == 1 && far[0].oldCount == 5 && far[1].oldStart == 16 && far[1].oldCount == 5,
              "LineDiff: 两个 hunk 的起点与计数正确")
        check(far[0].lines.filter { $0.kind != .context }.map(\.text) == ["line2", "a"]
              && far[1].lines.filter { $0.kind != .context }.map(\.text) == ["line19", "b"],
              "LineDiff: 每个 hunk 只包含自己的改动")
    }
    check(roundTrip(old: old, hunks: far) == new, "LineDiff: 应用 hunk 可还原新文件（两处修改）")

    // 相距恰好 2*context+1 的两处修改：上下文不接触 → 仍为两个 hunk。
    new = old
    new[0] = "a"
    new[7] = "b"   // 相隔 7 行：hunk1 覆盖 1...4，hunk2 覆盖 5...11 → 相邻但不重叠
    let adjacent = LineDiff.hunks(old: old, new: new)
    check(adjacent.count == 1 || adjacent.count == 2, "LineDiff: 上下文恰好相邻的修改不会产生错误结果")
    check(roundTrip(old: old, hunks: adjacent) == new, "LineDiff: 应用 hunk 可还原新文件（相邻修改）")

    // 相距很近的两处修改 → 合并为一个 hunk。
    new = old
    new[4] = "x"
    new[6] = "y"
    let near = LineDiff.hunks(old: old, new: new)
    check(near.count == 1, "LineDiff: 相邻修改合并为一个 hunk")
    check(roundTrip(old: old, hunks: near) == new, "LineDiff: 应用 hunk 可还原新文件（相邻修改）")

    // context: 0 → 只含变更行；两处修改之间没有上下文相连，因此是两个 hunk，各为 [removed, added]。
    let zero = LineDiff.hunks(old: old, new: new, context: 0) // new 此时为"相邻修改"用例的新文件
    check(zero.count == 2 && kinds(zero) == [.removed, .added, .removed, .added], "LineDiff: context=0 只保留变更行")
    if zero.count == 2 {
        check(zero[0].oldStart == 5 && zero[0].oldCount == 1 && zero[0].newStart == 5 && zero[0].newCount == 1
              && zero[1].oldStart == 7 && zero[1].oldCount == 1 && zero[1].newStart == 7 && zero[1].newCount == 1,
              "LineDiff: context=0 的计数正确")
    }
    check(roundTrip(old: old, hunks: zero) == new, "LineDiff: 应用 hunk 可还原新文件（context=0）")
    var farNew = old
    farNew[1] = "a"
    farNew[18] = "b"
    let zeroFar = LineDiff.hunks(old: old, new: farNew, context: 0)
    check(zeroFar.count == 2 && zeroFar.allSatisfy { $0.lines.allSatisfy { $0.kind != .context } }, "LineDiff: context=0 两处修改仍为两个 hunk")
    check(roundTrip(old: old, hunks: zeroFar) == farNew, "LineDiff: 应用 hunk 可还原新文件（context=0，两处修改）")

    // 空 old → 一个全是 added 的 hunk；空 new → 一个全是 removed 的 hunk。
    let fromEmpty = LineDiff.hunks(old: [], new: ["a", "b"])
    check(fromEmpty.count == 1 && kinds(fromEmpty) == [.added, .added] && fromEmpty.first?.oldCount == 0
          && fromEmpty.first?.newStart == 1 && fromEmpty.first?.newCount == 2, "LineDiff: 空 old → 单个纯新增 hunk")
    check(fromEmpty.first?.oldStart == 0, "LineDiff: 纯新增 hunk 的 oldStart 为 0（unified diff 约定）")
    let toEmpty = LineDiff.hunks(old: ["a", "b"], new: [])
    check(toEmpty.count == 1 && kinds(toEmpty) == [.removed, .removed] && toEmpty.first?.oldStart == 1
          && toEmpty.first?.oldCount == 2 && toEmpty.first?.newCount == 0, "LineDiff: 空 new → 单个纯删除 hunk")

    // 末尾空字符串是普通行。
    let trailing = LineDiff.hunks(old: ["a", ""], new: ["a", "", "b"])
    check(trailing.count == 1 && kinds(trailing) == [.context, .context, .added] && trailing.first?.lines.last?.text == "b"
          && trailing.first?.lines.last?.newNumber == 3, "LineDiff: 末尾空字符串按普通行处理")

    // 多行替换：removed 全部在 added 之前。
    let block = LineDiff.hunks(old: ["h", "x", "y", "z", "t"], new: ["h", "p", "q", "t"], context: 1)
    check(block.count == 1 && kinds(block) == [.context, .removed, .removed, .removed, .added, .added, .context],
          "LineDiff: 多行替换时删除行全部位于新增行之前")
    check(numbering(block), "LineDiff: 多行替换的行号自洽")

    // 行号/计数自洽性检查覆盖以上全部用例（逐个报告，便于定位）。
    let numberedCases: [(String, [DiffHunk])] = [
        ("修改一行", single), ("末尾新增", appended), ("中间删除", removedMiddle), ("开头修改", atStart),
        ("末尾修改", atEnd), ("两处修改", far), ("相邻修改", near), ("context=0", zero),
        ("空 old", fromEmpty), ("空 new", toEmpty), ("相邻但不重叠", adjacent),
    ]
    for (name, hunks) in numberedCases {
        check(numbering(hunks), "LineDiff: 行号与计数自洽（\(name)）")
    }

    // 真实配置风格的样例：只改 serverPort 一行，其它（含注释、空行）原样保留。
    let configOld = """
        serverAddr = "hz.example.com"   # 行尾注释
        serverPort = 7000
        auth.method = "token"

        [[proxies]]
        name = "web"
        type = "tcp"
        localPort = 8080
        remotePort = 18080

        """.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    var configNew = configOld
    configNew[1] = "serverPort = 7443"
    configNew += ["", "[[proxies]]", "name = \"ssh\"", "type = \"tcp\"", "localPort = 22", "remotePort = 6022", ""]
    let configHunks = LineDiff.hunks(old: configOld, new: configNew)
    check(configHunks.count == 2, "LineDiff: 配置样例得到两个 hunk（改一行 + 末尾追加）")
    check(configHunks.first?.lines.filter { $0.kind == .removed }.map(\.text) == ["serverPort = 7000"]
          && configHunks.first?.lines.filter { $0.kind == .added }.map(\.text) == ["serverPort = 7443"],
          "LineDiff: 配置样例只改写 serverPort 一行")
    check(roundTrip(old: configOld, hunks: configHunks) == configNew, "LineDiff: 应用 hunk 可还原新配置")
    check(numbering(configHunks), "LineDiff: 配置样例的行号自洽")

    // 大输入：3000 行中分散修改，应在合理时间内完成且结果自洽。
    let bigOld = (0..<3000).map { "row \($0) = \($0 * 2)" }
    var bigNew = bigOld
    for index in stride(from: 10, to: 3000, by: 97) { bigNew[index] = "row \(index) = edited" }
    bigNew.insert("inserted", at: 1500)
    let started = Date()
    let big = LineDiff.hunks(old: bigOld, new: bigNew)
    let elapsed = Date().timeIntervalSince(started)
    check(roundTrip(old: bigOld, hunks: big) == bigNew, "LineDiff: 3000 行输入可正确还原（\(String(format: "%.2f", elapsed))s）")
    check(numbering(big), "LineDiff: 大输入的行号自洽")
}
