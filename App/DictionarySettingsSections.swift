import SwiftUI
import UIKit

// 追加語彙と抑制語彙のカードで同じ形だった部分(3830 でまとめた)。どれもカードの VStack の直下に置く。
// 見出しと登録欄は、包む入れ物を足さずに並べて返す(VStack の子として前と同じ並びになる)
struct ReadingVocabularyRegistrationControls: View {
    // 「追加語彙」「抑制語彙」
    let vocabularyName: String
    // 「追加単語」「抑制単語」
    let wordName: String
    let candidatePlaceholder: String
    let count: Int
    let canAddEntry: Bool
    @Binding var editingEntry: VocabularyEntry?
    @Binding var readingInput: String
    @Binding var candidateInput: String
    @Binding var isRegistrationVisible: Bool
    let onAddEntry: () -> Void
    let onUpdateEntry: (VocabularyEntry) -> Void

    var body: some View {
        DictionaryRegistrationHeaderView(
            title: vocabularyName,
            count: count,
            isRegistrationVisible: isRegistrationVisible,
            showAccessibilityLabel: "\(wordName)の登録欄を表示",
            hideAccessibilityLabel: "\(wordName)の登録欄を閉じる",
            onToggleRegistration: {
                if isRegistrationVisible {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isRegistrationVisible = false
                    }
                    return
                }

                editingEntry = nil
                readingInput = ""
                candidateInput = ""

                withAnimation(.easeInOut(duration: 0.2)) {
                    isRegistrationVisible = true
                }
            }
        )

        if isRegistrationVisible {
            DictionaryRegistrationForm(
                title: editingEntry == nil ? "\(wordName)の登録" : "\(wordName)の編集",
                isEditing: editingEntry != nil,
                canSubmit: canAddEntry,
                onSubmit: {
                    if let editingEntry {
                        onUpdateEntry(editingEntry)
                    } else {
                        onAddEntry()
                    }
                    editingEntry = nil
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isRegistrationVisible = false
                    }
                },
                onCancel: {
                    editingEntry = nil
                    readingInput = ""
                    candidateInput = ""
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isRegistrationVisible = false
                    }
                }
            ) {
                DictionaryInputField(placeholder: candidatePlaceholder, text: $candidateInput)
                DictionaryInputField(placeholder: "よみ", text: $readingInput)
            }
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }
}

// 一覧(無ければ 1 行の文)。行に触れると登録欄へ読み込み、[削除]は確認待ちにする
struct ReadingVocabularyEntryList: View {
    let entries: [VocabularyEntry]
    let emptyText: String
    let listHeight: CGFloat
    @Binding var editingEntry: VocabularyEntry?
    @Binding var pendingDeletionEntry: VocabularyEntry?
    @Binding var readingInput: String
    @Binding var candidateInput: String
    @Binding var isRegistrationVisible: Bool
    @Binding var scrollIndexTitle: String
    @Binding var isScrollIndexVisible: Bool

    var body: some View {
        if entries.isEmpty {
            Text(emptyText)
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            IndexedVocabularyList(
                entries: entries,
                listHeight: listHeight,
                selectedEntryID: editingEntry?.id,
                pendingDeletionEntryID: pendingDeletionEntry?.id,
                onDelete: { entry in
                    if editingEntry?.id == entry.id {
                        editingEntry = nil
                        readingInput = ""
                        candidateInput = ""
                    }
                    pendingDeletionEntry = entry
                },
                onSelect: { entry in
                    editingEntry = entry
                    readingInput = entry.reading
                    candidateInput = entry.candidate

                    withAnimation(.easeInOut(duration: 0.2)) {
                        isRegistrationVisible = true
                    }
                },
                onIndexIndicatorStateChange: scrollIndexIndicatorStateHandler(
                    scrollIndexTitle: $scrollIndexTitle,
                    isScrollIndexVisible: $isScrollIndexVisible
                )
            )
            .frame(height: listHeight)
        }
    }
}

