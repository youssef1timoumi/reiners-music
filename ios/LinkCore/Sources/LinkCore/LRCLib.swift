import Foundation

/// Lyrics from LRCLIB, matched as the computer does: by the bare title and first artist, and
/// within 3 seconds of the song's length, since names alone could be a cover's.
enum LRCLib {
    static func names(_ song: Song) -> (title: String, artist: String) {
        let artist = song.artist.components(separatedBy: ", ").first?.components(separatedBy: " & ").first ?? song.artist
        var title = song.title
        if title.lowercased().hasPrefix(artist.lowercased() + " - ") { title = String(title.dropFirst(artist.count + 3)) }
        // "(Official Video)", "[feat. …]": not in the song's name. "(Remix)" is.
        let extra = #"\s*[\(\[][^\)\]]*\b(official|video|audio|lyrics?|visuali[sz]er|feat\.?|ft\.?|with)\b[^\)\]]*[\)\]]"#
        let bare = title.replacingOccurrences(of: extra, with: "", options: [.regularExpression, .caseInsensitive]).trimmingCharacters(in: .whitespaces)
        return (bare.isEmpty ? title : bare, artist)
    }

    /// The names to look it up by. A video's often "Artist - Title" on a channel that isn't
    /// the artist's: then those two are tried as well.
    static func tries(_ song: Song) -> [(title: String, artist: String)] {
        let first = names(song)
        var all = first.title.isEmpty || first.artist.isEmpty ? [] : [first]
        if let dash = first.title.range(of: " - ") {
            let artist = String(first.title[..<dash.lowerBound]).trimmingCharacters(in: .whitespaces)
            let title = String(first.title[dash.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !artist.isEmpty, !title.isEmpty { all.append((title, artist)) }
        }
        return all
    }

    static func pick(_ data: Data, seconds: Int?) throws -> Lyrics {
        let hits = try JSON(data: data).list.filter { ($0["instrumental"].raw as? Bool) != true }
        func words(_ hit: JSON, _ key: String) -> String? {
            hit[key].string.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        }
        func off(_ hit: JSON) -> Double {
            guard let seconds else { return 0 }
            return abs((hit["duration"].number ?? .infinity) - Double(seconds))
        }
        let near = hits.filter { off($0) <= 3 && (words($0, "syncedLyrics") ?? words($0, "plainLyrics")) != nil }
        guard let best = near.min(by: { a, b in
            let (sa, sb) = (words(a, "syncedLyrics") != nil, words(b, "syncedLyrics") != nil)
            return sa == sb ? off(a) < off(b) : sa
        }) else { return Lyrics(lines: []) }
        if let synced = words(best, "syncedLyrics") {
            let lines = timed(synced, seconds: best["duration"].number ?? Double(seconds ?? 0))
            if !lines.isEmpty { return Lyrics(lines: lines, synced: true, source: "LRCLib") }
        }
        let plain = words(best, "plainLyrics")?.components(separatedBy: .newlines) ?? []
        return Lyrics(lines: plain.map { Lyrics.Line(t: 0, d: 0, text: $0.trimmingCharacters(in: .whitespaces)) }.filter { !$0.text.isEmpty }, synced: false, source: "LRCLib")
    }

    /// "[01:23.45]words", each line lasting until the next.
    static func timed(_ text: String, seconds: Double) -> [Lyrics.Line] {
        var found: [(t: Int, text: String)] = []
        for line in text.components(separatedBy: .newlines) {
            var rest = Substring(line.trimmingCharacters(in: .whitespaces)), times: [Int] = []
            while rest.first == "[", let end = rest.firstIndex(of: "]") {
                let parts = rest[rest.index(after: rest.startIndex) ..< end].split(separator: ":")
                guard parts.count == 2, let m = Int(parts[0]), let s = Double(parts[1].replacingOccurrences(of: ",", with: ".")), m >= 0, m < 1000, s >= 0, s < 60 else { break }
                times.append(m * 60000 + Int((s * 1000).rounded()))
                rest = rest[rest.index(after: end)...]
            }
            let words = rest.trimmingCharacters(in: .whitespaces)
            found += times.map { ($0, words) }
        }
        found.sort { $0.t < $1.t }
        let end = Int(min(max(seconds, 0), 86400) * 1000)
        return found.enumerated().map { i, line in
            let next = i + 1 < found.count ? found[i + 1].t : max(end, line.t)
            return Lyrics.Line(t: line.t, d: next - line.t, text: line.text, gap: line.text.isEmpty ? true : nil)
        }
    }
}
