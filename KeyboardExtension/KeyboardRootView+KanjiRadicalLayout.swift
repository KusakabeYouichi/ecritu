import SwiftUI
import UIKit
import CoreText

// 漢字1文字ピッカー: 8カテゴリー(偏/旁/冠/脚/垂/繞/構/独立)→ 部首一覧 → 字グリッド。
// 絵文字・記号モードと同じ「上=内容スクロール / 下=カテゴリーバー」の骨格に合わせる(2444)。
extension KeyboardRootView {
    var kanjiRadicalKeyboardView: some View {
        KeyboardRootKanjiRadicalSectionView(
            pickerState: radicalPickerState,
            keyboardRowSpacing: keyboardRowSpacing,
            emojiGridSpacing: emojiGridSpacing,
            compactEmojiKeyHeight: compactEmojiKeyHeight,
            mainFlickKeyHeight: mainFlickKeyHeight,
            fourRowAlignedTopContentHeight: fourRowAlignedTopContentHeight,
            fourRowAlignedClusterHeight: fourRowAlignedClusterHeight,
            keyRepeatInitialDelay: keyRepeatInitialDelay,
            keyRepeatInterval: keyRepeatInterval,
            strokeChoices: radicalStrokeChoices,
            onLookupEntries: onLookupRadicalEntries,
            onCommitCharacter: { character in
                // タップ=確定してかなモードへ戻る(履歴には足さない)
                inputState.commitRadicalCharacter(character, onTextInput: onTextInput)
            },
            onSwitchToKana: { switchInputMode(.kana) },
            onSelectModePalette: { _ = selectModePalette($0) },
            paletteColumnCount: modePaletteColumnCount,
            radicalColumnCount: panelGridColumnCount(.radicals, phone: 7),
            characterColumnCount: panelGridColumnCount(.kanjiCharacters, phone: 9),
            returnKeyWidth: modePanelReturnKeyWidth,
            deleteKeyWidth: modePanelDeleteKeyWidth,
            onDeleteBackward: onDeleteBackward,
            onAdvanceKeyboard: showsNextKeyboardKey ? onAdvanceKeyboard : nil,
            readingKanaPad: AnyView(searchKanaPad(
                onAppend: { radicalPickerState.appendReadingKana($0) },
                onPostModifier: { radicalPickerState.applyReadingPostModifier() },
                onDelete: { radicalPickerState.deleteReadingCharacter() },
                onClear: { radicalPickerState.clearReadingQuery() }
            ))
        )
        // 読みの索引はコントローラ側のストアにあるのでクロージャで渡す(4185)
        .onAppear { radicalPickerState.lookupReading = onLookupKanjiReading }
        .modifier(KeyboardScrollEdgeEffectHiddenModifier())
        // 枠に収まらないときだけ縮める(定義箇所のコメント参照。3170)
        .modifier(KeyboardPanelFitsProposedHeightModifier())
    }
}

/// 字グリッドと部首グリッド(UICollectionView)で共通の下ごしらえ(3829)
@MainActor
private enum RadicalGridSupport {
    // 縦スクロールの格子。セルの登録と dataSource/delegate は呼び元で付ける
    static func makeVerticalGridView(itemSpacing: CGFloat) -> UICollectionView {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .vertical
        layout.minimumInteritemSpacing = itemSpacing
        layout.minimumLineSpacing = itemSpacing
        layout.sectionInset = UIEdgeInsets(top: 2, left: 0, bottom: 2, right: 0)
        // 幅が変わったらセルの大きさを測り直す(定義コメント参照。4010)
        let view = WidthTrackingGridCollectionView(frame: .zero, collectionViewLayout: layout)
        view.backgroundColor = .clear
        view.showsVerticalScrollIndicator = false
        view.showsHorizontalScrollIndicator = false
        view.alwaysBounceVertical = true
        view.delaysContentTouches = false
        hideScrollEdgeEffects(view)
        return view
    }

    // 列数で横幅を等分したセルの大きさ
    static func itemSize(in collectionView: UICollectionView, columnCount: Int, itemSpacing: CGFloat, itemHeight: CGFloat) -> CGSize {
        let columns = max(1, columnCount)
        let available = collectionView.bounds.width - itemSpacing * CGFloat(columns - 1)
        let width = floor(max(1, available / CGFloat(columns)))
        return CGSize(width: width, height: itemHeight)
    }

    // 押している間だけ少し縮める
    static func animatePress(of contentView: UIView, pressed: Bool) {
        UIView.animate(withDuration: 0.08, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            contentView.transform = pressed ? CGAffineTransform(scaleX: 0.94, y: 0.94) : .identity
        }
    }