// 自分で登録したものだけを 読み<TAB>語 の行でコピーする(一覧の絞り込みのスイッチにかかわらず。3778)
struct UserRegisteredVocabularyCopyButton: View {
    let userRegisteredEntries: [VocabularyEntry]

    @State private var didCopyUserRegistered = false
    // 続けて押したとき、前の回の予約が表示を早く戻さないようにする(最後の回の予約だけが戻す。3837)
    @State private var copyGeneration = 0

    var body: some View {
        Button {
            UIPasteboard.general.string = userRegisteredEntries
                .map { $0.reading + "\t" + $0.candidate }
                .joined(separator: "\n")
            didCopyUserRegistered = true
            copyGeneration += 1
            let generation = copyGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                if generation == copyGeneration {
                    didCopyUserRegistered = false
                }
            }
        } label: {
            Text(didCopyUserRegistered ? "コピーしました" : "コピー")
                .font(.footnote)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(userRegisteredEntries.isEmpty)
    }
}

struct AjoutVocabularySettingsSection: View {
    @Binding var entries: [VocabularyEntry]
    @Binding var readingInput: String
    @Binding var candidateInput: String
    @Binding var isRegistrationVisible: Bool
    @Binding var scrollIndexTitle: String
    @Binding var isScrollIndexVisible: Bool

    let canAddEntry: Bool
    let listHeight: CGFloat
    let onAddEntry: () -> Void
    let onUpdateEntry: (VocabularyEntry) -> Void
    let onDeleteEntry: (VocabularyEntry) -> Void
    let onDeleteAll: () -> Void
    let onDeleteUserRegistered: () -> Void
    let onReimportInitialEntries: () -> Void

    @State private var isDeleteAllConfirmationPresented = false
    @State private var isDeleteUserRegisteredConfirmationPresented = false
    @State private var isReimportConfirmationPresented = false
    @State private var editingEntry: VocabularyEntry?
    @State private var pendingDeletionEntry: VocabularyEntry?
    // 自分で登録したものだけを出す(3778。初期設定はオフ)
    @AppStorage(SettingsKeys.ajoutVocabularyShowsUserRegisteredOnly) private var showsUserRegisteredOnly = false

    private var displayedEntries: [VocabularyEntry] {
        showsUserRegisteredOnly ? entries.filter(\.isUserRegistered) : entries
    }

