# App Store 提出用メタデータ(écritu)

作成: 2026-09-01、検証 2026-10-04(審査ノート・輸出コンプライアンス・キーワードの字数を更新。審査ノートとスクリーンショットは ASC にも反映済み)、2026-10-25(説明文を全10章・音楽記号に、審査ノートの連絡先の項目を実装に合わせて更新。説明文・審査ノートとも ASC に API で反映済み)。2026-11-09(『同じことを毎回選ばされない』の段落をプロモーションテキストへ移して App Store のページの 1 段落めにし(170 字に収めるため「iPhone 用の」を外した)、元のプロモーションテキストの中身を説明文の 1 段落めにした。ユーザ指定)。文字数制限を検証済み。ASCの入力欄にそのまま貼り付け可。

## アプリ名(30字以内)

écritu 日本語フリックキーボード

## サブタイトル(30字以内・現在28字)

えくりちゅ - サン・ストレスな日本語フリックキーボード

## プロモーションテキスト(170字以内・随時変更可)

écritu (えくりちゅ)は、『同じことを毎回選ばされない』ことを第一義に設計された日本語フリック入力キーボードです。『?』を打つたびに『?』『⁉』『¿』から選ぶ、句読点や括弧を打つたびに確定する、などの操作を無くしました。記号や数字やラテン文字に未確定の状態はなく、打った瞬間にいつも同じ形で入るので、選ぶ場面そのものがありません。

## キーワード(100字以内・現在87字)

エクリチュ,キーボード,フリック,日本語入力,かな,IM,連文節,変換,絵文字,顔文字,記号,辞書,フランス語,日付,句読点,漢字,文字入力,セキュア,ワイン用語,ぶどう品種

(2026-12-02 ユーザ指定: キーボード・フリック・セキュア を足し、旧仮名・部首・単位・旧かな・括弧 を外した。1.1.1 の 88 字には キーボード が無く、キーボード の検索で上位 200 件に出なかった。次の版の提出で ASC に反映する)

## 説明文(4000字以内)

頻繁に使う記号は、かな入力モードのまま打てます。ラテン文字と数字の入力、絵文字・顔文字・記号のパネル、単位や日付の入力補助、連文節変換まで、1つのキーボードに入っているので、キーボードを何種類も追加しなくて済みます。

■ 通信ゼロ。入力内容は端末の外に出ません
écritu にはネットワーク通信を行なうコードそのものがありません。入力した文字、変換履歴、学習した語彙が開発者を含む誰かに送られることは仕組み上ありえません。利用状況を調べる部品や広告を出す部品も組み込んでいません。フルアクセスの用途は、本体アプリとキーボードの間で設定と学習語彙を共有することだけです。

■ よく使う記号はかな入力の画面で
『?』『!』『。』『・』は読点キーのフリックに、『〜』『ー』は『わ』キーに、括弧は『や』キーに置きました。よく使う記号のために記号モードへ入る回数も減ります。『や』キー・『わ』キーは『2段階フリック』に対応し、() や「」などの括弧、旧仮名の『ゐ』『ゑ』まで指を離さずに入力できます。

■ 賢い変換と、育つ辞書
文節をまたいだ連文節変換に対応。確定した候補は端末内で学習され、使うほどあなたの言葉に馴染みます。単語の手動登録(追加語彙)、出したくない候補を隠す抑制語彙、定型文のショートカット語彙、iOS の連絡先やユーザ辞書との連携も。ワインのぶどう品種名や産地名など、専門用語の語彙も収録しています。

■ 絵文字・顔文字・記号のパネル
カテゴリー分けされた絵文字(国旗は長押しで国名を表示)、読みから探せる顔文字検索、通貨・単位・数学記号・矢印・音楽記号・囲み文字。漢字1字を部首や画数から探せる単漢字入力も備えています。

■ 数字・単位・日付の入力補助
数字モードでは 3,000 のような桁区切り、km や ℃ などの単位、金額、日付や曜日(カレンダー表示つき)まで、書式化された数値をそのまま入力できます。

■ 欧文もサジェスト
フランス語・ドイツ語・イタリア語・英語の入力補完を搭載(オフライン辞書)。アクセント付き文字も長押しで。URIの欄などでは自動的にラテン文字入力モードで開きます。

■ 細かな設定
かな配列(5×2 / 3×3+わ)、フリック方向(hanabi / littlebear / écritu)、ラテン文字配列(AZERTY / QWERTY / 3×3)、テーマとアクセントカラー、フリックガイドの表示方法など、細部まで好みに合わせられます。

操作方法の詳しい説明は、操作マニュアル(全10章)をご覧ください。ホーム画面の[écritu]を開き、設定画面の冒頭にあるアイコンに触れると出るメニューから Safari で開けます。

## カテゴリー

- プライマリ: ユーティリティ
- セカンダリ(任意): 仕事効率化

## 著作権

© 2026 Kusakabe Youichi