    static func roundedFont(size: CGFloat, weight: UIFont.Weight) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        if let descriptor = base.fontDescriptor.withDesign(.rounded) {
            return UIFont(descriptor: descriptor, size: size)
        }
        return base
    }
}

// 字グリッド(2783): SwiftUI の LazyVGrid から UICollectionView+UILabel(セル再利用)へ。
// 実機実測(2782)で部首1つの一覧を約30秒スクロールすると used +16.6MB、退出後も +9.7MB が残った。
// 内訳は明朝グリフキャッシュ約5MB(上限付きで頭打ち)+ SwiftUI 側約10MB(LazyVGrid が生成した
// セル/AttributeGraph を閉じるまで保持)。絵文字パネル(EmojiGridCollectionView 2633)と同じ処方で
// 同時生存のセルを画面分に固定する。描画倍率は落とさない(ぼやける。ユーザ指定)。
// タップ=確定、0.35秒の長押し=字典風の吹き出し(読み/U+XXXX/区点)。長押し成立後は離しても確定しない。
struct KanjiCharacterGridCollectionView: UIViewRepresentable {
    typealias Item = (id: String, kind: KanjiCharacterListItem)

    let items: [Item]
    let columnCount: Int
    let itemSpacing: CGFloat
    let itemHeight: CGFloat
    /// 部首の切替検知(変わったら先頭へスクロール)
    let formKey: String
    let onCommit: (String) -> Void