    private var userRegisteredEntries: [VocabularyEntry] {
        entries.filter(\.isUserRegistered)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ReadingVocabularyRegistrationControls(
                vocabularyName: "追加語彙",
                wordName: "追加単語",
                candidatePlaceholder: "候補",
                count: displayedEntries.count,
                canAddEntry: canAddEntry,
                editingEntry: $editingEntry,
                readingInput: $readingInput,
                candidateInput: $candidateInput,
                isRegistrationVisible: $isRegistrationVisible,
                onAddEntry: onAddEntry,
                onUpdateEntry: onUpdateEntry
            )

            ScrollIndexBadgeView(
                title: scrollIndexTitle,
                isVisible: isScrollIndexVisible
            )

            Text("あらかじめ例としていくつかの単語(店名・地名・専門用語など)が入っています。よく使う単語を足していきましょう。最初から入っているもので邪魔なものは削除できます。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Toggle(isOn: $showsUserRegisteredOnly) {
                Text("自分の登録だけ")
                    .font(.footnote)
            }
            .controlSize(.small)

            ReadingVocabularyEntryList(
                entries: displayedEntries,
                emptyText: showsUserRegisteredOnly ? "自分で登録した追加単語はありません。" : "登録済みの追加単語はありません。",
                listHeight: listHeight,
                editingEntry: $editingEntry,
                pendingDeletionEntry: $pendingDeletionEntry,
                readingInput: $readingInput,
                candidateInput: $candidateInput,
                isRegistrationVisible: $isRegistrationVisible,
                scrollIndexTitle: $scrollIndexTitle,
                isScrollIndexVisible: $isScrollIndexVisible
            )

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Button {
                        isReimportConfirmationPresented = true
                    } label: {
                        Text("初期語彙再投入")
                            .font(.footnote)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .confirmationDialog(
                        "初期追加語彙を再投入しますか?",
                        isPresented: $isReimportConfirmationPresented,
                        titleVisibility: .visible
                    ) {
                        Button("再投入する") {
                            onReimportInitialEntries()
                        }
                        Button("キャンセル", role: .cancel) {}
                    } message: {
                        Text("現在の追加語彙を残したまま、初期追加語彙を再投入します。")
                    }

                    UserRegisteredVocabularyCopyButton(userRegisteredEntries: userRegisteredEntries)

                    // [自分の登録だけ]がオンのときは、[全削除]の代わりに自分で登録したものだけを消すボタンを出す(4245、ユーザ指定)。
                    // 一覧が自分の登録だけになっているのに [全削除] が最初から入っている語まで消すと、勘違いして全部消してしまう
                    if showsUserRegisteredOnly {
                        if !userRegisteredEntries.isEmpty {
                            Button(role: .destructive) {
                                isDeleteUserRegisteredConfirmationPresented = true
                            } label: {
                                Text("登録したものを削除")
                                    .font(.footnote)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .confirmationDialog(
                                "自分で登録した追加語彙(\(userRegisteredEntries.count)件)を削除しますか?",
                                isPresented: $isDeleteUserRegisteredConfirmationPresented,
                                titleVisibility: .visible
                            ) {
                                Button("登録したものを削除", role: .destructive) {
                                    onDeleteUserRegistered()
                                }
                                Button("キャンセル", role: .cancel) {}
                            } message: {
                                Text("最初から入っている単語は残ります。この操作は元に戻せません。")
                            }
                        }
                    } else if !entries.isEmpty {
                        Button(role: .destructive) {
                            isDeleteAllConfirmationPresented = true
                        } label: {
                            Text("全削除")
                                .font(.footnote)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .confirmationDialog(
                            "追加語彙をすべて削除しますか?",
                            isPresented: $isDeleteAllConfirmationPresented,
                            titleVisibility: .visible
                        ) {
                            Button("すべて削除", role: .destructive) {
                                onDeleteAll()
                            }
                            Button("キャンセル", role: .cancel) {}
                        } message: {
                            Text("この操作は元に戻せません。")
                        }
                    }
                }
            }

            Text("[コピー]は、自分で登録した単語だけを、[よみ]と[候補]をタブで区切った行にしてクリップボードにコピーします。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text("追加単語はキーボード拡張と共有され、候補の優先順位に反映されます。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .settingsCardStyle()
        .vocabularyDeletionConfirmation(vocabularyName: "追加語彙", pendingEntry: $pendingDeletionEntry, onConfirm: onDeleteEntry)
    }
}

struct LearnedDictionarySettingsSection: View {
    @Binding var entries: [VocabularyEntry]
    @Binding var scrollIndexTitle: String
    @Binding var isScrollIndexVisible: Bool

    let listHeight: CGFloat
    let onDeleteEntry: (VocabularyEntry) -> Void
    let onDeleteAll: () -> Void
    let onResetLearning: () -> Void

    @State private var isDeleteAllConfirmationPresented = false
    @State private var pendingDeletionEntry: VocabularyEntry?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("学習語彙")
                    .font(.headline)

                Text("\(entries.count)件")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer(minLength: 8)
            }

            ScrollIndexBadgeView(
                title: scrollIndexTitle,
                isVisible: isScrollIndexVisible
            )

            if entries.isEmpty {
                Text("学習で蓄積された語彙はありません。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                IndexedVocabularyList(
                    entries: entries,
                    listHeight: listHeight,
                    selectedEntryID: nil,
                    pendingDeletionEntryID: pendingDeletionEntry?.id,
                    onDelete: { entry in pendingDeletionEntry = entry },
                    onSelect: nil,
                    onIndexIndicatorStateChange: scrollIndexIndicatorStateHandler(
                        scrollIndexTitle: $scrollIndexTitle,
                        isScrollIndexVisible: $isScrollIndexVisible
                    )
                )
                .frame(height: listHeight)
            }

            HStack(spacing: 12) {
                Button {
                    onResetLearning()
                } label: {
                    Text("学習リセット")
                        .font(.footnote)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if !entries.isEmpty {
                    Button(role: .destructive) {
                        isDeleteAllConfirmationPresented = true
                    } label: {
                        Text("学習語彙全削除")
                            .font(.footnote)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .confirmationDialog(
                        "学習語彙をすべて削除しますか?",
                        isPresented: $isDeleteAllConfirmationPresented,
                        titleVisibility: .visible
                    ) {
                        Button("すべて削除", role: .destructive) {
                            onDeleteAll()
                        }
                        Button("キャンセル", role: .cancel) {}
                    } message: {
                        Text("この操作は元に戻せません。")
                    }
                }
            }

            Text(
                "学習語彙は確定操作から自動登録された候補です。手動で登録する追加語彙とは別に管理されます。\n"
                    + "学習語彙全削除: 語彙リストは消えるが、学習スコア由来の癖は残る\n"
                    + "学習リセット: 語彙リストも学習スコアも消える(より完全な初期化)\n"
                    + "※ キーボードの『フルアクセスを許可』がOFFだと学習語彙と学習スコアは保存されません。"
            )
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .settingsCardStyle()
        .vocabularyDeletionConfirmation(vocabularyName: "学習語彙", pendingEntry: $pendingDeletionEntry, onConfirm: onDeleteEntry)
    }
}

struct SuppressionDictionarySettingsSection: View {
    @Binding var entries: [VocabularyEntry]
    @Binding var readingInput: String
    @Binding var candidateInput: String
    @Binding var isRegistrationVisible: Bool
    @Binding var scrollIndexTitle: String
    @Binding var isScrollIndexVisible: Bool

    let canAddEntry: Bool
    let listHeight: CGFloat
    let onAddEntry: () -> Void
    let onUpdateEntry: (VocabularyEntry) -> Void
    let onDeleteEntry: (VocabularyEntry) -> Void

    @State private var editingEntry: VocabularyEntry?
    @State private var pendingDeletionEntry: VocabularyEntry?
    // 自分で登録したものだけを出す(追加語彙と同じ。初期設定はオフ)
    @AppStorage(SettingsKeys.suppressionVocabularyShowsUserRegisteredOnly) private var showsUserRegisteredOnly = false

    private var displayedEntries: [VocabularyEntry] {
        showsUserRegisteredOnly ? entries.filter(\.isUserRegistered) : entries
    }

    private var userRegisteredEntries: [VocabularyEntry] {
        entries.filter(\.isUserRegistered)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ReadingVocabularyRegistrationControls(
                vocabularyName: "抑制語彙",
                wordName: "抑制単語",
                candidatePlaceholder: "単語",
                count: displayedEntries.count,
                canAddEntry: canAddEntry,
                editingEntry: $editingEntry,
                readingInput: $readingInput,
                candidateInput: $candidateInput,
                isRegistrationVisible: $isRegistrationVisible,
                onAddEntry: onAddEntry,
                onUpdateEntry: onUpdateEntry
            )

            ScrollIndexBadgeView(
                title: scrollIndexTitle,
                isVisible: isScrollIndexVisible
            )

            Toggle(isOn: $showsUserRegisteredOnly) {
                Text("自分の登録だけ")
                    .font(.footnote)
            }
            .controlSize(.small)

            ReadingVocabularyEntryList(
                entries: displayedEntries,
                emptyText: showsUserRegisteredOnly ? "自分で登録した抑制単語はありません。" : "登録済みの抑制単語はありません。",
                listHeight: listHeight,
                editingEntry: $editingEntry,
                pendingDeletionEntry: $pendingDeletionEntry,
                readingInput: $readingInput,
                candidateInput: $candidateInput,
                isRegistrationVisible: $isRegistrationVisible,
                scrollIndexTitle: $scrollIndexTitle,
                isScrollIndexVisible: $isScrollIndexVisible
            )

            UserRegisteredVocabularyCopyButton(userRegisteredEntries: userRegisteredEntries)

            Text("[コピー]は、自分で登録した単語だけを、[よみ]と[単語]をタブで区切った行にしてクリップボードにコピーします。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text("抑制は『読み+単語』の組み合わせで適用され、同じ単語でも別の読み候補には影響しません。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .settingsCardStyle()
        .vocabularyDeletionConfirmation(vocabularyName: "抑制語彙", pendingEntry: $pendingDeletionEntry, onConfirm: onDeleteEntry)
    }
}

struct ShortcutDictionarySettingsSection: View {
    @Binding var entries: [VocabularyEntry]
    @Binding var candidateInput: String
    @Binding var isRegistrationVisible: Bool
    // [récents en premier](3636): 絵文字/顔文字の確定を一覧の先頭へ足すか。オフなら一覧は[並べ替え]で決めた順のまま
    @Binding var recentsFirst: Bool

    @State private var pendingDeletionEntry: VocabularyEntry?
    // 左へ払って[削除]を出している行。標準の swipeActions は行を左へずらし、短いショートカットが
    // 見えなくなっていた(3597、ユーザー報告)ので、文字は動かさず右端にボタンを出す
    @State private var revealedDeletionEntryID: String?
    @State private var editingEntry: VocabularyEntry?

    let canAddEntry: Bool
    let listHeight: CGFloat
    let onAddEntry: () -> Void
    let onUpdateEntry: (VocabularyEntry) -> Void
    let onDeleteEntry: (VocabularyEntry) -> Void
    let onMoveEntries: (IndexSet, Int) -> Void

    // 並べ替え中(3243): List を編集モードにしてつまみを出す。タップ編集とスワイプ削除は止める
    @State private var isReordering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DictionaryRegistrationHeaderView(
                title: "ショートカット語彙",
                count: entries.count,
                isRegistrationVisible: isRegistrationVisible,
                showAccessibilityLabel: "ショートカット語彙の登録欄を表示",
                hideAccessibilityLabel: "ショートカット語彙の登録欄を閉じる",
                onToggleRegistration: {
                    if isRegistrationVisible {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isRegistrationVisible = false
                        }
                        return
                    }

                    editingEntry = nil
                    candidateInput = ""

                    withAnimation(.easeInOut(duration: 0.2)) {
                        isRegistrationVisible = true
                    }
                }
            )

            if isRegistrationVisible {
                VStack(alignment: .leading, spacing: 8) {
                    DictionaryRegistrationForm(
                        title: editingEntry == nil ? "ショートカット語彙の登録" : "ショートカット語彙の編集",
                        isEditing: editingEntry != nil,
                        canSubmit: canAddEntry,
                        onSubmit: {
                            if let editingEntry {
                                onUpdateEntry(editingEntry)
                            } else {
                                onAddEntry()
                            }
                            editingEntry = nil
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isRegistrationVisible = false
                            }
                        },
                        onCancel: {
                            editingEntry = nil
                            candidateInput = ""
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isRegistrationVisible = false
                            }
                        }
                    ) {
                        DictionaryInputField(placeholder: "候補", text: $candidateInput)

                        HStack(spacing: 6) {
                            Text("よみ")
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            Text("☻(固定)")
                                .foregroundStyle(.secondary)
                        }
                        .font(.footnote)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(AppTheme.controlBackground)
                        )
                    }

                    Text("読みは ☻ で固定されます。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if entries.isEmpty {
                Text("登録済みのショートカット語彙はありません。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                HStack {
                    Text(isReordering ? "つまみをドラッグして並べ替え(順はすぐ保存されます)" : "並びは顔文字パネルの表示順です。絵文字・顔文字を確定すると先頭に足されます。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button(isReordering ? "完了" : "並べ替え") {
                        editingEntry = nil
                        pendingDeletionEntry = nil
                        revealedDeletionEntryID = nil
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isReordering.toggle()
                        }
                    }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.bordered)
                    .accessibilityLabel(isReordering ? "並べ替えを終える" : "ショートカット語彙を並べ替える")
                }
                List {
                    ForEach(entries) { entry in
                        HStack(spacing: 8) {
                            // [削除]が出ている間と確認を待つ間は取り消し線で示す(ユーザー指定 3595・3598)
                            let isMarkedForDeletion = pendingDeletionEntry?.id == entry.id
                                || (revealedDeletionEntryID == entry.id && !isReordering)
                            Text(entry.candidate)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(isMarkedForDeletion ? .secondary : .primary)
                                .strikethrough(isMarkedForDeletion)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if revealedDeletionEntryID == entry.id, !isReordering {
                                Button {
                                    if editingEntry?.id == entry.id {
                                        editingEntry = nil
                                        candidateInput = ""
                                    }
                                    pendingDeletionEntry = entry
                                } label: {
                                    Text("削除")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 3)
                                        .background(Color.red, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(
                                    editingEntry?.id == entry.id
                                        ? Color.accentColor.opacity(0.22)
                                        : AppTheme.listRowBackground
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(
                                            editingEntry?.id == entry.id
                                                ? Color.accentColor.opacity(0.6)
                                                : Color.clear,
                                            lineWidth: 1
                                        )
                                )
                        )
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            guard !isReordering else {
                                return
                            }
                            // [削除]を出している間のタップは、ボタンを引っ込めるだけ
                            if revealedDeletionEntryID != nil {
                                withAnimation(.easeOut(duration: 0.15)) {
                                    revealedDeletionEntryID = nil
                                }
                                return
                            }
                            editingEntry = entry
                            candidateInput = entry.candidate
                            pendingDeletionEntry = nil

                            withAnimation(.easeInOut(duration: 0.2)) {
                                isRegistrationVisible = true
                            }
                        }
                        // 横に払ったときだけ反応する(縦のスクロールは List に任せる)。左で出し、右で引っ込める
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 20)
                                .onEnded { value in
                                    guard !isReordering,
                                        abs(value.translation.width) > abs(value.translation.height) * 1.5 else {
                                        return
                                    }
                                    withAnimation(.easeOut(duration: 0.15)) {
                                        if value.translation.width < -30 {
                                            revealedDeletionEntryID = entry.id
                                        } else if value.translation.width > 30, revealedDeletionEntryID == entry.id {
                                            revealedDeletionEntryID = nil
                                        }
                                    }
                                }
                        )
                    }
                    .onMove(perform: onMoveEntries)
                }
                .environment(\.editMode, .constant(isReordering ? .active : .inactive))
                .listStyle(.plain)
                .environment(\.defaultMinListRowHeight, 30)
                .scrollContentBackground(.hidden)
                .background(Color.clear)
                .frame(height: listHeight)
            }

            Text("ショートカット語彙は顔文字パネルの[ショートカット]カテゴリー(⚡️)に、この一覧の順に並びます。")
                .font(.footnote)
                .foregroundStyle(.secondary)

            Toggle(isOn: $recentsFirst) {
                Text("récents en premier")
            }
            Text("オンの場合、絵文字パネル・顔文字パネルで確定した文字をこの一覧の先頭に自動で足します(最近使ったものほど手前に)。[ショートカット]カテゴリー(⚡️)から選んだものも先頭へ動きます。オフにすると、一覧は[並べ替え]で決めた順のまま変わりません。初期設定は3つともオンです。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .settingsCardStyle()
        .vocabularyDeletionConfirmation(
            vocabularyName: "ショートカット語彙",
            pendingEntry: $pendingDeletionEntry,
            onDismiss: { revealedDeletionEntryID = nil },
            onConfirm: onDeleteEntry
        )
    }
}