## What's New(1.1.1)

・候補欄の文字を大きくできるようになりました。Apple のキーボードと同じく、iOS の文字の大きさの設定に合わせることもできます。
・左端の[123][abc][あい]などのキーを右へフリックすると、書式化数値・絵文字・単漢字・顔文字の面を直接開けるようになりました(割り当ては設定で変えられます)。
・顔文字パネルは、最後に開いていた区分で開くようになりました。区分に[Étincelles (きらめき)]と[Amour (愛)]を加えました。
・記号面に 〃 々 〆 〒 を加えました。
・ショートカット語彙に、最近使ったものを先頭に並べる設定と、確定後のカーソルの位置を決める印(‸)を加えました。
・確定した直後に削除キーでその語を消すと、その確定は学習しないようになりました。
・『行かへん』『勉強せえへん』などの関西の言い方を含め、変換の精度を多数改善しました。
・設定画面のタイトル(écritu)に触れると、設定の各項目へ飛べるメニューが出るようになりました。初期設定から変えた項目には、初期設定ごとの色の印が付きます。

## URL類

- プライバシーポリシー: https://kusakabeyouichi.github.io/ecritu/manual/privacy.html
- サポートURL: https://kusakabeyouichi.github.io/ecritu/manual/
- マーケティングURL(任意): https://kusakabeyouichi.github.io/ecritu/manual/

## App Privacy 申告(ASCフォームの回答)

- データ収集: 「いいえ、このアプリからデータを収集しません」
  (連絡先は端末内でのみ読み取り、iOS のファイル保護で暗号化して保存し(バックアップ対象外)、開発者には送信されない=Appleの定義で「収集」に該当しない)
- トラッキング: なし

## 審査ノート(Notes for Review 欄)

App Group を用いて本体アプリとキーボード拡張の間で設定・学習語彙を共有するためにフルアクセスを使用します。フルアクセスは任意で、オフでもほとんどの入力・変換機能が動作します(学習と設定の反映だけが行なわれません)。ネットワーク通信を行なうコードは含まれておらず、入力内容が端末外へ送信されることはありません。連絡先名の変換候補機能は初期設定でオフで、ユーザーが設定でオンにしたときだけ許可を求め、本体アプリのみが連絡先を読み取り、氏名(姓・名・ミドルネーム)・ニックネーム・会社名と読みの対応表を iOS のファイル保護(Data Protection)を掛けて端末内に保存します(バックアップ対象外)。また、設定により iOS のユーザ辞書に登録された単語を変換候補に使うことができます。その単語と読みの対応表も同じく端末内に保存し、端末外へは送信しません。パスワード・ワンタイムコード・カード番号等のフィールドでは学習を行いません。アプリは iPhone 専用ですが、iPad の互換モードでもキーボードは一覧に出て使えます(フローティングからフル表示へ切り替えた直後に面が出ないときは、キーボードを閉じて開き直してください。iOS 側の挙動です)。キーボード拡張は約 80MB の変換辞書を同梱し、完全オフラインで動作します。

(英語で求められた場合)
Full Access is used solely to share settings and the learned vocabulary between the container app and the keyboard extension via an App Group. Full Access is optional: most input and conversion features work without it (only learning persistence and settings sync are skipped). The app contains no networking code; nothing typed ever leaves the device. The app is iPhone-only; in iPad compatibility mode the keyboard still appears in the keyboard list and works (if the keyboard does not appear right after switching from floating to full-width, close and reopen it — this is iOS behavior). The optional contact-name feature is off by default, asks for permission only when the user turns it on in Settings, reads contacts only in the container app, and stores a mapping of contact names (given, family and middle names), nicknames and company names to their readings on device protected by iOS Data Protection and excluded from backups. Depending on a setting, the keyboard can also use the words registered in the iOS user dictionary as conversion candidates; that word-to-reading mapping is likewise stored only on the device and never sent off it. No learning occurs in password, one-time-code or credit-card fields. The keyboard extension bundles an ~80 MB conversion dictionary and works fully offline.

## 輸出コンプライアンス(暗号化)

ITSAppUsesNonExemptEncryption = NO で申告済み。アプリ自身は暗号化を一切行なわない(連絡先対応表の保護は iOS のファイル保護に委ねる。3260)。旧版の暗号化済み保存物を読む CryptoKit(AES-GCM)の移行コードも 3317 で撤去し、CryptoKit はもう使っていない。通信・DRM・独自暗号は無く、免除に該当。ASC で質問が出た場合は「免除に該当」を選ぶ。

## 年齢レーティング

すべて「なし」で 4+。根拠: IME の辞書にワイン等の語が含まれることは「アルコール使用の描写・言及」に当たらない(Apple 純正キーボード・辞書アプリも 4+)。欧文サジェストは差別語・強い卑語を除外リストで提案から外している(tools/latin_suggestion_blocklist.txt、2026-09-04)。