    // 別フォントで描かれる字の色。薄いブルー系。ライト/ダークで明度を入れ替えて、
    // どちらの背景でも読める濃さにする(2485)
    static let fallbackGlyphColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.58, green: 0.76, blue: 1.0, alpha: 1.0)
            : UIColor(red: 0.32, green: 0.52, blue: 0.88, alpha: 1.0)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UICollectionView {
        let view = RadicalGridSupport.makeVerticalGridView(itemSpacing: itemSpacing)
        view.register(KanjiCharacterGridCell.self, forCellWithReuseIdentifier: KanjiCharacterGridCell.reuseIdentifier)
        view.register(KanjiTotalStrokeMarkerGridCell.self, forCellWithReuseIdentifier: KanjiTotalStrokeMarkerGridCell.reuseIdentifier)
        view.dataSource = context.coordinator
        view.delegate = context.coordinator
        context.coordinator.parent = self
        let longPress = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleLongPress(_:)))
        longPress.minimumPressDuration = 0.35
        longPress.cancelsTouchesInView = false
        view.addGestureRecognizer(longPress)
        return view
    }

    func updateUIView(_ uiView: UICollectionView, context: Context) {
        let coordinator = context.coordinator
        let formChanged = coordinator.parent.formKey != formKey
        let itemsChanged = coordinator.parent.items.count != items.count || formChanged
        let columnCountChanged = coordinator.parent.columnCount != columnCount
        coordinator.parent = self
        if columnCountChanged {
            uiView.collectionViewLayout.invalidateLayout()
        }
        if let layout = uiView.collectionViewLayout as? UICollectionViewFlowLayout {
            layout.minimumInteritemSpacing = itemSpacing
            layout.minimumLineSpacing = itemSpacing
        }
        if itemsChanged {
            coordinator.hideBubble()
            uiView.reloadData()
            if formChanged {
                uiView.setContentOffset(.zero, animated: false)
            }
        }
    }

    final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
        var parent: KanjiCharacterGridCollectionView
        private weak var bubble: UIView?
        // 長押しが成立したタッチでは離しても確定しない(旧 didTriggerLongPress)
        private var didTriggerLongPress = false

        init(parent: KanjiCharacterGridCollectionView) {
            self.parent = parent
        }

        func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
            parent.items.count
        }

        func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            switch parent.items[indexPath.item].kind {
            case .totalStrokeMarker(let strokes):
                let cell = collectionView.dequeueReusableCell(
                    withReuseIdentifier: KanjiTotalStrokeMarkerGridCell.reuseIdentifier, for: indexPath
                )
                (cell as? KanjiTotalStrokeMarkerGridCell)?.configure(strokes: strokes)
                return cell
            case .character(let entry):
                let cell = collectionView.dequeueReusableCell(
                    withReuseIdentifier: KanjiCharacterGridCell.reuseIdentifier, for: indexPath
                )
                (cell as? KanjiCharacterGridCell)?.configure(entry: entry)
                return cell
            }
        }

        func collectionView(
            _ collectionView: UICollectionView,
            layout collectionViewLayout: UICollectionViewLayout,
            sizeForItemAt indexPath: IndexPath
        ) -> CGSize {
            RadicalGridSupport.itemSize(
                in: collectionView,
                columnCount: parent.columnCount,
                itemSpacing: parent.itemSpacing,
                itemHeight: parent.itemHeight
            )
        }

        func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
            if case .character = parent.items[indexPath.item].kind {
                return true
            }
            return false
        }

        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            if didTriggerLongPress {
                didTriggerLongPress = false
                return
            }
            if case .character(let entry) = parent.items[indexPath.item].kind {
                parent.onCommit(entry.character)
            }
        }

        func collectionView(_ collectionView: UICollectionView, didUnhighlightItemAt indexPath: IndexPath) {
            // 指が離れた/スクロールで押下が取り消された
            hideBubble()
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            hideBubble()
        }

        @objc func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            guard let collectionView = recognizer.view as? UICollectionView else { return }
            switch recognizer.state {
            case .began:
                let point = recognizer.location(in: collectionView)
                guard let indexPath = collectionView.indexPathForItem(at: point),
                    case .character(let entry) = parent.items[indexPath.item].kind,
                    let cell = collectionView.cellForItem(at: indexPath) else {
                    return
                }
                didTriggerLongPress = true
                showBubble(for: entry, above: cell, in: collectionView)
            case .ended, .cancelled, .failed:
                hideBubble()
                // 長押し中に離した場合、didSelect は来ないことがあるのでフラグは次のタップ開始で戻す
                DispatchQueue.main.async { [weak self] in self?.didTriggerLongPress = false }
            default:
                break
            }
        }

        // 字典風の吹き出し(旧 KanjiInspectBubble と同じ寸法・配置規則)。可視領域の座標で置く
        private func showBubble(for entry: KanjiRadicalFileIndex.Entry, above cell: UIView, in host: UICollectionView) {
            hideBubble()
            let visibleSize = host.bounds.size
            let cellFrameInContent = cell.convert(cell.bounds, to: host)
            let keyFrameVisible = cellFrameInContent.offsetBy(dx: -host.contentOffset.x, dy: -host.contentOffset.y)
            let origin = KanjiInspectBubble.placement(forKey: keyFrameVisible, in: visibleSize)

            // 影は layer の影を使わず、ぼかした図形の画像を下に敷く(KeyboardKeyComponents.swift の keyboardSoftShadow と
            // 同じ考え方。3359)。吹き出しを包む外枠に影の画像と本体を重ねる
            let pad = Self.bubbleShadowPadding
            let wrapper = UIView(frame: CGRect(
                x: origin.x + host.contentOffset.x - pad,
                y: origin.y + host.contentOffset.y - pad,
                width: KanjiInspectBubble.bubbleWidth + pad * 2,
                height: KanjiInspectBubble.bubbleHeight + pad * 2
            ))
            wrapper.isUserInteractionEnabled = false
            let shadow = UIImageView(image: Self.bubbleShadowImage)
            shadow.frame = wrapper.bounds
            wrapper.addSubview(shadow)

            let container = UIView(frame: CGRect(
                x: pad,
                y: pad,
                width: KanjiInspectBubble.bubbleWidth,
                height: KanjiInspectBubble.bubbleHeight
            ))
            container.backgroundColor = UIColor.black.withAlphaComponent(0.86)
            container.layer.cornerRadius = 8
            container.layer.cornerCurve = .continuous
            container.isUserInteractionEnabled = false

            let readings = UILabel()
            readings.text = KanjiInspectBubble.readingsDisplayText(for: entry.readings)
            readings.font = RadicalGridSupport.roundedFont(size: 12, weight: .bold)
            readings.textColor = .white
            readings.textAlignment = .center
            readings.numberOfLines = 2
            readings.adjustsFontSizeToFitWidth = true
            readings.minimumScaleFactor = 0.7
            let code = UILabel()
            let codePoint = entry.character.unicodeScalars.first.map { String(format: "U+%04X", $0.value) } ?? "—"
            code.text = "\(codePoint)  区点 \(entry.kuten)"
            code.font = RadicalGridSupport.roundedFont(size: 10.5, weight: .medium)
            code.textColor = UIColor.white.withAlphaComponent(0.82)
            code.textAlignment = .center
            code.adjustsFontSizeToFitWidth = true
            code.minimumScaleFactor = 0.8
            let inner = KanjiInspectBubble.bubbleWidth - 20
            readings.frame = CGRect(x: 10, y: 5, width: inner, height: 22)
            code.frame = CGRect(x: 10, y: 28, width: inner, height: 13)
            container.addSubview(readings)
            container.addSubview(code)
            wrapper.addSubview(container)
            host.addSubview(wrapper)
            bubble = wrapper
        }

        // 吹き出しの影(黒 25%・ぼかし 6pt・下へ 2pt。以前の layer の影と同じ値)。寸法が固定なので 1 枚だけ作って使い回し、
        // 出すたびに画像が増えることは無い。ぼけた影なので 1x で描いて引き伸ばしても見た目は変わらない(約 56KB)
        private static let bubbleShadowPadding: CGFloat = 14
        private static let bubbleShadowImage: UIImage = {
            let pad = bubbleShadowPadding
            let size = CGSize(width: KanjiInspectBubble.bubbleWidth + pad * 2, height: KanjiInspectBubble.bubbleHeight + pad * 2)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = false
            return UIGraphicsImageRenderer(size: size, format: format).image { context in
                // 図形は画面の外に描き、影だけを内側へずらして残す(図形そのものは写らない)
                let away: CGFloat = 10_000
                let shape = UIBezierPath(
                    roundedRect: CGRect(x: pad - away, y: pad, width: KanjiInspectBubble.bubbleWidth, height: KanjiInspectBubble.bubbleHeight),
                    cornerRadius: 8
                )
                context.cgContext.setShadow(
                    offset: CGSize(width: away, height: 2),
                    blur: 12,
                    color: UIColor.black.withAlphaComponent(0.25).cgColor
                )
                UIColor.black.setFill()
                shape.fill()
            }
        }()

        func hideBubble() {
            bubble?.removeFromSuperview()
            bubble = nil
        }
    }
}