struct ReadOnlyDictionarySettingsSection: View {
    let title: String
    let entries: [VocabularyEntry]
    @Binding var scrollIndexTitle: String
    @Binding var isScrollIndexVisible: Bool
    let listHeight: CGFloat
    let emptyMessage: String
    let description: String
    let actionButtonTitle: String?
    let actionButtonLoadingTitle: String?
    let isActionLoading: Bool
    let isActionDisabled: Bool
    let onAction: (() -> Void)?

    init(
        title: String,
        entries: [VocabularyEntry],
        scrollIndexTitle: Binding<String>,
        isScrollIndexVisible: Binding<Bool>,
        listHeight: CGFloat,
        emptyMessage: String,
        description: String,
        actionButtonTitle: String? = nil,
        actionButtonLoadingTitle: String? = nil,
        isActionLoading: Bool = false,
        isActionDisabled: Bool = false,
        onAction: (() -> Void)? = nil
    ) {
        self.title = title
        self.entries = entries
        self._scrollIndexTitle = scrollIndexTitle
        self._isScrollIndexVisible = isScrollIndexVisible
        self.listHeight = listHeight
        self.emptyMessage = emptyMessage
        self.description = description
        self.actionButtonTitle = actionButtonTitle
        self.actionButtonLoadingTitle = actionButtonLoadingTitle
        self.isActionLoading = isActionLoading
        self.isActionDisabled = isActionDisabled
        self.onAction = onAction
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.headline)

