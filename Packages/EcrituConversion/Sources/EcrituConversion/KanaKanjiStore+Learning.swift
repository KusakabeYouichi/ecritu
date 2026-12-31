import Foundation

// 学習語彙(手動追加=追加語彙 / 自動学習=学習語彙)の読み書きと学習スコア。
// UserDefaults 上の ÉcrituAjoutVocab / 学習辞書 / 学習スコアを更新・集計する。
// 追加語彙の書き込み(addUserEntry/saveAjoutVocabulary)はコンテナーアプリが App Group の defaults に直接行い、
// キーボード側は読むだけ。テストが使う書き込み補助は Tests/TestSupport+StoreHelpers.swift(2822)
extension KanaKanjiStore {
    func addLearnedEntry(reading: String, candidate: String, allowKanaIdentity: Bool = false) {
        let normalizedReading = KanaTextNormalizer.normalizedReading(reading)
        let trimmedCandidate = candidate.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !normalizedReading.isEmpty,
                !trimmedCandidate.isEmpty else {
            return
        }

        // かな識別(候補==読み)は原則学習しない(全経路での最終防波堤)。学習すると連文節DP
        // で最安の素通り単スパンになり、その読みが変換不能になる。例外はかな候補チップの
        // 明示タップ(allowKanaIdentity)かつ単語相当の短い読みのみ。
        if trimmedCandidate == normalizedReading {
            guard allowKanaIdentity,
                normalizedReading.count <= Self.kanaIdentityLearnableMaxReadingCount else {
                return
            }
        }

        _ = learnedDictionary()   // キャッシュを確実にロード(ロックの外で)
        // キャッシュをその場で更新する(2715)。以前は learnedDictionary() の戻り値(コピー)を
        // 変更していたため、コピーオンライトで確定ごとに学習辞書全体が新しいブロックへ複製され、
        // 変換の一時確保と同じページに置き直されていた(半端ページの温床)。
        withCacheLock {
            var candidates = cachedLearnedDictionary?[normalizedReading] ?? []
            if let existingIndex = candidates.firstIndex(of: trimmedCandidate) {
                candidates.remove(at: existingIndex)
            }
            candidates.insert(trimmedCandidate, at: 0)
            cachedLearnedDictionary?[normalizedReading] = Array(candidates.prefix(32))
            learningPersistDirtyLearned = true
        }
        // 永続化は数秒のデバウンスでまとめて1回(確定ごとの全量 JSON 化をやめる)。変換は
        // メモリ内キャッシュを見るため即時に反映される。
        scheduleLearningPersist()
    }

    static let learningPersistDebounceInterval: TimeInterval = 2.0

    func scheduleLearningPersist() {
        let alreadyScheduled: Bool = withCacheLock { learningPersistWorkItem != nil }
        guard !alreadyScheduled else {
            return
        }
        let work = DispatchWorkItem { [weak self] in
            self?.persistDirtyLearningNow()
        }
        withCacheLock { learningPersistWorkItem = work }
        learningPersistQueue.asyncAfter(deadline: .now() + Self.learningPersistDebounceInterval, execute: work)
    }

    // dirty な学習データのスナップショットを1回だけ取り、JSON 化して defaults に書く。
    // 呼び出し元: デバウンスの発火、キャッシュ破棄前(clearSharedDataCaches)、テストの待機。
    func persistDirtyLearningNow() {
        let (learned, scores, chosen): ([String: [String]]?, [String: Int]?, [String: [String]]?) = withCacheLock {
            learningPersistWorkItem?.cancel()
            learningPersistWorkItem = nil
            if learningPersistDirtyLearned {
                _ = evictLearnedPairsOverLimitLocked()
            }
            if learningPersistDirtyScores {
                _ = evictOrphanLearningScoresOverLimitLocked()
            }
            let l = learningPersistDirtyLearned ? cachedLearnedDictionary : nil
            let s = learningPersistDirtyScores ? cachedLearningScores : nil
            if learningPersistDirtyChosen, let learned = cachedLearnedDictionary, let chosen = cachedChosenSurfaces {
                cachedChosenSurfaces = ChosenSurfacesRecord.pruned(chosen, learned: learned)
            }
            let c = learningPersistDirtyChosen ? cachedChosenSurfaces : nil
            learningPersistDirtyLearned = false
            learningPersistDirtyScores = false
            learningPersistDirtyChosen = false
            return (l, s, c)
        }
        if let learned {
            saveLearnedDictionary(learned)
        }
        if let scores, let defaults,
            let encoded = try? JSONEncoder().encode(scores) {
            defaults.set(encoded, forKey: KanaKanjiStorageKeys.learningScores)
        }
        if let chosen, let defaults,
            let encoded = try? JSONEncoder().encode(chosen) {
            defaults.set(encoded, forKey: ChosenSurfacesRecord.storageKey)
        }
    }