final class KanjiCharacterGridCell: UICollectionViewCell {
    static let reuseIdentifier = "KanjiCharacterGridCell"
    private let label = UILabel()
    private static let minchoFont = UIFont(name: "HiraMinProN-W3", size: 22) ?? UIFont.systemFont(ofSize: 22)

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .systemBackground
        contentView.layer.cornerRadius = 6
        contentView.layer.cornerCurve = .continuous
        label.font = Self.minchoFont
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.7
        label.isAccessibilityElement = false
        contentView.addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = contentView.bounds
    }

    // ヒラギノ明朝にグリフが無い字(実機では PingFang 等で描かれる)は色を変えて区別する。
    // 判定は表示中のセルぶんだけ実行するのでデータに印は持たせない(2445)
    func configure(entry: KanjiRadicalFileIndex.Entry) {
        label.text = entry.character
        label.textColor = KanjiGlyphAvailability.hasMinchoGlyph(for: entry.character)
            ? .label
            : KanjiCharacterGridCollectionView.fallbackGlyphColor
        accessibilityLabel = "\(entry.character) \(entry.readings)"
    }

    override var isHighlighted: Bool {
        didSet {
            RadicalGridSupport.animatePress(of: contentView, pressed: isHighlighted)
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        contentView.transform = .identity
    }
}

// 総画数の区切り(タップできない)。カプセル+輪郭線+「総N画」(2483/2488)
final class KanjiTotalStrokeMarkerGridCell: UICollectionViewCell {
    static let reuseIdentifier = "KanjiTotalStrokeMarkerGridCell"
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .tertiarySystemFill
        contentView.layer.borderColor = UIColor.separator.cgColor
        contentView.layer.borderWidth = 1
        label.font = RadicalGridSupport.roundedFont(size: 12, weight: .semibold)
        label.textColor = UIColor.label.withAlphaComponent(0.7)
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        contentView.addSubview(label)
        isAccessibilityElement = true
        // 外観(ライト/ダーク)が変わったら輪郭線の色を引き直す。traitCollectionDidChange は iOS 17 で非推奨(3685)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell: KanjiTotalStrokeMarkerGridCell, _) in
            cell.contentView.layer.borderColor = UIColor.separator.cgColor
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = contentView.bounds.insetBy(dx: 2, dy: 0)
        contentView.layer.cornerRadius = contentView.bounds.height / 2
    }

    func configure(strokes: Int) {
        label.text = "総\(strokes)画"
        accessibilityLabel = "総画数\(strokes)画"
    }
}

