import Foundation

// 保存してある学習(学習語彙と学習の点数)から、1 組(読みと表記)だけを消す。アプリの追加語彙の画面で語を消したときに使う(4228)。
// 登録した語を選んで確定すると学習にも入るので、追加語彙からだけ消しても先頭に出続ける。
// キーボードと Mac 版は、学習のキャッシュごと消す KanaKanjiConverter.removeUserRegisteredAjoutEntry を使う
public enum LearnedWordRemoval {
    /// 同じ読みのほかの語の学習と、ほかの読みの学習は残す。学習が変わったら true
    @discardableResult
    public static func remove(
        reading: String, surface: String, defaults: UserDefaults, learnedKey: String, scoresKey: String
    ) -> Bool {
        var changed = false
        // 点数を先に消す。キーボードは設定の変更の知らせで両方を読み直すので、知らせより前にどちらも済ませる
        if let data = defaults.data(forKey: scoresKey),
            var scores = try? JSONDecoder().decode([String: Int].self, from: data),
            scores.removeValue(forKey: reading + "\t" + surface) != nil,
            let encoded = try? JSONEncoder().encode(scores) {
            defaults.set(encoded, forKey: scoresKey)
            changed = true
        }
        var learned = SeededVocabularyMigration.loadEntries(defaults: defaults, key: learnedKey)
        if let surfaces = learned[reading], surfaces.contains(surface) {
            let kept = surfaces.filter { $0 != surface }
            learned[reading] = kept.isEmpty ? nil : kept
            SeededVocabularyMigration.saveEntries(learned, defaults: defaults, key: learnedKey)
            changed = true
        }
        ChosenSurfacesRecord.prune(defaults: defaults, learned: learned)
        return changed
    }
}

// 使う人が、先頭でない候補を自分で選んだ記録(読み→表記。新しい順。4259)。並びを決める表や設定より先に置くために使う。
// 学習(句読点などで自動で確定した先頭の候補も入る)とは分ける。分けないと、設定を変えても前に確定した読みの並びが変わらず、
// 表で直した誤変換も、直す前の自動の確定で戻ってしまう。学習に無い組は効かず、学習を消すと一緒に消す
public enum ChosenSurfacesRecord {
    public static let storageKey = "kanaKanjiChosenSurfaces"

    public static func pruned(_ chosen: [String: [String]], learned: [String: [String]]) -> [String: [String]] {
        var result: [String: [String]] = [:]
        for (reading, surfaces) in chosen {
            let kept = surfaces.filter { learned[reading]?.contains($0) == true }
            if !kept.isEmpty {
                result[reading] = kept
            }
        }
        return result
    }

    /// 学習に無い組を記録から消す。アプリで学習を消したときに呼ぶ(消した語を端末に残さない)
    public static func prune(defaults: UserDefaults, learned: [String: [String]]) {
        guard defaults.object(forKey: storageKey) != nil else {
            return
        }
        let chosen = SeededVocabularyMigration.loadEntries(defaults: defaults, key: storageKey)
        let kept = pruned(chosen, learned: learned)
        if kept.isEmpty {
            defaults.removeObject(forKey: storageKey)
        } else if kept != chosen {
            SeededVocabularyMigration.saveEntries(kept, defaults: defaults, key: storageKey)
        }
    }
}

// 追加語彙から、自分で登録した語だけをまとめて外す(アプリの追加語彙の画面の [登録したものを削除]。4245、ユーザ指定)。
// 記録(registered)の読みは正規化した形なので、追加語彙の側の読みも normalizedReading で揃えて比べる。語が無くなった読みは表から消す
public enum RegisteredVocabularyRemoval {
    public static func removing(
        _ registered: [String: [String]], from dictionary: [String: [String]], normalizedReading: (String) -> String
    ) -> [String: [String]] {
        var result: [String: [String]] = [:]
        for (reading, candidates) in dictionary {
            let removed = registered[reading] ?? registered[normalizedReading(reading)] ?? []
            let kept = candidates.filter { !removed.contains($0) }
            if !kept.isEmpty {
                result[reading] = kept
            }
        }
        return result
    }
}