    // 先頭でない候補を使う人が選んだ記録(ChosenSurfacesRecord。4259)
    static let chosenSurfacesPerReadingLimit = 8

    func chosenSurfacesByReading() -> [String: [String]] {
        if let cached = withCacheLock({ cachedChosenSurfaces }) {
            return cached
        }
        let read = readSharedStringArrayDictionary(forKey: ChosenSurfacesRecord.storageKey, label: "選んだ候補")
        guard let decoded = read.value else {
            // 失敗は空をキャッシュしない(空のまま書き戻すと、それまでの記録が消える。学習語彙と同じ)
            if read.cacheable {
                withCacheLock { cachedChosenSurfaces = [:] }
            }
            return [:]
        }
        let normalized = normalizeDictionary(decoded)
        withCacheLock { cachedChosenSurfaces = normalized }
        return normalized
    }

    /// 先頭でない候補を選んだことを記録する。学習(addLearnedEntry)の後に呼ぶ
    func recordChosenSurface(reading: String, candidate: String) {
        let learned = learnedDictionary()[reading] ?? []
        guard learned.contains(candidate) else {
            return
        }
        _ = chosenSurfacesByReading()   // キャッシュを確実にロード(ロックの外で)
        withCacheLock {
            guard cachedChosenSurfaces != nil else {
                return
            }
            let others = (cachedChosenSurfaces?[reading] ?? []).filter { $0 != candidate }
            cachedChosenSurfaces?[reading] = Array(([candidate] + others).prefix(Self.chosenSurfacesPerReadingLimit))
            learningPersistDirtyChosen = true
        }
        scheduleLearningPersist()
    }

    func flushPendingLearningPersists() {
        persistDirtyLearningNow()
    }

    // 学習語彙の全体の上限(3314)。機能ではなく安全弁: 1 組は JSON で 40〜60 バイトなので 3 万組で約 1.5MB、
    // UserDefaults が警告を出す 4MB には届かない。毎日 30 語を新しく覚える重い使い方でも 1 万組に 1 年かかる。
    // 到達したら 1 割をまとめて捨てる(1 組ずつだと上限付近で保存のたびに並べ替えが走る)
    static let learnedPairsLimit = 30_000
    static let learnedPairsEvictionBatch = 3_000