// 字のロングタップで出す字典風ポップアップ(読み / U+XXXX / JIS X 0208区点)の寸法・配置規則。
// 描画は KanjiCharacterGridCollectionView の Coordinator(UIKit)が行う(2783)。位置はキーの矩形から
// 決め、上に出す余地が無い最上段では指に隠れないよう横へ逃がす。左右上下ともスクロール領域内に
// クランプするので見切れない(2481、2490でキー矩形基準に変更)。SwiftUI での描画は使われていなかったので外し、
// 寸法と規則だけの名前空間にした(3829)
enum KanjiInspectBubble {
    static let bubbleWidth: CGFloat = 176
    // 2行(読み+コード)+上下パディングの見込み。配置計算にだけ使う
    static let bubbleHeight: CGFloat = 46
    private static let gap: CGFloat = 6
    private static let margin: CGFloat = 4

    // 音読み(カタカナ)と訓読み(ひらがな)の境目に / を入れる。索引は音→訓の順で並ぶ。
    // 片方しか無い字(コウ だけ/さんずい だけ)はスラッシュを付けない(2491)。
    static func readingsDisplayText(for readings: String) -> String {
        var onReadings: [String] = []
        var kunReadings: [String] = []
        for token in readings.split(separator: " ").map(String.init) {
            let isKatakana = token.unicodeScalars.allSatisfy {
                (0x30A1...0x30F6).contains($0.value) || $0.value == 0x30FC
            }
            if isKatakana {
                onReadings.append(token)
            } else {
                kunReadings.append(token)
            }
        }
        guard !onReadings.isEmpty, !kunReadings.isEmpty else {
            return readings
        }
        return onReadings.joined(separator: " ") + " / " + kunReadings.joined(separator: " ")
    }

    // 吹き出し左上の位置(セクション座標)。キーの上に出せなければ横、はみ出しはクランプ。
    static func placement(forKey keyFrame: CGRect, in size: CGSize) -> CGPoint {
        func clampedX(_ x: CGFloat) -> CGFloat {
            min(max(x, margin), max(margin, size.width - bubbleWidth - margin))
        }
        func clampedY(_ y: CGFloat) -> CGFloat {
            min(max(y, margin), max(margin, size.height - bubbleHeight - margin))
        }
        let above = keyFrame.minY - gap - bubbleHeight
        if above >= margin {
            return CGPoint(x: clampedX(keyFrame.midX - bubbleWidth / 2), y: above)
        }
        // 最上段: 指はキーの上にあるので、広い側(キーが左半分なら右、右半分なら左)へ逃がす
        let sideX = keyFrame.midX <= size.width / 2
            ? keyFrame.maxX + gap
            : keyFrame.minX - gap - bubbleWidth
        return CGPoint(x: clampedX(sideX), y: clampedY(keyFrame.minY))
    }
}

// カテゴリータブ。塗りの位置で「漢字の枠のどこを占める部首か」を示す。
struct RadicalCategoryKeyButton: View {
    let category: RadicalPositionCategory
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color(.systemBackground) : Color.clear)
                RadicalPositionIcon(category: category)
                    // 選んでいない分類は黒を半ば透かして地の色を通す(真っ黒は目にきつい。4186、ユーザ指定)
                    .fill(isSelected ? Color.accentColor : Color(.label).opacity(0.4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .stroke(Color(.tertiaryLabel), lineWidth: 1)
                            .padding(3)
                    )
                    .frame(width: 24, height: 24)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(category.accessibilityLabel)
    }
}

// 部首の一覧(約 600 セル)を UICollectionView で描く(3193)。SwiftUI の LazyVGrid は
// 実体化したセルを画面を閉じるまで保持し、描いたグリフごとにシステムのキャッシュが積み上がる
// (絵文字の格子 2668 で 601 枚 = 27.3MB を実測。字の格子は 2783 で移行済み)。実機の
// メモリ警告時の内訳でも、辞書キャッシュは空なのに UI 側で 39MB 生きていた(3192 のログ)。
// 最後に残っていたこの一覧もセル再利用へ移す
struct RadicalFormGridCollectionView: UIViewRepresentable {
    typealias Item = (id: String, kind: RadicalListItem)

    let items: [Item]
    let columnCount: Int
    let itemSpacing: CGFloat
    let itemHeight: CGFloat
    let strokeChoices: RadicalStrokeChoices
    // 中身が変わったことを知らせる鍵(分類・読みの絞り込み。件数が同じでも並びが替わるので。4185)
    var contentKey: String = ""
    let onSelect: (RadicalForm) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UICollectionView {
        let view = RadicalGridSupport.makeVerticalGridView(itemSpacing: itemSpacing)
        view.register(RadicalFormGridCell.self, forCellWithReuseIdentifier: RadicalFormGridCell.reuseIdentifier)
        view.register(
            RadicalStrokeMarkerGridCell.self,
            forCellWithReuseIdentifier: RadicalStrokeMarkerGridCell.reuseIdentifier
        )
        view.dataSource = context.coordinator
        view.delegate = context.coordinator
        context.coordinator.parent = self
        return view
    }

