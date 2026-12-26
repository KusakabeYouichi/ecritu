import Foundation

// 同梱の初期語彙(出荷時の追加語彙・抑制語彙)を、端末に保存した語彙へ書き写す手順(iPhone/Mac 共通)。
// いつ呼ぶか(iPhone はアプリの起動時、Mac は入力メソッドの起動時)と、どの束の JSON を読むかは各版が決める。
// 手順:
// - 同梱の中身の署名が前回書き写したときと同じなら何もしない。ただし書き写した記録(AppliedSeed)が無い端末では、
//   署名が同じでも一度だけ削除同期を行なう(削除同期より前に撤回した語が残っているのを回収する。1889/2805)
// - 削除同期: 前回書き写した語のうち今の同梱に無いものを、保存した語彙からも消す(撤回が端末に届くように)。
//   記録が無い初回の基準は呼び出し側が決める(firstRunRemovalBaseline)
// - 保存してある語を先に、同梱の語をその後ろに足す。ただし前回書き写した後に端末で消された語は足さない(4232。
//   出荷時の語が変わる更新のたびに、消した語が戻っていた)。署名を消して呼んだとき(アプリの再取り込み)は消した語も戻す
public enum SeededVocabularyMigration {
    public struct Keys {
        public let vocabulary: String
        public let appliedSeed: String
        public let appliedSignature: String

        public init(vocabulary: String, appliedSeed: String, appliedSignature: String) {
            self.vocabulary = vocabulary
            self.appliedSeed = appliedSeed
            self.appliedSignature = appliedSignature
        }
    }

    /// 出荷時の追加語彙のキー(iPhone の SettingsKeys と同じ名前。Mac 版も同じキーを使う)
    public static let initialAjoutVocabularyKeys = Keys(
        vocabulary: "ÉcrituAjoutVocab",
        appliedSeed: "kanaKanjiInitialUserDictionaryAppliedSeed",
        appliedSignature: "kanaKanjiInitialUserDictionaryAppliedSignature"
    )

    /// 書き写しを行なったら true(何もしなかったら false)。vocabularyChanged は保存した語彙を書き換えたか
    @discardableResult
    public static func run(
        defaults: UserDefaults,
        bundled: [String: [String]],
        keys: Keys,
        firstRunRemovalBaseline: ([String: [String]]) -> [String: [String]],
        vocabularyChanged: ((Bool) -> Void)? = nil
    ) -> Bool {
        guard !bundled.isEmpty else {
            return false
        }
        let signature = signature(bundled)
        let hasAppliedSeed = defaults.object(forKey: keys.appliedSeed) != nil
        guard defaults.string(forKey: keys.appliedSignature) != signature || !hasAppliedSeed else {
            return false
        }

        let stored = normalizedEntries(loadEntries(defaults: defaults, key: keys.vocabulary))
        var current = stored
        let previouslySeeded = normalizedEntries(loadEntries(defaults: defaults, key: keys.appliedSeed))
        let removalBaseline = previouslySeeded.isEmpty ? firstRunRemovalBaseline(current) : previouslySeeded
        for (reading, candidates) in removalBaseline {
            let retracted = Set(candidates).subtracting(Set(bundled[reading] ?? []))
            guard !retracted.isEmpty else { continue }
            let kept = (current[reading] ?? []).filter { !retracted.contains($0) }
            if kept.isEmpty {
                current.removeValue(forKey: reading)
            } else {
                current[reading] = kept
            }
        }

        // 署名が無いのは再取り込み。そのときだけ、消した語も戻す
        let removed = defaults.string(forKey: keys.appliedSignature) == nil ? [:] : entriesRemovedByUser(defaults: defaults, keys: keys)
        let merged = mergedEntries(preferred: current, fallback: excluding(removed, from: normalizedEntries(bundled)))
        let changed = merged != stored
        if changed {
            saveEntries(merged, defaults: defaults, key: keys.vocabulary)
        }
        saveEntries(bundled, defaults: defaults, key: keys.appliedSeed)
        defaults.set(signature, forKey: keys.appliedSignature)
        vocabularyChanged?(changed)
        return true
    }