                Text("\(entries.count)件")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer(minLength: 8)
            }

            if let onAction,
                let actionButtonTitle {
                Button(action: onAction) {
                    HStack(spacing: 8) {
                        if isActionLoading {
                            ProgressView()
                                .controlSize(.small)
                        }

                        Text(isActionLoading ? (actionButtonLoadingTitle ?? actionButtonTitle) : actionButtonTitle)
                            .font(.subheadline.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isActionDisabled || isActionLoading)
            }

            ScrollIndexBadgeView(
                title: scrollIndexTitle,
                isVisible: isScrollIndexVisible
            )

            if entries.isEmpty {
                Text(emptyMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                IndexedVocabularyList(
                    entries: entries,
                    listHeight: listHeight,
                    selectedEntryID: nil,
                    onDelete: nil,
                    onSelect: nil,
                    onIndexIndicatorStateChange: scrollIndexIndicatorStateHandler(
                        scrollIndexTitle: $scrollIndexTitle,
                        isScrollIndexVisible: $isScrollIndexVisible
                    )
                )
                .frame(height: listHeight)
            }

            Text(description)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .settingsCardStyle()
    }
}

extension View {
    // 語彙を 1 件消す前の確認(文言はショートカット語彙で決めた形。3595)。閉じると pendingEntry は nil に戻る
    func vocabularyDeletionConfirmation(
        vocabularyName: String,
        pendingEntry: Binding<VocabularyEntry?>,
        onDismiss: @escaping () -> Void = {},
        onConfirm: @escaping (VocabularyEntry) -> Void
    ) -> some View {
        alert(
            pendingEntry.wrappedValue.map { "\(vocabularyName)『\($0.candidate)』を削除しますか?" } ?? "",
            isPresented: Binding(
                get: { pendingEntry.wrappedValue != nil },
                set: { isPresented in
                    if !isPresented {
                        pendingEntry.wrappedValue = nil
                        onDismiss()
                    }
                }
            ),
            presenting: pendingEntry.wrappedValue
        ) { entry in
            Button("キャンセル", role: .cancel) {
                pendingEntry.wrappedValue = nil
                onDismiss()
            }

            Button("削除", role: .destructive) {
                onConfirm(entry)
                pendingEntry.wrappedValue = nil
                onDismiss()
            }
        }
    }
}