    func updateUIView(_ uiView: UICollectionView, context: Context) {
        let coordinator = context.coordinator
        let itemsChanged = coordinator.parent.items.count != items.count
            || coordinator.parent.strokeChoices != strokeChoices
            || coordinator.parent.contentKey != contentKey
        let columnCountChanged = coordinator.parent.columnCount != columnCount
        coordinator.parent = self
        if columnCountChanged {
            uiView.collectionViewLayout.invalidateLayout()
        }
        if let layout = uiView.collectionViewLayout as? UICollectionViewFlowLayout {
            layout.minimumInteritemSpacing = itemSpacing
            layout.minimumLineSpacing = itemSpacing
        }
        if itemsChanged {
            uiView.reloadData()
        }
    }

    final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
        var parent: RadicalFormGridCollectionView

        init(parent: RadicalFormGridCollectionView) {
            self.parent = parent
        }

        func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
            parent.items.count
        }

        func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            switch parent.items[indexPath.item].kind {
            case .strokeMarker(let strokes):
                let cell = collectionView.dequeueReusableCell(
                    withReuseIdentifier: RadicalStrokeMarkerGridCell.reuseIdentifier, for: indexPath
                )
                (cell as? RadicalStrokeMarkerGridCell)?.configure(strokes: strokes)
                return cell
            case .form(let form):
                let cell = collectionView.dequeueReusableCell(
                    withReuseIdentifier: RadicalFormGridCell.reuseIdentifier, for: indexPath
                )
                (cell as? RadicalFormGridCell)?.configure(
                    displayForm: form.displayForm(choices: parent.strokeChoices),
                    name: form.name
                )
                return cell
            }
        }

        func collectionView(
            _ collectionView: UICollectionView,
            layout collectionViewLayout: UICollectionViewLayout,
            sizeForItemAt indexPath: IndexPath
        ) -> CGSize {
            RadicalGridSupport.itemSize(
                in: collectionView,
                columnCount: parent.columnCount,
                itemSpacing: parent.itemSpacing,
                itemHeight: parent.itemHeight
            )
        }

        func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
            if case .form = parent.items[indexPath.item].kind {
                return true
            }
            return false
        }

        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            if case .form(let form) = parent.items[indexPath.item].kind {
                parent.onSelect(form)
            }
        }
    }
}

// 部首キーのセル(字形+読み)。SwiftUI 版の RadicalFormKeyButton(3829 で削除)と同じ見た目(3193)
final class RadicalFormGridCell: UICollectionViewCell {
    static let reuseIdentifier = "RadicalFormGridCell"
    private let glyphLabel = UILabel()
    private let nameLabel = UILabel()
    private static let minchoFont = UIFont(name: "HiraMinProN-W3", size: 22) ?? UIFont.systemFont(ofSize: 22)

    // 部首を選ぶ側のキーの地。字を選ぶ側(白地)と見分けるため、淡い青みの不透明な色にする(4183、ユーザ指定)
    static let radicalKeyBackgroundColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.16, green: 0.19, blue: 0.25, alpha: 1.0)
            : UIColor(red: 0.91, green: 0.94, blue: 1.0, alpha: 1.0)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = Self.radicalKeyBackgroundColor
        contentView.layer.cornerRadius = 6
        contentView.layer.cornerCurve = .continuous
        glyphLabel.font = Self.minchoFont
        glyphLabel.textAlignment = .center
        glyphLabel.adjustsFontSizeToFitWidth = true
        glyphLabel.minimumScaleFactor = 0.6
        glyphLabel.isAccessibilityElement = false
        nameLabel.font = UIFont.systemFont(ofSize: 9)
        nameLabel.textColor = .secondaryLabel
        nameLabel.textAlignment = .center
        nameLabel.adjustsFontSizeToFitWidth = true
        nameLabel.minimumScaleFactor = 0.7
        nameLabel.isAccessibilityElement = false
        contentView.addSubview(glyphLabel)
        contentView.addSubview(nameLabel)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let nameHeight: CGFloat = 11
        glyphLabel.frame = CGRect(
            x: 0,
            y: 0,
            width: contentView.bounds.width,
            height: max(0, contentView.bounds.height - nameHeight)
        )
        nameLabel.frame = CGRect(
            x: 2,
            y: contentView.bounds.height - nameHeight,
            width: max(0, contentView.bounds.width - 4),
            height: nameHeight
        )
    }

    func configure(displayForm: String, name: String) {
        glyphLabel.text = displayForm
        nameLabel.text = name
        accessibilityLabel = "\(displayForm) \(name)"
    }

    override var isHighlighted: Bool {
        didSet {
            RadicalGridSupport.animatePress(of: contentView, pressed: isHighlighted)
        }
    }
}