    /// 書き写した後に端末で消された語(書き写した記録にあって、保存した語彙に無いもの)。
    /// どちらかの記録が読めないときは空(消していない語を落とさない)
    public static func entriesRemovedByUser(defaults: UserDefaults, keys: Keys) -> [String: [String]] {
        guard defaults.object(forKey: keys.appliedSeed) != nil, defaults.object(forKey: keys.vocabulary) != nil else {
            return [:]
        }
        let seeded = normalizedEntries(loadEntries(defaults: defaults, key: keys.appliedSeed))
        return excluding(normalizedEntries(loadEntries(defaults: defaults, key: keys.vocabulary)), from: seeded)
    }

    /// entries から removed の組(読みと表記)を除く。読みはどちらも正規化済みのものを渡す
    public static func excluding(_ removed: [String: [String]], from entries: [String: [String]]) -> [String: [String]] {
        guard !removed.isEmpty else {
            return entries
        }
        var kept = entries
        for (reading, candidates) in removed {
            guard let current = kept[reading] else { continue }
            let rest = current.filter { !candidates.contains($0) }
            kept[reading] = rest.isEmpty ? nil : rest
        }
        return kept
    }

    // MARK: - 部品(iPhone のアプリの辞書の読み書きと共通)

    /// 読みをひらがなと ー だけにする(カタカナはひらがなへ。それ以外の字は落とす)
    public static func normalizedReading(_ text: String) -> String {
        var result = ""
        for character in text {
            let source = String(character)
            let normalized = source.applyingTransform(.hiraganaToKatakana, reverse: true) ?? source
            guard normalized.count == 1,
                let first = normalized.first,
                let scalar = String(first).unicodeScalars.first else {
                continue
            }
            if (0x3040...0x309F).contains(scalar.value) || scalar.value == 0x30FC {
                result.append(first)
            }
        }
        return result
    }

    /// 前後の空白を落とし、空と重複を除いて順を保つ
    public static func uniqueCandidatesPreservingOrder(_ candidates: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for candidate in candidates {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else {
                continue
            }
            result.append(trimmed)
        }
        return result
    }

    public static func normalizedEntries(_ dictionary: [String: [String]]) -> [String: [String]] {
        var normalized: [String: [String]] = [:]
        for (reading, candidates) in dictionary {
            let normalizedReading = normalizedReading(reading)
            guard !normalizedReading.isEmpty else {
                continue
            }
            let merged = uniqueCandidatesPreservingOrder((normalized[normalizedReading] ?? []) + candidates)
            if !merged.isEmpty {
                normalized[normalizedReading] = merged
            }
        }
        return normalized
    }

    /// preferred の語を先に、fallback の語を後ろに
    public static func mergedEntries(preferred: [String: [String]], fallback: [String: [String]]) -> [String: [String]] {
        var merged = fallback
        for (reading, preferredCandidates) in preferred {
            let combined = uniqueCandidatesPreservingOrder(preferredCandidates + (fallback[reading] ?? []))
            if combined.isEmpty {
                merged.removeValue(forKey: reading)
            } else {
                merged[reading] = combined
            }
        }
        return merged
    }

    /// 中身の署名(読みを正規化してキー順の JSON にし、FNV-1a 64bit)
    public static func signature(_ dictionary: [String: [String]]) -> String {
        let normalized = normalizedEntries(dictionary)
        guard !normalized.isEmpty else {
            return "empty"
        }
        guard let data = try? JSONSerialization.data(withJSONObject: normalized, options: [.sortedKeys]) else {
            return "encoding-error"
        }
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in data {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }

    /// JSON のデータで保存した語彙を読む(古い形の辞書の値も読む)
    public static func loadEntries(defaults: UserDefaults, key: String) -> [String: [String]] {
        if let data = defaults.data(forKey: key),
            let decoded = try? JSONDecoder().decode([String: [String]].self, from: data) {
            return decoded
        }
        guard let raw = defaults.dictionary(forKey: key) else {
            return [:]
        }
        var decoded: [String: [String]] = [:]
        for (reading, rawCandidates) in raw {
            if let candidates = rawCandidates as? [String] {
                decoded[reading] = candidates
            } else if let candidates = rawCandidates as? [Any] {
                decoded[reading] = candidates.compactMap { $0 as? String }
            }
        }
        return decoded
    }

    public static func saveEntries(_ entries: [String: [String]], defaults: UserDefaults, key: String) {
        if let encoded = try? JSONEncoder().encode(entries) {
            defaults.set(encoded, forKey: key)
        }
    }
}
