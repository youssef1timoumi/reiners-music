import Foundation

/// YouTube's AAC comes as fragmented MP4: its samples in many `moof` + `mdat` pairs. It's laid
/// out as a plain .m4a here, which everything on iOS plays and measures right. The audio
/// isn't touched. The same as the desktop app's `m4a.rs`.
enum PlainM4A {
    private struct Chunk { var at: Int; var sizes: [UInt32]; var length: Int { sizes.reduce(0) { $0 + Int($1) } } }
    private struct Box { var kind: String; var at: Int; var body: Range<Int> }

    /// Nil when it isn't fragmented, or isn't laid out as YouTube's files are.
    static func make(_ data: Data) -> Data? {
        let d = [UInt8](data)
        guard let top = boxes(d, 0 ..< d.count), let moov = top.first(where: { $0.kind == "moov" }),
              let inside = boxes(d, moov.body), inside.filter({ $0.kind == "trak" }).count == 1,
              let stsz = find(d, moov.body, ["trak", "mdia", "minf", "stbl", "stsz"]), be32(d, stsz.lowerBound + 8, stsz) == 0,
              let trex = find(d, moov.body, ["mvex", "trex"]) else { return nil }
        let mdats = top.filter { $0.kind == "mdat" }.map(\.body)
        var chunks: [Chunk] = [], durations: [UInt32] = []
        for moof in top where moof.kind == "moof" {
            guard fragment(d, moof, trex, &chunks, &durations) else { return nil }
        }
        // An offset into anything else isn't audio.
        guard !chunks.isEmpty, chunks.allSatisfy({ c in mdats.contains { $0.lowerBound <= c.at && c.at + c.length <= $0.upperBound } }) else { return nil }
        let audio = chunks.reduce(0) { $0 + $1.length }
        let ftyp = box("ftyp", Array("M4A \0\0\0\0M4A mp42isom".utf8))
        guard let draft = plainMoov(d, moov.body, chunks, durations, base: 0) else { return nil }
        let base = ftyp.count + draft.count + 8
        guard base + audio < Int(Int32.max), let plain = plainMoov(d, moov.body, chunks, durations, base: UInt32(base)) else { return nil }
        var out = Data(capacity: base + audio)
        out.append(contentsOf: ftyp)
        out.append(contentsOf: plain)
        out.append(contentsOf: bytes(UInt32(audio + 8)))
        out.append(contentsOf: Array("mdat".utf8))
        for c in chunks { out.append(contentsOf: d[c.at ..< c.at + c.length]) }
        return out
    }

    /// The samples of one `moof`.
    private static func fragment(_ d: [UInt8], _ moof: Box, _ trex: Range<Int>, _ chunks: inout [Chunk], _ durations: inout [UInt32]) -> Bool {
        guard let parts = boxes(d, moof.body) else { return false }
        let trafs = parts.filter { $0.kind == "traf" }
        guard trafs.count == 1, let inside = boxes(d, trafs[0].body), let tfhd = inside.first(where: { $0.kind == "tfhd" })?.body,
              let head = be32(d, tfhd.lowerBound, tfhd) else { return false }
        // No gap before it that a plain file couldn't keep.
        if let tfdt = inside.first(where: { $0.kind == "tfdt" })?.body {
            let long = d[tfdt.lowerBound] == 1
            guard let hi = be32(d, tfdt.lowerBound + 4, tfdt) else { return false }
            var start = UInt64(hi)
            if long {
                guard let lo = be32(d, tfdt.lowerBound + 8, tfdt) else { return false }
                start = start << 32 | UInt64(lo)
            }
            guard start == durations.reduce(0, { $0 + UInt64($1) }) else { return false }
        }
        let flags = head & 0xFFFFFF
        var o = tfhd.lowerBound + 8
        var base = moof.at
        if flags & 0x1 != 0 {
            guard let hi = be32(d, o, tfhd), hi == 0, let lo = be32(d, o + 4, tfhd) else { return false }
            base = Int(lo)
            o += 8
        }
        if flags & 0x2 != 0 {
            guard be32(d, o, tfhd) == 1 else { return false }
            o += 4
        }
        guard let usual = flags & 0x8 != 0 ? be32(d, o, tfhd) : be32(d, trex.lowerBound + 12, trex) else { return false }
        var next = base
        for run in inside.filter({ $0.kind == "trun" }).map(\.body) {
            guard let head = be32(d, run.lowerBound, run), let count = be32(d, run.lowerBound + 4, run) else { return false }
            let flags = head & 0xFFFFFF
            guard flags & 0x800 == 0, flags & 0x200 != 0 else { return false }
            var o = run.lowerBound + 8
            if flags & 0x1 != 0 {
                guard let offset = be32(d, o, run) else { return false }
                next = base + Int(Int32(bitPattern: offset))
                o += 4
            }
            if flags & 0x4 != 0 { o += 4 }
            let record = 4 * (flags & 0x700).nonzeroBitCount
            guard next >= 0, Int(count) <= run.count, o + Int(count) * record <= run.upperBound else { return false }
            if count == 0 { continue }
            var sizes: [UInt32] = []
            sizes.reserveCapacity(Int(count))
            for _ in 0 ..< count {
                if flags & 0x100 != 0 {
                    durations.append(be32(d, o, run)!)
                    o += 4
                } else {
                    durations.append(usual)
                }
                sizes.append(be32(d, o, run)!)
                o += 4
                if flags & 0x400 != 0 { o += 4 }
            }
            let chunk = Chunk(at: next, sizes: sizes)
            next += chunk.length
            chunks.append(chunk)
        }
        return true
    }