// 画数の区切り(タップできない)。字を選ぶ側の 総N画(透けるカプセル)と見分けるため、不透明な灰色の地に白い字(4183、ユーザ指定)
final class RadicalStrokeMarkerGridCell: UICollectionViewCell {
    static let reuseIdentifier = "RadicalStrokeMarkerGridCell"
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .systemGray
        contentView.layer.cornerRadius = 6
        contentView.layer.cornerCurve = .continuous
        label.font = RadicalGridSupport.roundedFont(size: 13, weight: .semibold)
        label.textColor = .white
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.7
        contentView.addSubview(label)
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = contentView.bounds.insetBy(dx: 2, dy: 0)
    }

    func configure(strokes: Int) {
        label.text = "\(strokes)画"
        accessibilityLabel = "\(strokes)画の部首"
    }
}

struct KeyboardRootKanjiRadicalSectionView: View {
    let pickerState: RadicalPickerState
    let keyboardRowSpacing: CGFloat
    let emojiGridSpacing: CGFloat
    let compactEmojiKeyHeight: CGFloat
    let mainFlickKeyHeight: CGFloat
    let fourRowAlignedTopContentHeight: CGFloat
    let fourRowAlignedClusterHeight: CGFloat
    let keyRepeatInitialDelay: TimeInterval
    let keyRepeatInterval: TimeInterval
    let strokeChoices: RadicalStrokeChoices
    let onLookupEntries: (Int) -> [KanjiRadicalFileIndex.Entry]
    let onCommitCharacter: (String) -> Void
    let onSwitchToKana: () -> Void
    // あい の長押しで出す面選択のパレット(3124)
    let onSelectModePalette: (String) -> Void
    // 横画面は 2 列に折る(3171)
    var paletteColumnCount: Int = 1
    // 一覧の列数(部首・字)。iPad では詰めて並べる(4010)
    var radicalColumnCount: Int = 7
    var characterColumnCount: Int = 9
    // 下段バーの端のキー幅(3189)
    var returnKeyWidth: CGFloat = 56
    var deleteKeyWidth: CGFloat = 56
    let onDeleteBackward: () -> Void
    var onAdvanceKeyboard: (() -> Void)? = nil

    // 読みを打つ かな のキー(顔文字の検索と同じ 3×3+わ のサブセット。4185)。読みの欄にフォーカスがあるときだけ左に出す
    var readingKanaPad: AnyView = AnyView(EmptyView())

    private var forms: [RadicalForm] {
        guard pickerState.isReadingActive else {
            return KanjiRadicalCatalog.forms(in: pickerState.selectedCategory, choices: strokeChoices)
        }
        return RadicalPickerListing.readingFilteredForms(
            category: pickerState.isReadingScopeAllCategories ? nil : pickerState.selectedCategory,
            choices: strokeChoices,
            matchedRadicals: pickerState.matchedRadicals
        )
    }

    private func characterEntries(for form: RadicalForm) -> [KanjiRadicalFileIndex.Entry] {
        let entries = onLookupEntries(form.radical)
        guard pickerState.isReadingActive else {
            return entries
        }
        let matched = pickerState.matchedCharacters
        return entries.filter { matched.contains($0.character) }
    }

    private var radicalListKey: String {
        "\(pickerState.isReadingScopeAllCategories ? "all" : pickerState.selectedCategory.rawValue)|\(pickerState.readingQuery)"
    }

    private var showsReadingKanaPad: Bool {
        pickerState.isReadingFieldFocused && pickerState.selectedForm == nil
    }