    // cacheLock の中で呼ぶ。学習語彙(読み→表記)の組の総数が上限を超えていたら、点数(選ばれた回数)の低い順に
    // 捨てる。同点は読み・表記の辞書順で決めて、結果を決定的にする。「最初に覚えた順」で捨てないのは、何年も
    // 使い続けている語が先週 1 回選んだ語より先に消えるから。かな識別の学習(表記==読み)はユーザーの明示的な
    // 意思表示なので対象外。保存キュー(背景)で走り、3 万組の並べ替えは数ミリ秒。戻り値は捨てた組の数
    func evictLearnedPairsOverLimitLocked() -> Int {
        guard let learned = cachedLearnedDictionary else {
            return 0
        }
        var total = 0
        for surfaces in learned.values {
            total += surfaces.count
        }
        guard total > Self.learnedPairsLimit else {
            return 0
        }
        let scores = cachedLearningScores ?? [:]
        struct Pair {
            let reading: String
            let surface: String
            let score: Int
        }
        var pairs: [Pair] = []
        pairs.reserveCapacity(total)
        for (reading, surfaces) in learned {
            for surface in surfaces where surface != reading {
                pairs.append(Pair(reading: reading, surface: surface, score: scores[learningKey(reading: reading, candidate: surface)] ?? 0))
            }
        }
        let removeCount = min(Self.learnedPairsEvictionBatch, pairs.count)
        guard removeCount > 0 else {
            return 0
        }
        pairs.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score < rhs.score
            }
            if lhs.reading != rhs.reading {
                return lhs.reading < rhs.reading
            }
            return lhs.surface < rhs.surface
        }
        for pair in pairs.prefix(removeCount) {
            if var surfaces = cachedLearnedDictionary?[pair.reading] {
                surfaces.removeAll { $0 == pair.surface }
                cachedLearnedDictionary?[pair.reading] = surfaces.isEmpty ? nil : surfaces
            }
            cachedLearningScores?[learningKey(reading: pair.reading, candidate: pair.surface)] = nil
        }
        cachedLearningScoresByReading = nil
        learningPersistDirtyLearned = true
        learningPersistDirtyScores = true
        return removeCount
    }

    // 点数表の上限(セキュリティー検査 2026-10-25)。読みごとの 32 枠から押し出された表記は、学習語彙からは
    // 消えても点数だけが残る(並びに効き続けるので、普段は消さない)。点数表が学習語彙の上限の 2 倍を超えたら、
    // 学習語彙に無い組の点数だけを、点数の低い順に上限まで捨てる。安全弁なので普通の使い方では発動しない
    static let learningScoresLimit = learnedPairsLimit * 2

    // cacheLock の中で呼ぶ。戻り値は捨てた点数の数
    func evictOrphanLearningScoresOverLimitLocked() -> Int {
        guard let scores = cachedLearningScores,
            scores.count > Self.learningScoresLimit,
            // 学習語彙を読み込んでいないときは判定できない(全部が孤児に見える)ので何もしない
            let learned = cachedLearnedDictionary else {
            return 0
        }
        var orphans: [(key: String, score: Int)] = []
        for (key, score) in scores {
            let parts = key.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            let isLearned = parts.count == 2
                && learned[String(parts[0])]?.contains(String(parts[1])) == true
            if !isLearned {
                orphans.append((key, score))
            }
        }
        let removeCount = min(scores.count - Self.learningScoresLimit, orphans.count)
        guard removeCount > 0 else {
            return 0
        }
        orphans.sort { lhs, rhs in
            lhs.score != rhs.score ? lhs.score < rhs.score : lhs.key < rhs.key
        }
        for orphan in orphans.prefix(removeCount) {
            cachedLearningScores?[orphan.key] = nil
        }
        cachedLearningScoresByReading = nil
        learningPersistDirtyScores = true
        return removeCount
    }

    func learningScores() -> [String: Int] {
        if let cached = withCacheLock({ cachedLearningScores }) {
            return cached
        }

        let read = readSharedJSON([String: Int].self, forKey: KanaKanjiStorageKeys.learningScores, label: "学習の点数")
        guard let decoded = read.value else {
            // 失敗(前回の値も無い)は初期値をキャッシュしない。初期値のまま学習すると、それだけの表を書き戻して
            // それまでの点数が消える(4037)
            if read.cacheable {
                withCacheLock {
                    cachedLearningScores = Self.initialLearningScores
                    cachedLearningScoresByReading = nil
                }
            }
            return Self.initialLearningScores
        }

        var scores = decoded

        // Ensure rare candidates stay at the very bottom even when old learning data exists.
        for (key, value) in Self.initialLearningScores {
            if let existing = scores[key] {
                scores[key] = min(existing, value)
            } else {
                scores[key] = value
            }
        }

        withCacheLock {
            cachedLearningScores = scores
            cachedLearningScoresByReading = nil
        }

        // 正規化後の書き戻しは初回変換経路でも走るため非同期にする。
        learningPersistQueue.async {
            if let encoded = try? JSONEncoder().encode(scores) {
                self.defaults?.set(encoded, forKey: KanaKanjiStorageKeys.learningScores)
            }
        }

        return scores
    }

    func learningScores(for reading: String) -> [String: Int] {
        let normalizedReading = KanaTextNormalizer.normalizedReading(reading)

        guard !normalizedReading.isEmpty else {
            return [:]
        }

        return learningScoresByReading()[normalizedReading] ?? [:]
    }

    // 確定の直後に削除キーで消したとき、その確定の学習を取り消すための「学習する前の状態」(3741、ユーザ指定)。
    // 点数を 1 引くのではなく、その読みの学習済みの並びと、その組の点数を学習前の値に戻す(並びの順も戻る)
    public struct LearningUndoSnapshot: Equatable {
        public let reading: String
        let candidate: String
        let learnedCandidates: [String]?
        let score: Int?
        var chosenSurfaces: [String]?
    }

    func learningUndoSnapshot(reading: String, candidate: String) -> LearningUndoSnapshot {
        _ = learnedDictionary()   // キャッシュを確実にロード(ロックの外で)
        _ = learningScores()
        _ = chosenSurfacesByReading()
        let key = learningKey(reading: reading, candidate: candidate)
        return withCacheLock {
            LearningUndoSnapshot(
                reading: reading,
                candidate: candidate,
                learnedCandidates: cachedLearnedDictionary?[reading],
                score: cachedLearningScores?[key],
                chosenSurfaces: cachedChosenSurfaces?[reading]
            )
        }
    }

    /// この組だけを学習から消す。同じ読みのほかの語の学習は残す
    func forgetLearning(reading: String, candidate: String) {
        let learned = learnedDictionary()[reading]?.filter { $0 != candidate } ?? []
        let chosen = chosenSurfacesByReading()[reading]?.filter { $0 != candidate } ?? []
        restoreLearning(LearningUndoSnapshot(
            reading: reading, candidate: candidate, learnedCandidates: learned.isEmpty ? nil : learned, score: nil,
            chosenSurfaces: chosen.isEmpty ? nil : chosen))
    }

    func restoreLearning(_ snapshot: LearningUndoSnapshot) {
        _ = learnedDictionary()
        _ = learningScores()
        _ = learningScoresByReading()
        let key = learningKey(reading: snapshot.reading, candidate: snapshot.candidate)
        withCacheLock {
            cachedLearnedDictionary?[snapshot.reading] = snapshot.learnedCandidates
            learningPersistDirtyLearned = true
            if cachedChosenSurfaces?[snapshot.reading] != snapshot.chosenSurfaces {
                cachedChosenSurfaces?[snapshot.reading] = snapshot.chosenSurfaces
                learningPersistDirtyChosen = true
            }
            if let score = snapshot.score {
                cachedLearningScores?[key] = score
                cachedLearningScoresByReading?[snapshot.reading, default: [:]][snapshot.candidate] = score
            } else {
                cachedLearningScores?.removeValue(forKey: key)
                cachedLearningScoresByReading?[snapshot.reading]?.removeValue(forKey: snapshot.candidate)
                if cachedLearningScoresByReading?[snapshot.reading]?.isEmpty == true {
                    cachedLearningScoresByReading?.removeValue(forKey: snapshot.reading)
                }
            }
            learningPersistDirtyScores = true
        }
        scheduleLearningPersist()
    }

    func incrementLearning(reading: String, candidate: String) {
        let normalizedReading = KanaTextNormalizer.normalizedReading(reading)
        let trimmedCandidate = candidate.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !normalizedReading.isEmpty,
                !trimmedCandidate.isEmpty else {
            return
        }

        _ = learningScores()   // キャッシュを確実にロード(ロックの外で)
        let key = learningKey(reading: normalizedReading, candidate: trimmedCandidate)
        // スコア表と読み別インデックスもその場で更新(2715。全量コピーをやめる)
        withCacheLock {
            cachedLearningScores?[key, default: 0] += 1
            let newScore = cachedLearningScores?[key] ?? 1
            if cachedLearningScoresByReading != nil {
                cachedLearningScoresByReading?[normalizedReading, default: [:]][trimmedCandidate] = newScore
            }
            learningPersistDirtyScores = true
        }
        scheduleLearningPersist()
    }

    func saveLearnedDictionary(_ dictionary: [String: [String]]) {
        guard let defaults,
                let encoded = try? JSONEncoder().encode(dictionary) else {
            return
        }

        defaults.set(encoded, forKey: KanaKanjiStorageKeys.learnedDictionary)
    }

    func learningKey(reading: String, candidate: String) -> String {
        reading + "\t" + candidate
    }

    func learningScoresByReading() -> [String: [String: Int]] {
        if let cached = withCacheLock({ cachedLearningScoresByReading }) {
            return cached
        }

        // learningScores() 自身が cacheLock を取る(非再帰ロック)ため、ロックの外で呼ぶ。
        let scores = learningScores()
        var indexedScores: [String: [String: Int]] = [:]

        for (key, score) in scores {
            guard let parsed = parseLearningKey(key) else {
                continue
            }

            var candidateScores = indexedScores[parsed.reading] ?? [:]
            candidateScores[parsed.candidate] = score
            indexedScores[parsed.reading] = candidateScores
        }

        withCacheLock { cachedLearningScoresByReading = indexedScores }
        return indexedScores
    }

    func parseLearningKey(_ key: String) -> (reading: String, candidate: String)? {
        guard let separatorIndex = key.firstIndex(of: "\t") else {
            return nil
        }

        let reading = String(key[..<separatorIndex])
        let candidateStartIndex = key.index(after: separatorIndex)
        let candidate = String(key[candidateStartIndex...])

        guard !reading.isEmpty,
                !candidate.isEmpty else {
            return nil
        }

        return (reading, candidate)
    }
}