    /// `moov` without what fragments need, and with a table that lists every sample.
    private static func plainMoov(_ d: [UInt8], _ moov: Range<Int>, _ chunks: [Chunk], _ durations: [UInt32], base: UInt32) -> [UInt8]? {
        func rebuild(_ range: Range<Int>, _ change: (Box) -> [UInt8]??) -> [UInt8]? {
            guard let all = boxes(d, range) else { return nil }
            var out: [UInt8] = []
            for b in all {
                switch change(b) {
                case .none: out += box(b.kind, Array(d[b.body])) // As it was.
                case .some(.none): continue // Left out.
                case .some(.some(let new)): out += new
                }
            }
            return out
        }
        guard let trak = find(d, moov, ["trak"]), let mdia = find(d, trak, ["mdia"]), let minf = find(d, mdia, ["minf"]),
              let stbl = find(d, minf, ["stbl"]), let stsd = find(d, stbl, ["stsd"]), let mdhd = find(d, mdia, ["mdhd"]),
              let length = withDuration(Array(d[mdhd]), durations.reduce(0) { $0 + UInt64($1) }) else { return nil }
        let samples = box("stsd", Array(d[stsd])) + stts(durations) + stsc(chunks) + stsz(chunks) + stco(chunks, base)
        guard let newMinf = rebuild(minf, { $0.kind == "stbl" ? .some(box("stbl", samples)) : .none }),
              let newMdia = rebuild(mdia, { b in
                  switch b.kind {
                  case "mdhd": .some(box("mdhd", length))
                  case "minf": .some(box("minf", newMinf))
                  default: .none
                  }
              }),
              // `mdia` last: its table is what grows.
              let around = rebuild(trak, { $0.kind == "mdia" ? .some(nil) : .none }),
              let body = rebuild(moov, { b in
                  switch b.kind {
                  case "mvex": .some(nil)
                  case "trak": .some(box("trak", around + box("mdia", newMdia)))
                  default: .none
                  }
              }) else { return nil }
        return box("moov", body)
    }

    private static func withDuration(_ mdhd: [UInt8], _ length: UInt64) -> [UInt8]? {
        var b = mdhd
        switch b.first {
        case 0 where b.count >= 20 && length < UInt64(UInt32.max): b.replaceSubrange(16 ..< 20, with: bytes(UInt32(length)))
        case 1 where b.count >= 32: b.replaceSubrange(24 ..< 32, with: bytes(UInt32(length >> 32)) + bytes(UInt32(truncatingIfNeeded: length)))
        default: return nil
        }
        return b
    }

    private static func runs(_ all: [UInt32]) -> [(count: UInt32, value: UInt32)] {
        var out: [(count: UInt32, value: UInt32)] = []
        for v in all {
            if out.last?.value == v { out[out.count - 1].count += 1 } else { out.append((1, v)) }
        }
        return out
    }

    private static func stts(_ durations: [UInt32]) -> [UInt8] {
        let r = runs(durations)
        return table("stts", [UInt32(r.count)] + r.flatMap { [$0.count, $0.value] })
    }

    private static func stsc(_ chunks: [Chunk]) -> [UInt8] {
        let r = runs(chunks.map { UInt32($0.sizes.count) })
        var first: UInt32 = 1
        var out = [UInt32(r.count)]
        for (count, samples) in r {
            out += [first, samples, 1]
            first += count
        }
        return table("stsc", out)
    }

    private static func stsz(_ chunks: [Chunk]) -> [UInt8] {
        let sizes = chunks.flatMap(\.sizes)
        return table("stsz", [0, UInt32(sizes.count)] + sizes)
    }

    private static func stco(_ chunks: [Chunk], _ base: UInt32) -> [UInt8] {
        var at = base
        var out = [UInt32(chunks.count)]
        for c in chunks {
            out.append(at)
            at += UInt32(c.length)
        }
        return table("stco", out)
    }

    private static func table(_ kind: String, _ fields: [UInt32]) -> [UInt8] {
        var body: [UInt8] = [0, 0, 0, 0]
        body.reserveCapacity(4 + fields.count * 4)
        for f in fields { body += bytes(f) }
        return box(kind, body)
    }

    private static func bytes(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 255), UInt8(v >> 8 & 255), UInt8(v & 255)] }

    private static func box(_ kind: String, _ body: [UInt8]) -> [UInt8] { bytes(UInt32(body.count + 8)) + Array(kind.utf8) + body }

    /// A big-endian number inside `range`; nil past its end.
    private static func be32(_ d: [UInt8], _ at: Int, _ range: Range<Int>) -> UInt32? {
        guard at >= range.lowerBound, at + 4 <= range.upperBound else { return nil }
        return UInt32(d[at]) << 24 | UInt32(d[at + 1]) << 16 | UInt32(d[at + 2]) << 8 | UInt32(d[at + 3])
    }

    /// The boxes that fill `range`; nil when they don't fit it.
    private static func boxes(_ d: [UInt8], _ range: Range<Int>) -> [Box]? {
        var out: [Box] = [], at = range.lowerBound
        while at < range.upperBound {
            guard let size = be32(d, at, range), size >= 8, at + Int(size) <= range.upperBound else { return nil }
            out.append(Box(kind: String(decoding: d[at + 4 ..< at + 8], as: UTF8.self), at: at, body: at + 8 ..< at + Int(size)))
            at += Int(size)
        }
        return out
    }

    private static func find(_ d: [UInt8], _ range: Range<Int>, _ path: [String]) -> Range<Int>? {
        var at = range
        for kind in path {
            guard let next = boxes(d, at)?.first(where: { $0.kind == kind }) else { return nil }
            at = next.body
        }
        return at
    }
}