    var body: some View {
        VStack(spacing: keyboardRowSpacing) {
            if let form = pickerState.selectedForm {
                // 戻るはヘッダー(◀ 偏 › 氵(さんずい))が担う。行内にパンくずは置かない。
                // 字グリッドは UICollectionView(セル再利用。吹き出しもその中で描く。2783)
                KanjiCharacterGridCollectionView(
                    items: RadicalPickerListing.characterListItems(entries: characterEntries(for: form)),
                    columnCount: characterColumnCount,
                    itemSpacing: emojiGridSpacing,
                    itemHeight: compactEmojiKeyHeight,
                    formKey: form.id + "|" + pickerState.readingQuery,
                    onCommit: onCommitCharacter
                )
                .frame(height: fourRowAlignedTopContentHeight)
            } else if showsReadingKanaPad {
                GeometryReader { geometry in
                    let padWidth = floor((geometry.size.width - keyboardRowSpacing) * 0.5)
                    let listWidth = max(0, geometry.size.width - keyboardRowSpacing - padWidth)
                    HStack(alignment: .top, spacing: keyboardRowSpacing) {
                        readingKanaPad
                            .frame(width: padWidth)
                        radicalList(columnCount: max(3, radicalColumnCount / 2))
                            .frame(width: listWidth)
                    }
                }
                .frame(height: fourRowAlignedTopContentHeight)
            } else {
                radicalList(columnCount: radicalColumnCount)
                    .frame(height: fourRowAlignedTopContentHeight)
            }

            HStack(spacing: keyboardRowSpacing) {
                ModePanelLeadingKeys(
                    returnKeyWidth: returnKeyWidth,
                    paletteColumnCount: paletteColumnCount,
                    height: mainFlickKeyHeight,
                    onReturn: onSwitchToKana,
                    onSelectCandidate: onSelectModePalette,
                    onAdvanceKeyboard: onAdvanceKeyboard
                )

                ForEach(RadicalPositionCategory.allCases) { category in
                    RadicalCategoryKeyButton(
                        category: category,
                        // 読みで分類を問わず探しているあいだは、どの分類も選んでいない見た目にする(4185)
                        isSelected: pickerState.selectedCategory == category
                            && !(pickerState.isReadingActive && pickerState.isReadingScopeAllCategories)
                    ) {
                        pickerState.selectCategory(category)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: mainFlickKeyHeight)
                }

                // ほかの面(絵文字・記号)の削除キーと同じ(3834、ユーザ指定。以前は長押しで連続せず、アイコンが小さく、読み上げ名も無かった)。
                // かな のキーを出しているあいだは隠す(読みはかなのキーの削除で消す。顔文字の検索と同じ。4185)
                if !showsReadingKanaPad {
                    ActionKeyButton.panelDeleteKey(
                        fixedWidth: deleteKeyWidth,
                        repeatInitialDelay: keyRepeatInitialDelay,
                        repeatInterval: keyRepeatInterval,
                        action: onDeleteBackward
                    )
                    .frame(height: mainFlickKeyHeight)
                }
            }
        }
        .frame(height: fourRowAlignedClusterHeight, alignment: .top)
    }

    // 部首の一覧もセル再利用へ(定義箇所のコメント参照。3193)。読みで絞って 1 つも無いときは案内を出す
    @ViewBuilder
    private func radicalList(columnCount: Int) -> some View {
        let currentForms = forms
        if pickerState.isReadingActive, currentForms.isEmpty {
            Text("この読みの字はありません")
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(Color(.secondaryLabel))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            RadicalFormGridCollectionView(
                items: RadicalPickerListing.radicalListItems(forms: currentForms, strokeChoices: strokeChoices),
                columnCount: columnCount,
                itemSpacing: emojiGridSpacing,
                itemHeight: compactEmojiKeyHeight,
                strokeChoices: strokeChoices,
                contentKey: radicalListKey,
                onSelect: { form in pickerState.selectForm(form) }
            )
        }
    }
}

// 字形の有無(描画の関心事なので UI 層に置く。2858 で KanaKanjiStore から移動)。
// 表示中のセルぶんだけ「ヒラギノ明朝にグリフがあるか」を判定する。無い字は CoreText の
// フォールバック(PingFang 等)で描かれるため、色を変えて区別する。
// 1 画面 100 字程度の問い合わせなので事前計算もデータ側の印も持たない(2443)。
enum KanjiGlyphAvailability {
    static func hasMinchoGlyph(for character: String, fontName: String = "HiraMinProN-W3") -> Bool {
        guard !character.isEmpty else {
            return false
        }

        let font = CTFontCreateWithName(fontName as CFString, 16, nil)
        var chars = Array(character.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: chars.count)

        guard CTFontGetGlyphsForCharacters(font, &chars, &glyphs, chars.count) else {
            return false
        }

        return glyphs.allSatisfy { $0 != 0 }
    }
}
