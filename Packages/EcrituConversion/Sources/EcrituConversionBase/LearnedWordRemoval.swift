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
        return changed
    }
}
