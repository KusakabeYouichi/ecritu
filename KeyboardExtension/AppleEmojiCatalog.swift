import Foundation

enum AppleEmojiCatalog {
    // 顔と人。サブグループごとに区切り線を挟む。
    static let peopleSections: [[String]] = [
        // スマイリー・感情
        ["😀", "😃", "😄", "😁", "😆", "🥹", "😅", "😂", "🤣", "🥲", "☺️", "😊", "😇", "🙂", "🙃", "😉", "😌", "😍", "🥰", "😘", "😗", "😙", "😚", "😋", "😛", "😝", "😜", "🤪", "🤨", "🧐", "🤓", "😎", "🥸", "🤩", "🥳", "🙂‍↕️", "😏", "😒", "🙂‍↔️", "😞", "😔", "😟", "😕", "🙁", "☹️", "😣", "😖", "😫", "😩", "🥺", "😢", "😭", "😤", "😠", "😡", "🤬", "🤯", "😳", "🥵", "🥶", "😶‍🌫️", "😱", "😨", "😰", "😥", "😓", "🤗", "🤔", "🫣", "🤭", "🫢", "🫡", "🤫", "🫠", "🤥", "😶", "🫥", "😐", "🫤", "😑", "🫨", "😬", "🙄", "😯", "😦", "😧", "😮", "😲", "🥱", "🫩", "🫪", "😴", "🤤", "😪", "😮‍💨", "😵", "😵‍💫", "🤐", "🥴", "🤢", "🤮", "🤧", "😷", "🤒", "🤕", "🤑", "🤠"],
        // 悪魔・モンスター
        ["😈", "👿", "👹", "👺", "🤡", "💩", "👻", "💀", "☠️", "👽", "👾", "🤖", "🎃"],
        // 猫の顔
        ["😺", "😸", "😹", "😻", "😼", "😽", "🙀", "😿", "😾"],
        // 手・ジェスチャー
        ["🫶", "🤲", "👐", "🙌", "👏", "🤝", "👍", "👎", "👊", "✊", "🤛", "🤜", "🫷", "🫸", "🤞", "✌️", "🫰", "🤟", "🤘", "👌", "🤌", "🤏", "🫳", "🫴", "👈", "👉", "👆", "👇", "☝️", "✋", "🤚", "🖐️", "🖖", "👋", "🤙", "🫲", "🫱", "💪", "🦾", "🖕", "✍️", "🙏", "🫵"],
        // 体のパーツ
        ["🦶", "🦵", "🦿", "💄", "💋", "👄", "🫦", "🦷", "👅", "👂", "🦻", "👃", "🫆", "👣", "👁️", "👀", "🫀", "🫁", "🧠", "🗣️", "👤", "👥", "🫂"],
        // 人物(年齢・髪型)
        ["👶", "👧", "🧒", "👦", "👩", "🧑", "👨", "👩‍🦱", "🧑‍🦱", "👨‍🦱", "👩‍🦰", "🧑‍🦰", "👨‍🦰", "👱‍♀️", "👱", "👱‍♂️", "👩‍🦳", "🧑‍🦳", "👨‍🦳", "👩‍🦲", "🧑‍🦲", "👨‍🦲", "🧔‍♀️", "🧔", "🧔‍♂️", "👵", "🧓", "👴", "👲", "👳‍♀️", "👳", "👳‍♂️", "🧕"],
        // 職業
        ["👮‍♀️", "👮", "👮‍♂️", "👷‍♀️", "👷", "👷‍♂️", "💂‍♀️", "💂", "💂‍♂️", "🕵️‍♀️", "🕵️", "🕵️‍♂️", "👩‍⚕️", "🧑‍⚕️", "👨‍⚕️", "👩‍🌾", "🧑‍🌾", "👨‍🌾", "👩‍🍳", "🧑‍🍳", "👨‍🍳", "👩‍🎓", "🧑‍🎓", "👨‍🎓", "👩‍🎤", "🧑‍🎤", "👨‍🎤", "👩‍🏫", "🧑‍🏫", "👨‍🏫", "👩‍🏭", "🧑‍🏭", "👨‍🏭", "👩‍💻", "🧑‍💻", "👨‍💻", "👩‍💼", "🧑‍💼", "👨‍💼", "👩‍🔧", "🧑‍🔧", "👨‍🔧", "👩‍🔬", "🧑‍🔬", "👨‍🔬", "👩‍🎨", "🧑‍🎨", "👨‍🎨", "👩‍🚒", "🧑‍🚒", "👨‍🚒", "👩‍✈️", "🧑‍✈️", "👨‍✈️", "👩‍🚀", "🧑‍🚀", "👨‍🚀", "👩‍⚖️", "🧑‍⚖️", "👨‍⚖️"],
        // 婚礼・王族・ファンタジー
        ["👰‍♀️", "👰", "👰‍♂️", "🤵‍♀️", "🤵", "🤵‍♂️", "👸", "🫅", "🤴", "🥷", "🦸‍♀️", "🦸", "🦸‍♂️", "🦹‍♀️", "🦹", "🦹‍♂️", "🤶", "🧑‍🎄", "🎅", "🧙‍♀️", "🧙", "🧙‍♂️", "🧝‍♀️", "🧝", "🧝‍♂️", "🧌", "🧛‍♀️", "🧛", "🧛‍♂️", "🧟‍♀️", "🧟", "🧟‍♂️", "🧞‍♀️", "🧞", "🧞‍♂️", "🧜‍♀️", "🧜", "🧜‍♂️", "🧚‍♀️", "🧚", "🧚‍♂️", "👼"],
        // 妊娠・育児
        ["🤰", "🫄", "🫃", "🤱", "👩‍🍼", "🧑‍🍼", "👨‍🍼"],
        // 全身ジェスチャー・動作
        ["🙇‍♀️", "🙇", "🙇‍♂️", "💁‍♀️", "💁", "💁‍♂️", "🙅‍♀️", "🙅", "🙅‍♂️", "🙆‍♀️", "🙆", "🙆‍♂️", "🙋‍♀️", "🙋", "🙋‍♂️", "🧏‍♀️", "🧏", "🧏‍♂️", "🤦‍♀️", "🤦", "🤦‍♂️", "🤷‍♀️", "🤷", "🤷‍♂️", "🙎‍♀️", "🙎", "🙎‍♂️", "🙍‍♀️", "🙍", "🙍‍♂️", "💇‍♀️", "💇", "💇‍♂️", "💆‍♀️", "💆", "💆‍♂️", "🧖‍♀️", "🧖", "🧖‍♂️", "💅", "🤳", "💃", "🕺", "🧑‍🩰", "👯‍♀️", "👯", "👯‍♂️", "🕴️", "👩‍🦽", "🧑‍🦽", "👨‍🦽", "👩‍🦽‍➡️", "🧑‍🦽‍➡️", "👨‍🦽‍➡️", "👩‍🦼", "🧑‍🦼", "👨‍🦼", "👩‍🦼‍➡️", "🧑‍🦼‍➡️", "👨‍🦼‍➡️", "🚶‍♀️", "🚶", "🚶‍♂️", "🚶‍♀️‍➡️", "🚶‍➡️", "🚶‍♂️‍➡️", "👩‍🦯", "🧑‍🦯", "👨‍🦯", "👩‍🦯‍➡️", "🧑‍🦯‍➡️", "👨‍🦯‍➡️", "🧎‍♀️", "🧎", "🧎‍♂️", "🏃‍♀️", "🏃", "🏃‍♂️", "🏃‍♀️‍➡️", "🏃‍➡️", "🏃‍♂️‍➡️", "🧎‍♀️‍➡️", "🧎‍➡️", "🧎‍♂️‍➡️", "🧍‍♀️", "🧍", "🧍‍♂️"],
        // カップル・人間関係
        ["👫", "👭", "👬", "👩‍❤️‍👨", "👩‍❤️‍👩", "💑", "👨‍❤️‍👨", "👩‍❤️‍💋‍👨", "👩‍❤️‍💋‍👩", "💏", "👨‍❤️‍💋‍👨"],
        // 衣類・小物
        ["🪢", "🧶", "🧵", "🪡", "🧥", "🥼", "🦺", "👚", "👕", "👖", "🩲", "🩳", "👔", "👗", "👙", "🩱", "👘", "🥻", "🩴", "🥿", "👠", "👡", "👢", "👞", "👟", "🥾", "🧦", "🧤", "🧣", "🎩", "🧢", "👒", "🎓", "⛑️", "🪖", "👑", "💍", "👝", "👛", "👜", "💼", "🎒", "🧳", "👓", "🕶️", "🥽", "🌂"],
    ]

    static let people: [String] = peopleSections.flatMap { $0 }

    // 動物と自然。分類(動物の顔/ほ乳類/鳥/虫/爬虫類/海/植物/天体/天気)ごとに区切り線を挟む。
    static let natureSections: [[String]] = [
        // 動物の顔(定番)
        ["🐶", "🐱", "🐭", "🐹", "🐰", "🦊", "🐻", "🐼", "🐻‍❄️", "🐨", "🐯", "🦁", "🐮", "🐷", "🐽", "🐸", "🐵", "🙈", "🙉", "🙊", "🐒", "🐺", "🐗", "🐴", "🦄"],
        // ほ乳類
        ["🫎", "🐅", "🐆", "🦓", "🦍", "🦧", "🫈", "🦣", "🐘", "🦛", "🦏", "🐪", "🐫", "🦒", "🦘", "🦬", "🐃", "🐂", "🐄", "🫏", "🐎", "🐖", "🐏", "🐑", "🦙", "🐐", "🦌", "🐕", "🐩", "🦮", "🐕‍🦺", "🐈", "🐈‍⬛", "🐇", "🦝", "🦨", "🦡", "🦫", "🦦", "🦥", "🐁", "🐀", "🐿️", "🦔", "🦇", "🐾"],
        // 鳥
        ["🐔", "🐧", "🐦", "🐤", "🐣", "🐥", "🪿", "🦆", "🐦‍⬛", "🦅", "🦉", "🪶", "🪽", "🐓", "🦃", "🦤", "🦚", "🦜", "🦢", "🦩", "🕊️"],
        // 虫
        ["🐝", "🪱", "🐛", "🦋", "🐌", "🐞", "🐜", "🪰", "🪲", "🪳", "🦟", "🦗", "🕷️", "🕸️", "🦂"],
        // 爬虫類・恐竜・竜
        ["🐢", "🐍", "🦎", "🦖", "🦕", "🐊", "🐉", "🐲", "🐦‍🔥"],
        // 海の生き物
        ["🐙", "🦑", "🪼", "🦐", "🦞", "🦀", "🐡", "🐠", "🐟", "🐬", "🐳", "🐋", "🫍", "🦈", "🦭", "🐚", "🪸"],
        // 植物・花
        ["🌵", "🎄", "🌲", "🌳", "🌴", "🪾", "🪵", "🌱", "🌿", "☘️", "🍀", "🎍", "🪴", "🎋", "🍃", "🍂", "🍁", "🪺", "🪹", "🍄", "🍄‍🟫", "🪨", "🛘", "🌾", "💐", "🌷", "🌹", "🥀", "🪻", "🪷", "🌺", "🌸", "🌼", "🌻"],
        // 天体
        ["🌞", "🌝", "🌛", "🌜", "🌚", "🌕", "🌖", "🌗", "🌘", "🌑", "🌒", "🌓", "🌔", "🌙", "🌎", "🌍", "🌏", "🪐", "💫", "⭐️", "🌟", "✨"],
        // 天気・自然現象
        ["⚡️", "☄️", "💥", "🔥", "🫯", "🌪️", "🌈", "☀️", "🌤️", "⛅️", "🌥️", "☁️", "🌦️", "🌧️", "⛈️", "🌩️", "🌨️", "❄️", "☃️", "⛄️", "🌬️", "💨", "💧", "💦", "🫧", "☔️", "☂️", "🌊", "🌫️"],
    ]

    static let nature: [String] = natureSections.flatMap { $0 }

    // 食べ物と飲み物。サブグループ(飲み物→果物→野菜→料理→お菓子→食器)ごとに区切り線を挟む。
    static let foodAndDrinkSections: [[String]] = [
        // 飲み物
        ["🍷", "🍾", "🥂", "🍺", "🍻", "🍸", "🍹", "🥃", "🍶", "🧊", "🍵", "☕️", "🫖", "🥤", "🍼", "🥛", "🫗", "🧃", "🧋", "🧉"],
        // 果物(ぶどうを先頭)
        ["🍇", "🍏", "🍎", "🍐", "🍊", "🍋", "🍋‍🟩", "🍌", "🍉", "🍓", "🫐", "🍈", "🍒", "🍑", "🥭", "🍍", "🥥", "🥝"],
        // 野菜
        ["🍅", "🍆", "🥑", "🫛", "🥦", "🥬", "🥒", "🌶️", "🫑", "🌽", "🥕", "🫒", "🧄", "🧅", "🥔", "🫜", "🍠", "🫚"],
        // 料理(パン・卵・肉・麺・ご飯 など)
        ["🥐", "🥯", "🍞", "🥖", "🥨", "🧀", "🥚", "🍳", "🧈", "🥞", "🧇", "🥓", "🥩", "🍗", "🍖", "🦴", "🌭", "🍔", "🍟", "🍕", "🫓", "🥪", "🥙", "🧆", "🌮", "🌯", "🫔", "🥗", "🥘", "🫕", "🥫", "🫙", "🍝", "🍜", "🍲", "🍛", "🍣", "🍱", "🥟", "🦪", "🍤", "🍙", "🍚", "🍘", "🍥", "🥠", "🥮", "🍢", "🍡"],
        // お菓子・スイーツ
        ["🍧", "🍨", "🍦", "🥧", "🧁", "🍰", "🎂", "🍮", "🍭", "🍬", "🍫", "🍿", "🍩", "🍪", "🌰", "🥜", "🫘", "🍯"],
        // 食器・調味料
        ["🥄", "🍴", "🍽️", "🥣", "🥡", "🥢", "🧂"],
    ]

    static let foodAndDrink: [String] = foodAndDrinkSections.flatMap { $0 }

    // 行動。サブグループごとに区切り線を挟む。
    static let activitySections: [[String]] = [
        // スポーツ用具・ウィンター
        ["🎽", "🛹", "🛼", "🛷", "⛸️", "🥌", "🎿", "⛷️", "🏂", "🪂"],
        // 運動する人
        ["🏋️‍♀️", "🏋️", "🏋️‍♂️", "🤼‍♀️", "🤼", "🤼‍♂️", "🤸‍♀️", "🤸", "🤸‍♂️", "⛹️‍♀️", "⛹️", "⛹️‍♂️", "🤺", "🤾‍♀️", "🤾", "🤾‍♂️", "🏌️‍♀️", "🏌️", "🏌️‍♂️", "🏇", "🧘‍♀️", "🧘", "🧘‍♂️", "🏄‍♀️", "🏄", "🏄‍♂️", "🏊‍♀️", "🏊", "🏊‍♂️", "🤽‍♀️", "🤽", "🤽‍♂️", "🚣‍♀️", "🚣", "🚣‍♂️", "🧗‍♀️", "🧗", "🧗‍♂️", "🚵‍♀️", "🚵", "🚵‍♂️", "🚴‍♀️", "🚴", "🚴‍♂️"],
        // トロフィー・チケット
        ["🏆", "🥇", "🥈", "🥉", "🏅", "🎖️", "🏵️", "🎗️", "🎫", "🎟️"],
        // 舞台・アート
        ["🎪", "🤹‍♀️", "🤹", "🤹‍♂️", "🎭", "🩰", "🎨", "🫟", "🎬"],
        // 音楽・楽器
        ["🎤", "🎧", "🎼", "🎹", "🪇", "🥁", "🪘", "🎷", "🎺", "🪊", "🪗", "🎸", "🪕", "🪉", "🎻", "🪈"],
        // ゲーム
        ["🎲", "♟️", "🎯", "🎳", "🎮", "🎰", "🧩"],
    ]

    static let activity: [String] = activitySections.flatMap { $0 }

    // 旅行と場所。サブグループごとに区切り線を挟む。
    static let travelAndPlacesSections: [[String]] = [
        // 車・道路の乗り物
        ["🚗", "🚕", "🚙", "🚌", "🚎", "🏎️", "🚓", "🚑", "🚒", "🚐", "🛻", "🚚", "🚛", "🚜", "🦯", "🦽", "🦼", "🩼", "🛴", "🚲", "🛵", "🏍️", "🛺", "🛞", "🚨", "🚔", "🚍", "🚘", "🚖"],
        // 鉄道・ロープウェイ
        ["🚡", "🚠", "🚟", "🚃", "🚋", "🚞", "🚝", "🚄", "🚅", "🚈", "🚂", "🚆", "🚇", "🚊", "🚉"],
        // 飛行機・宇宙
        ["✈️", "🛫", "🛬", "🛩️", "💺", "🛰️", "🚀", "🛸", "🚁"],
        // 船・海
        ["🛶", "⛵️", "🚤", "🛥️", "🛳️", "⛴️", "🚢", "🛟", "⚓️", "🪝"],
        // 道路設備・地図
        ["⛽️", "🚧", "🚦", "🚥", "🚏", "🗺️"],
        // ランドマーク・遊園地
        ["🗿", "🗽", "🗼", "🏰", "🏯", "🏟️", "🎡", "🎢", "🎠", "⛲️"],
        // 自然の場所
        ["⛱️", "🏖️", "🏝️", "🏜️", "🌋", "⛰️", "🏔️", "🗻", "🏕️", "⛺️", "🛖"],
        // 建物
        ["🏠", "🏡", "🏘️", "🏚️", "🏗️", "🏭", "🏢", "🏬", "🏣", "🏤", "🏥", "🏦", "🏨", "🏪", "🏫", "🏩", "💒", "🏛️", "⛪️", "🕌", "🕍", "🛕", "🕋", "⛩️"],
        // 風景・夜景
        ["🛤️", "🛣️", "🗾", "🎑", "🏞️", "🌅", "🌄", "🌠", "🎇", "🎆", "🌇", "🌆", "🏙️", "🌃", "🌌", "🌉", "🌁"],
    ]

    static let travelAndPlaces: [String] = travelAndPlacesSections.flatMap { $0 }

    static let objects: [String] = [
        "📻",
        "🎙️",
        "🎚️",
        "🎛️",
        "🧭",
        "⏱️",
        "⏲️",
        "⏰",
        "🕰️",
        "⌛️",
        "⏳",
        "📡",
        "🔋",
        "🪫",
        "🔌",
        "💡",
        "🔦",
        "🕯️",
        "🪔",
        "🧯",
        "🛢️",
        "💸",
        "💵",
        "💴",
        "💶",
        "💷",
        "🪙",
        "💰",
        "💳",
        "🪪",
        "💎",
        "🪎",
        "⚖️",
        "🪜",
        "🧰",
        "🪛",
        "🔧",
        "🔨",
        "⚒️",
        "🛠️",
        "⛏️",
        "🪏",
        "🪚",
        "🔩",
        "⚙️",
        "🪤",
        "🧱",
        "⛓️",
        "⛓️‍💥",
        "🧲",
        "🔫",
        "💣",
        "🧨",
        "🪓",
        "🔪",
        "🗡️",
        "⚔️",
        "🛡️",
        "🚬",
        "⚰️",
        "🪦",
        "⚱️",
        "🏺",
        "🔮",
        "📿",
        "🧿",
        "🪬",
        "💈",
        "⚗️",
        "🔭",
        "🔬",
        "🕳️",
        "🩻",
        "🩹",
        "🩺",
        "💊",
        "💉",
        "🩸",
        "🧬",
        "🦠",
        "🧫",
        "🧪",
        "🌡️",
        "🧹",
        "🪠",
        "🧺",
        "🧻",
        "🚽",
        "🚰",
        "🚿",
        "🛁",
        "🛀",
        "🧼",
        "🪥",
        "🪒",
        "🪮",
        "🧽",
        "🪣",
        "🧴",
        "🛎️",
        "🔑",
        "🗝️",
        "🚪",
        "🪑",
        "🛋️",
        "🛏️",
        "🛌",
        "🧸",
        "🪆",
        "🖼️",
        "🪞",
        "🪟",
        "🛍️",
        "🛒",
        "🎁",
        "🎈",
        "🎏",
        "🎀",
        "🪄",
        "🪅",
        "🎊",
        "🎉",
        "🎎",
        "🪭",
        "🏮",
        "🎐",
        "🪩",
        "🧧",
        "✉️",
        "📩",
        "📨",
        "📧",
        "💌",
        "📥",
        "📤",
        "📦",
        "🏷️",
        "🪧",
        "📪",
        "📫",
        "📬",
        "📭",
        "📮",
        "📯",
        "📜",
        "📃",
        "📄",
        "📑",
        "🧾",
        "📊",
        "📈",
        "📉",
        "🗒️",
        "🗓️",
        "📆",
        "📅",
        "🗑️",
        "📇",
        "🗃️",
        "🗳️",
        "🗄️",
        "📋",
        "📁",
        "📂",
        "🗂️",
        "🗞️",
        "📰",
        "📓",
        "📔",
        "📒",
        "📕",
        "📗",
        "📘",
        "📙",
        "📚",
        "📖",
        "🔖",
        "🧷",
        "🔗",
        "📎",
        "🖇️",
        "📐",
        "📏",
        "🧮",
        "📌",
        "📍",
        "✂️",
        "🖊️",
        "🖋️",
        "✒️",
        "🖌️",
        "🖍️",
        "📝",
        "✏️",
        "🔍",
        "🔎",
        "🔏",
        "🔐",
        "🔒",
        "🔓",
    ]

    static let symbols: [String] = [
        "🩷",
        "❤️",
        "🧡",
        "💛",
        "💚",
        "🩵",
        "💙",
        "💜",
        "🖤",
        "🩶",
        "🤍",
        "🤎",
        "💔",
        "❤️‍🔥",
        "❤️‍🩹",
        "❣️",
        "💕",
        "💞",
        "💓",
        "💗",
        "💖",
        "💘",
        "💝",
        "💟",
        "☮️",
        "✝️",
        "☪️",
        "🕉️",
        "☸️",
        "🪯",
        "✡️",
        "🔯",
        "🕎",
        "☯️",
        "☦️",
        "🛐",
        "⛎",
        "♈️",
        "♉️",
        "♊️",
        "♋️",
        "♌️",
        "♍️",
        "♎️",
        "♏️",
        "♐️",
        "♑️",
        "♒️",
        "♓️",
        "🆔",
        "⚛️",
        "🉑",
        "☢️",
        "☣️",
        "📴",
        "📳",
        "🈶",
        "🈚️",
        "🈸",
        "🈺",
        "🈷️",
        "✴️",
        "🆚",
        "💮",
        "🉐",
        "㊙️",
        "㊗️",
        "🈴",
        "🈵",
        "🈹",
        "🈲",
        "🅰️",
        "🅱️",
        "🆎",
        "🆑",
        "🅾️",
        "🆘",
        "❌",
        "⭕️",
        "🛑",
        "⛔️",
        "📛",
        "🚫",
        "💯",
        "💢",
        "♨️",
        "🚷",
        "🚯",
        "🚳",
        "🚱",
        "🔞",
        "📵",
        "🚭",
        "❗️",
        "❕",
        "❓",
        "❔",
        "‼️",
        "⁉️",
        "🔅",
        "🔆",
        "〽️",
        "⚠️",
        "🚸",
        "🔱",
        "⚜️",
        "🔰",
        "♻️",
        "✅",
        "🈯️",
        "💹",
        "❇️",
        "✳️",
        "❎",
        "🌐",
        "💠",
        "Ⓜ️",
        "🌀",
        "💤",
        "🏧",
        "🚾",
        "♿️",
        "🅿️",
        "🛗",
        "🈳",
        "🈂️",
        "🛂",
        "🛃",
        "🛄",
        "🛅",
        "🛜",
        "🚹",
        "🚺",
        "🚼",
        "🧑‍🧑‍🧒",
        "🧑‍🧑‍🧒‍🧒",
        "🧑‍🧒",
        "🧑‍🧒‍🧒",
        "⚧️",
        "🚻",
        "🚮",
        "🎦",
        "📶",
        "🈁",
        "🔣",
        "ℹ️",
        "🔤",
        "🔡",
        "🔠",
        "🆖",
        "🆗",
        "🆙",
        "🆒",
        "🆕",
        "🆓",
        "0️⃣",
        "1️⃣",
        "2️⃣",
        "3️⃣",
        "4️⃣",
        "5️⃣",
        "6️⃣",
        "7️⃣",
        "8️⃣",
        "9️⃣",
        "🔟",
        "🔢",
        "#️⃣",
        "*️⃣",
        "⏏️",
        "▶️",
        "⏸️",
        "⏯️",
        "⏹️",
        "⏺️",
        "⏭️",
        "⏮️",
        "⏩️",
        "⏪️",
        "⏫️",
        "⏬️",
        "◀️",
        "🔼",
        "🔽",
        "➡️",
        "⬅️",
        "⬆️",
        "⬇️",
        "↗️",
        "↘️",
        "↙️",
        "↖️",
        "↕️",
        "↔️",
        "↪️",
        "↩️",
        "⤴️",
        "⤵️",
        "🔀",
        "🔁",
        "🔂",
        "🔄",
        "🔃",
        "🎵",
        "🎶",
        "➕",
        "➖",
        "➗",
        "✖️",
        "🟰",
        "♾️",
        "💲",
        "💱",
        "™️",
        "©️",
        "®️",
        "👁️‍🗨️",
        "🔚",
        "🔙",
        "🔛",
        "🔝",
        "🔜",
        "〰️",
        "➰",
        "➿",
        "✔️",
        "☑️",
        "🔘",
        "🔴",
        "🟠",
        "🟡",
        "🟢",
        "🔵",
        "🟣",
        "⚫️",
        "⚪️",
        "🟤",
        "🔺",
        "🔻",
        "🔸",
        "🔹",
        "🔶",
        "🔷",
        "🔳",
        "🔲",
        "▪️",
        "▫️",
        "◾️",
        "◽️",
        "◼️",
        "◻️",
        "🟥",
        "🟧",
        "🟨",
        "🟩",
        "🟦",
        "🟪",
        "⬛️",
        "⬜️",
        "🟫",
        "🔈",
        "🔇",
        "🔉",
        "🔊",
        "🔔",
        "🔕",
        "📣",
        "📢",
        "💬",
        "💭",
        "🗯️",
        "♠️",
        "♣️",
        "♥️",
        "♦️",
        "🃏",
        "🎴",
        "🀄️",
        "🕐",
        "🕑",
        "🕒",
        "🕓",
        "🕔",
        "🕕",
        "🕖",
        "🕗",
        "🕘",
        "🕙",
        "🕚",
        "🕛",
        "🕜",
        "🕝",
        "🕞",
        "🕟",
        "🕠",
        "🕡",
        "🕢",
        "🕣",
        "🕤",
        "🕥",
        "🕦",
        "🕧",
    ]

    static let flags: [String] = [
        "🇫🇷",
        "🇮🇹",
        "🇪🇸",
        "🇩🇪",
        "🇦🇹",
        "🇵🇹",
        "🇬🇷",
        "🇨🇭",
        "🇭🇺",
        "🇬🇪",
        "🇬🇧",
        "🇭🇷",
        "🇧🇬",
        "🇸🇰",
        "🇲🇩",
        "🇷🇴",
        "🇸🇮",
        "🇱🇺",
        "🇯🇵",
        "🇺🇸",
        "🇦🇺",
        "🇳🇿",
        "🇨🇱",
        "🇦🇷",
        "🇨🇦",
        "🇿🇦",
        "🇺🇾",
        "🇮🇱",
        "🇮🇶",
        "🇮🇷",
        "🇮🇳",
        "🇮🇩",
        "🇺🇬",
        "🇺🇦",
        "🇺🇿",
        "🇪🇨",
        "🇪🇬",
        "🇪🇪",
        "🇸🇿",
        "🇪🇹",
        "🇪🇷",
        "🇸🇻",
        "🇴🇲",
        "🇳🇱",
        "🇬🇭",
        "🇨🇻",
        "🇬🇾",
        "🇰🇿",
        "🇶🇦",
        "🇬🇦",
        "🇨🇲",
        "🇬🇲",
        "🇰🇭",
        "🇬🇳",
        "🇬🇼",
        "🇨🇾",
        "🇨🇺",
        "🇰🇮",
        "🇰🇬",
        "🇬🇹",
        "🇰🇼",
        "🇨🇰",
        "🇬🇩",
        "🇰🇪",
        "🇨🇮",
        "🇨🇷",
        "🇰🇲",
        "🇨🇴",
        "🇨🇬",
        "🇨🇩",
        "🇸🇦",
        "🇼🇸",
        "🇸🇹",
        "🇿🇲",
        "🇸🇲",
        "🇸🇱",
        "🇩🇯",
        "🇯🇲",
        "🇸🇾",
        "🇸🇬",
        "🇿🇼",
        "🇸🇪",
        "🇸🇩",
        "🇸🇷",
        "🇱🇰",
        "🇸🇨",
        "🇸🇳",
        "🇷🇸",
        "🇰🇳",
        "🇻🇨",
        "🇱🇨",
        "🇸🇴",
        "🇸🇧",
        "🇹🇭",
        "🇹🇯",
        "🇹🇿",
        "🇨🇿",
        "🇹🇩",
        "🇹🇳",
        "🇹🇻",
        "🇩🇰",
        "🇹🇬",
        "🇩🇴",
        "🇩🇲",
        "🇹🇹",
        "🇹🇲",
        "🇹🇷",
        "🇹🇴",
        "🇳🇬",
        "🇳🇷",
        "🇳🇦",
        "🇳🇺",
        "🇳🇮",
        "🇳🇪",
        "🇳🇵",
        "🇳🇴",
        "🇧🇭",
        "🇭🇹",
        "🇵🇰",
        "🇻🇦",
        "🇵🇦",
        "🇻🇺",
        "🇧🇸",
        "🇵🇬",
        "🇵🇼",
        "🇵🇾",
        "🇧🇧",
        "🇵🇸",
        "🇧🇩",
        "🇫🇯",
        "🇵🇭",
        "🇫🇮",
        "🇧🇹",
        "🇧🇷",
        "🇧🇫",
        "🇧🇳",
        "🇧🇮",
        "🇻🇳",
        "🇧🇯",
        "🇻🇪",
        "🇧🇾",
        "🇧🇿",
        "🇵🇪",
        "🇧🇪",
        "🇵🇱",
        "🇧🇦",
        "🇧🇼",
        "🇧🇴",
        "🇭🇳",
        "🇲🇭",
        "🇲🇴",
        "🇲🇬",
        "🇲🇼",
        "🇲🇱",
        "🇲🇹",
        "🇲🇾",
        "🇫🇲",
        "🇲🇲",
        "🇲🇽",
        "🇲🇺",
        "🇲🇷",
        "🇲🇿",
        "🇲🇨",
        "🇲🇻",
        "🇲🇦",
        "🇲🇳",
        "🇲🇪",
        "🇯🇴",
        "🇱🇦",
        "🇱🇻",
        "🇱🇹",
        "🇱🇾",
        "🇱🇮",
        "🇱🇷",
        "🇷🇼",
        "🇱🇸",
        "🇱🇧",
        "🇷🇺",
        "🇰🇷",
        "🇭🇰",
        "🇬🇶",
        "🇹🇼",
        "🇨🇫",
        "🇨🇳",
        "🇹🇱",
        "🇸🇸",
        "🇲🇰",
        "🇰🇵",
        "🇼🇫",
        "🇦🇽",
        "🇧🇶",
        "🇬🇬",
        "🇨🇼",
        "🇬🇵",
        "🇬🇺",
        "🇬🇱",
        "🇨🇽",
        "🇰🇾",
        "🇨🇨",
        "🇬🇸",
        "🇧🇱",
        "🇵🇲",
        "🇬🇮",
        "🇯🇪",
        "🇸🇽",
        "🇸🇭",
        "🇹🇨",
        "🇮🇴",
        "🇹🇰",
        "🇳🇨",
        "🇳🇫",
        "🇧🇲",
        "🇵🇳",
        "🇵🇷",
        "🇫🇴",
        "🇫🇰",
        "🇾🇹",
        "🇲🇶",
        "🇮🇲",
        "🇲🇸",
        "🇷🇪",
        "🇻🇬",
        "🇪🇭",
        "🇦🇶",
        "🇬🇫",
        "🇵🇫",
        "🇹🇫",
        "🇻🇮",
        "🇦🇸",
        "🇲🇵",
        "🏴󠁧󠁢󠁷󠁬󠁳󠁿",
        "🇮🇨",
        "🇽🇰",
        "🇨🇶",
        "🇪🇺",
        "🎌",
    ]

    // 国旗の国名(フランス語)。長押し中に吹き出し表示する。以前は ISO 3166-1 の仏語短称を表として
    // 同梱していた(「Moldova, république de」の倒置形。ISO は一覧に権利を主張し、出所の記載も無かった)。
    // Foundation の Locale(fr_FR) から実行時に生成するので同梱データが無くなり、表記も自然になる
    // (Royaume-Uni / Moldavie / Cap-Vert)。2 文字の地域指示記号(🇦..🇿 のペア)を ISO コードに戻して引く。
    // 国・地域コードでない旗(🏴 系タグ列・🇪🇺・🎌 等)は flagNonCountryNames 側(2785)
    static let flagOfficialNames: [String: String] = {
        let locale = Locale(identifier: "fr_FR")
        var names: [String: String] = [:]
        for flag in flags where flagNonCountryNames[flag] == nil {
            guard let code = regionCode(forFlagEmoji: flag),
                let name = locale.localizedString(forRegionCode: code) else {
                continue
            }
            names[flag] = name
        }
        return names
    }()

    // 🇯🇵 → "JP"。地域指示記号(U+1F1E6〜U+1F1FF)2 個のみを国旗と見なす
    static func regionCode(forFlagEmoji emoji: String) -> String? {
        let scalars = Array(emoji.unicodeScalars)
        guard scalars.count == 2,
            scalars.allSatisfy({ (0x1F1E6...0x1F1FF).contains($0.value) }) else {
            return nil
        }
        return String(scalars.compactMap { UnicodeScalar($0.value - 0x1F1E6 + 0x41).map(Character.init) })
    }

    // 海外領土・属領(主権国の後ろ・その他の旗の前に区切り線で配置する)。
    static let flagOverseasTerritories: Set<String> = [
        "🇼🇫",
        "🇦🇽",
        "🇧🇶",
        "🇬🇬",
        "🇨🇼",
        "🇬🇵",
        "🇬🇺",
        "🇬🇱",
        "🇨🇽",
        "🇰🇾",
        "🇨🇨",
        "🇬🇸",
        "🇧🇱",
        "🇵🇲",
        "🇬🇮",
        "🇯🇪",
        "🇸🇽",
        "🇸🇭",
        "🇹🇨",
        "🇮🇴",
        "🇹🇰",
        "🇳🇨",
        "🇳🇫",
        "🇧🇲",
        "🇵🇳",
        "🇵🇷",
        "🇫🇴",
        "🇫🇰",
        "🇾🇹",
        "🇲🇶",
        "🇮🇲",
        "🇲🇸",
        "🇷🇪",
        "🇻🇬",
        "🇪🇭",
        "🇦🇶",
        "🇬🇫",
        "🇵🇫",
        "🇹🇫",
        "🇻🇮",
        "🇦🇸",
        "🇲🇵",
    ]

    // 国・地域(ISO)でない国旗の名称(仏語)。吹き出しは国旗とは別色で表示する。
    static let flagNonCountryNames: [String: String] = [
        "🏴󠁧󠁢󠁷󠁬󠁳󠁿": "Pays de Galles",
        "🇮🇨": "Îles Canaries",
        "🇽🇰": "Kosovo",
        "🇨🇶": "Sercq",
        "🇪🇺": "Union européenne",
        "🎌": "Drapeaux croisés",
    ]
}

/// 記号モードの字を長押ししたときの説明(3973、ユーザ指定)。U+ のコードポイント・Unicode の正式名(フランス語。ISO/IEC 10646 の
/// フランス語版の名前を unicode.org の仏語版チャート 18.0 から写した。名前の無い私用領域の字は括弧書き)・日本語の呼び名の 3 行。
/// 日本語の呼び名は規格の名前ではなく、よく使われる呼び方(手で書いた)
enum SymbolUnicodeNames {
    // 字 → (フランス語の正式名, 日本語の呼び名)
    static let names: [String: (french: String, japanese: String)] = [
        "€": ("SYMBOLE EURO", "ユーロ記号"),
        "∑": ("SOMMATION DE LA FAMILLE", "総和"),
        "↗": ("FLÈCHE NORD-EST", "右上矢印"),
        "♪": ("NOTE CROCHE", "八分音符"),
        "⓪": ("CHIFFRE ZÉRO CERCLÉ", "丸付き数字0"),
        "!": ("POINT D'EXCLAMATION", "感嘆符"),
        "\"": ("GUILLEMET ANGLAIS", "二重引用符"),
        "#": ("CROISILLON", "番号記号(井桁)"),
        "$": ("SYMBOLE DOLLAR", "ドル記号"),
        "%": ("SYMBOLE POUR CENT", "パーセント記号"),
        "&": ("PERLUÈTE", "アンパサンド"),
        "'": ("APOSTROPHE", "アポストロフィー"),
        "(": ("PARENTHÈSE GAUCHE", "左丸括弧"),
        ")": ("PARENTHÈSE DROITE", "右丸括弧"),
        "*": ("ASTÉRISQUE", "アスタリスク"),
        "+": ("SIGNE PLUS", "プラス記号"),
        ",": ("VIRGULE", "コンマ"),
        "-": ("TRAIT D'UNION-SIGNE MOINS", "ハイフンマイナス"),
        ".": ("POINT", "ピリオド"),
        "/": ("BARRE OBLIQUE", "スラッシュ"),
        ":": ("DEUX-POINTS", "コロン"),
        ";": ("POINT-VIRGULE", "セミコロン"),
        "<": ("SIGNE INFÉRIEUR À", "不等号(より小)"),
        "=": ("SIGNE ÉGAL", "等号"),
        ">": ("SIGNE SUPÉRIEUR À", "不等号(より大)"),
        "?": ("POINT D'INTERROGATION", "疑問符"),
        "@": ("ARROBE", "単価記号(アットマーク)"),
        "[": ("CROCHET GAUCHE", "左角括弧"),
        "\\": ("BARRE OBLIQUE INVERSÉE", "バックスラッシュ"),
        "]": ("CROCHET DROIT", "右角括弧"),
        "^": ("ACCENT CIRCONFLEXE", "サーカムフレックス"),
        "_": ("TIRET BAS", "アンダーライン"),
        "`": ("ACCENT GRAVE", "グレーブアクセント"),
        "{": ("ACCOLADE GAUCHE", "左波括弧"),
        "|": ("BARRE VERTICALE", "縦線"),
        "}": ("ACCOLADE DROITE", "右波括弧"),
        "~": ("TILDE", "チルダ"),
        "\u{F8FF}": ("(SANS NOM : ZONE À USAGE PRIVÉ)", "りんごマーク(Apple の私用領域の字)"),
        "⌘": ("SYMBOLE DE POINT D'INTÉRÊT", "コマンド記号"),
        "☻": ("VISAGE NOIR SOURIANT", "黒い笑顔"),
        "・": ("POINT MÉDIAN KATAKANA", "中黒"),
        "〃": ("GUILLEMET DE RÉPÉTITION", "同じく記号(ノノ字点)"),
        "々": ("MARQUE D'ITÉRATION IDÉOGRAPHIQUE", "繰り返し記号(同の字点)"),
        "〆": ("MARQUE IDÉOGRAPHIQUE DE FERMETURE", "しめ"),
        "〒": ("MARQUE POSTALE", "郵便記号"),
        "←": ("FLÈCHE VERS LA GAUCHE", "左向き矢印"),
        "↑": ("FLÈCHE VERS LE HAUT", "上向き矢印"),
        "→": ("FLÈCHE VERS LA DROITE", "右向き矢印"),
        "↓": ("FLÈCHE VERS LE BAS", "下向き矢印"),
        "「": ("ANGLET GAUCHE", "かぎ括弧(開き)"),
        "」": ("ANGLET DROIT", "かぎ括弧(閉じ)"),
        "『": ("ANGLET BLANC GAUCHE", "二重かぎ括弧(開き)"),
        "』": ("ANGLET BLANC DROIT", "二重かぎ括弧(閉じ)"),
        "○": ("CERCLE BLANC", "白丸"),
        "●": ("CERCLE NOIR", "黒丸"),
        "△": ("TRIANGLE BLANC POINTANT VERS LE HAUT", "白三角"),
        "▲": ("TRIANGLE NOIR POINTANT VERS LE HAUT", "黒三角"),
        "▽": ("TRIANGLE BLANC POINTANT VERS LE BAS", "白逆三角"),
        "▼": ("TRIANGLE NOIR POINTANT VERS LE BAS", "黒逆三角"),
        "□": ("CARRÉ BLANC", "白四角"),
        "■": ("CARRÉ NOIR", "黒四角"),
        "◇": ("LOSANGE BLANC", "白菱形"),
        "◆": ("LOSANGE NOIR", "黒菱形"),
        "☆": ("ÉTOILE BLANCHE", "白星"),
        "★": ("ÉTOILE NOIRE", "黒星"),
        "◎": ("DEUX CERCLES CONCENTRIQUES", "二重丸"),
        "×": ("SIGNE DE MULTIPLICATION", "乗算記号(バツ)"),
        "※": ("MARQUE DE RÉFÉRENCE", "米印"),
        "✓": ("COCHE", "チェックマーク"),
        "–": ("TIRET DEMI-CADRATIN", "二分ダーシ(EN ダッシュ)"),
        "—": ("TIRET CADRATIN", "全角ダーシ(EM ダッシュ)"),
        "•": ("PUCE", "ビュレット"),
        "§": ("PARAGRAPHE", "節記号"),
        "¡": ("POINT D'EXCLAMATION RENVERSÉ", "逆さ感嘆符"),
        "¿": ("POINT D'INTERROGATION RENVERSÉ", "逆さ疑問符"),
        "【": ("CROCHET LENTICULAIRE NOIR GAUCHE", "隅付き括弧(開き)"),
        "】": ("CROCHET LENTICULAIRE NOIR DROIT", "隅付き括弧(閉じ)"),
        "〔": ("CROCHET EN ÉCAILLE GAUCHE", "亀甲括弧(開き)"),
        "〕": ("CROCHET EN ÉCAILLE DROIT", "亀甲括弧(閉じ)"),
        "〈": ("CHEVRON GAUCHE", "山括弧(開き)"),
        "〉": ("CHEVRON DROIT", "山括弧(閉じ)"),
        "《": ("DOUBLE CHEVRON GAUCHE", "二重山括弧(開き)"),
        "》": ("DOUBLE CHEVRON DROIT", "二重山括弧(閉じ)"),
        "“": ("GUILLEMET-APOSTROPHE DOUBLE CULBUTÉ", "左二重引用符"),
        "”": ("GUILLEMET-APOSTROPHE DOUBLE", "右二重引用符"),
        "„": ("GUILLEMET-VIRGULE DOUBLE INFÉRIEUR", "下付き二重引用符"),
        "‘": ("GUILLEMET-APOSTROPHE CULBUTÉ", "左一重引用符"),
        "’": ("GUILLEMET-APOSTROPHE", "右一重引用符"),
        "‚": ("GUILLEMET-VIRGULE INFÉRIEUR", "下付き一重引用符"),
        "«": ("GUILLEMET GAUCHE", "左ギユメ"),
        "»": ("GUILLEMET DROIT", "右ギユメ"),
        // フランスの « » のキーが内側に入れる細い空白(3977)
        "\u{202F}": ("ESPACE INSÉCABLE ÉTROITE", "狭いノーブレークスペース"),
        "‹": ("GUILLEMET SIMPLE VERS LA GAUCHE", "左一重ギユメ"),
        "›": ("GUILLEMET SIMPLE VERS LA DROITE", "右一重ギユメ"),
        "〝": ("GUILLEMET DOUBLE PRIME RÉFLÉCHI", "ちょんちょん括弧(開き)"),
        "〟": ("GUILLEMET DOUBLE PRIME INFÉRIEUR", "ちょんちょん括弧(閉じ)"),
        "¢": ("SYMBOLE CENTIME", "セント記号"),
        "£": ("SYMBOLE LIVRE", "ポンド記号"),
        "¥": ("SYMBOLE YEN", "円記号"),
        "₩": ("SYMBOLE WON", "ウォン記号"),
        "₹": ("SYMBOLE ROUPIE INDIENNE", "インド・ルピー記号"),
        "₽": ("SYMBOLE ROUBLE", "ルーブル記号"),
        "₺": ("SYMBOLE LIRE TURQUE", "トルコ・リラ記号"),
        "฿": ("SYMBOLE MONÉTAIRE THAÏ BAHT", "バーツ記号"),
        "₫": ("SYMBOLE DONG", "ドン記号"),
        "₴": ("SYMBOLE HRYVNIA", "フリヴニャ記号"),
        "₦": ("SYMBOLE NAIRA", "ナイラ記号"),
        "₱": ("SYMBOLE PESO", "ペソ記号"),
        "₡": ("SYMBOLE COLON", "コロン記号(通貨)"),
        "₲": ("SYMBOLE GUARANI", "グアラニー記号"),
        "₵": ("SYMBOLE CEDI", "セディ記号"),
        "₭": ("SYMBOLE KIP", "キープ記号"),
        "₸": ("SYMBOLE TENGE", "テンゲ記号"),
        "₮": ("SYMBOLE TOUGRIK", "トゥグルグ記号(テザー)"),
        "₰": ("SYMBOLE PFENNIG", "ペニヒ記号"),
        "₪": ("SYMBOLE NOUVEAU CHÉKEL", "新シェケル記号"),
        "₾": ("SYMBOLE LARI", "ラリ記号"),
        "﷼": ("SYMBOLE RIAL", "リアル記号"),
        "₿": ("SYMBOLE BITCOIN", "ビットコイン記号"),
        "Ξ": ("LETTRE MAJUSCULE GRECQUE XI", "ギリシャ文字のクシー(イーサリアム)"),
        "⟠": ("RHOMBE COUPÉ", "横線入りの菱形(イーサリアム)"),
        "Ł": ("LETTRE MAJUSCULE LATINE L BARRÉ", "線付きの L(ライトコイン)"),
        "Ð": ("LETTRE MAJUSCULE LATINE ED", "エズ(ドージコイン)"),
        "₳": ("SYMBOLE AUSTRAL", "アウストラル記号(カルダノ)"),
        "✕": ("X DE MULTIPLICATION", "乗算の X(XRP)"),
        "№": ("SYMBOLE NUMÉRO", "ナンバー記号"),
        "Nº": ("LETTRE MAJUSCULE LATINE N + INDICATEUR ORDINAL MASCULIN", "ナンバー(N と序数標識)"),
        "N°": ("LETTRE MAJUSCULE LATINE N + SYMBOLE DEGRÉ", "ナンバー(N と度記号)"),
        "°": ("SYMBOLE DEGRÉ", "度"),
        "′": ("PRIME", "プライム(分)"),
        "″": ("DOUBLE PRIME", "ダブルプライム(秒)"),
        "‰": ("SYMBOLE POUR MILLE", "パーミル"),
        "μ": ("LETTRE MINUSCULE GRECQUE MU", "ギリシャ文字のミュー(マイクロ)"),
        "Ω": ("LETTRE MAJUSCULE GRECQUE OMÉGA", "ギリシャ文字のオメガ(オーム)"),
        "ℓ": ("MINUSCULE L DE RONDE", "筆記体の l(リットル)"),
        "㎜": ("MM DISPOSÉ EN CARRÉ", "ミリメートル(組文字)"),
        "㎝": ("CM DISPOSÉ EN CARRÉ", "センチメートル(組文字)"),
        "㎞": ("KM DISPOSÉ EN CARRÉ", "キロメートル(組文字)"),
        "㎡": ("M CARRÉ DISPOSÉ EN CARRÉ", "平方メートル(組文字)"),
        "㎢": ("KM CARRÉ DISPOSÉ EN CARRÉ", "平方キロメートル(組文字)"),
        "㎥": ("M CUBE DISPOSÉ EN CARRÉ", "立方メートル(組文字)"),
        "㎎": ("MG DISPOSÉ EN CARRÉ", "ミリグラム(組文字)"),
        "㎏": ("KG DISPOSÉ EN CARRÉ", "キログラム(組文字)"),
        "㏄": ("CC DISPOSÉ EN CARRÉ", "シーシー(組文字)"),
        "㎖": ("ML DISPOSÉ EN CARRÉ", "ミリリットル(組文字)"),
        "㎗": ("DL DISPOSÉ EN CARRÉ", "デシリットル(組文字)"),
        "㎐": ("HZ DISPOSÉ EN CARRÉ", "ヘルツ(組文字)"),
        "㎑": ("KHZ DISPOSÉ EN CARRÉ", "キロヘルツ(組文字)"),
        "㎒": ("MHZ DISPOSÉ EN CARRÉ", "メガヘルツ(組文字)"),
        "㎓": ("GHZ DISPOSÉ EN CARRÉ", "ギガヘルツ(組文字)"),
        "℃": ("DEGRÉ CELSIUS", "セ氏度"),
        "℉": ("DEGRÉ FAHRENHEIT", "カ氏度"),
        "±": ("SIGNE PLUS-OU-MOINS", "プラスマイナス"),
        "÷": ("SIGNE DE DIVISION", "除算記号"),
        "≠": ("PAS ÉGAL À", "ノットイコール"),
        "≈": ("PRESQUE ÉGAL À", "ほぼ等しい"),
        "≡": ("IDENTIQUE À", "合同"),
        "≤": ("INFÉRIEUR OU ÉGAL À", "小なりイコール"),
        "≥": ("SUPÉRIEUR OU ÉGAL À", "大なりイコール"),
        "¬": ("SIGNE NÉGATION", "否定"),
        "∧": ("ET LOGIQUE", "論理積"),
        "∨": ("OU LOGIQUE", "論理和"),
        "⊻": ("OU EXCLUSIF", "排他的論理和"),
        "∀": ("POUR TOUT", "全称記号"),
        "∃": ("IL EXISTE", "存在記号"),
        "∞": ("INFINI", "無限大"),
        "√": ("RACINE CARRÉE", "平方根"),
        "∛": ("RACINE CUBIQUE", "立方根"),
        "∜": ("RACINE QUATRIÈME", "四乗根"),
        "∏": ("PRODUIT DE LA FAMILLE", "総乗"),
        "∫": ("INTÉGRALE", "積分"),
        "∬": ("INTÉGRALE DOUBLE", "二重積分"),
        "∮": ("INTÉGRALE DE CONTOUR", "周回積分"),
        "∂": ("DÉRIVÉE PARTIELLE", "偏微分"),
        "∇": ("NABLA", "ナブラ"),
        "∈": ("APPARTIENT À", "属する"),
        "∉": ("N'APPARTIENT PAS À", "属さない"),
        "∋": ("CONTIENT COMME ÉLÉMENT", "元として含む"),
        "∌": ("NE CONTIENT PAS COMME ÉLÉMENT", "元として含まない"),
        "∩": ("INTERSECTION", "共通部分"),
        "∪": ("UNION", "和集合"),
        "⊂": ("SOUS-ENSEMBLE DE", "部分集合"),
        "⊃": ("SUR-ENSEMBLE DE", "上位集合"),
        "⊆": ("SOUS-ENSEMBLE DE OU ÉGAL À", "部分集合または等しい"),
        "⊇": ("SUR-ENSEMBLE DE OU ÉGAL À", "上位集合または等しい"),
        "⊄": ("PAS UN SOUS-ENSEMBLE DE", "部分集合でない"),
        "⊅": ("PAS UN SUR-ENSEMBLE DE", "上位集合でない"),
        "∝": ("PROPORTIONNEL À", "比例"),
        "∴": ("PAR CONSÉQUENT", "ゆえに"),
        "∵": ("PARCE QUE", "なぜならば"),
        "⊥": ("TAQUET VERS LE HAUT", "垂直"),
        "∠": ("ANGLE", "角"),
        "↔": ("FLÈCHE GAUCHE-DROITE", "左右矢印"),
        "↕": ("FLÈCHE HAUT-BAS", "上下矢印"),
        "↖": ("FLÈCHE NORD-OUEST", "左上矢印"),
        "↘": ("FLÈCHE SUD-EST", "右下矢印"),
        "↙": ("FLÈCHE SUD-OUEST", "左下矢印"),
        "⇐": ("DOUBLE FLÈCHE VERS LA GAUCHE", "左向き二重矢印"),
        "⇑": ("DOUBLE FLÈCHE VERS LE HAUT", "上向き二重矢印"),
        "⇒": ("DOUBLE FLÈCHE VERS LA DROITE", "右向き二重矢印(ならば)"),
        "⇓": ("DOUBLE FLÈCHE VERS LE BAS", "下向き二重矢印"),
        "⇔": ("DOUBLE FLÈCHE GAUCHE-DROITE", "左右二重矢印(同値)"),
        "⇕": ("DOUBLE FLÈCHE HAUT-BAS", "上下二重矢印"),
        "↩": ("FLÈCHE VERS LA GAUCHE À CROCHET", "左向きかぎ付き矢印"),
        "↪": ("FLÈCHE VERS LA DROITE À CROCHET", "右向きかぎ付き矢印"),
        "➔": ("FLÈCHE VERS LA DROITE ÉPAISSE À POINTE LARGE", "太い右向き矢印(幅広の先)"),
        "➜": ("FLÈCHE VERS LA DROITE ÉPAISSE À POINTE ARRONDIE", "太い右向き矢印(丸い先)"),
        "➝": ("FLÈCHE VERS LA DROITE À POINTE EN TRIANGLE", "右向き三角矢印"),
        "➞": ("FLÈCHE VERS LA DROITE ÉPAISSE À POINTE EN TRIANGLE", "太い右向き三角矢印"),
        "➟": ("FLÈCHE VERS LA DROITE À POINTE EN TRIANGLE ET À TRAITS DISCONTINUS", "破線の右向き三角矢印"),
        "➠": ("FLÈCHE VERS LA DROITE ÉPAISSE À POINTE EN TRIANGLE ET À TRAITS DISCONTINUS", "太い破線の右向き三角矢印"),
        "♩": ("NOTE NOIRE", "四分音符"),
        "♫": ("DEUX CROCHES RAMÉES", "連桁付き八分音符"),
        "♬": ("DEUX DOUBLES CROCHES RAMÉES", "連桁付き十六分音符"),
        "♭": ("BÉMOL", "フラット"),
        "♮": ("BÉCARRE", "ナチュラル"),
        "♯": ("DIÈSE", "シャープ"),
        "\u{1D11E}": ("SYMBOLE MUSICAL CLÉ DE SOL", "ト音記号"),
        "\u{1D122}": ("SYMBOLE MUSICAL CLÉ DE FA", "ヘ音記号"),
        "\u{1D12A}": ("SYMBOLE MUSICAL DOUBLE DIÈSE", "ダブルシャープ"),
        "\u{1D12B}": ("SYMBOLE MUSICAL DOUBLE BÉMOL", "ダブルフラット"),
        // 電気(4035)。オーム記号 U+2126 は Swift の文字列比較で Ω(U+03A9)と同じになるので、ここでなく scalarNames に置く
        // フランス語名は ISO/IEC 10646 のフランス語版(hapax.qc.ca の ListeNoms-17.0.0.txt)による
        "\u{2393}": ("SYMBOLE COURANT CONTINU FORME DEUX", "直流"),
        "\u{23E4}": ("RECTITUDE", "直流(1本線)・真直度"),
        "\u{23E6}": ("COURANT ALTERNATIF", "交流"),
        "\u{223F}": ("SINUSOÏDE", "正弦波(交流)"),
        "\u{23DA}": ("MISE À LA TERRE", "アース(接地)"),
        "\u{23DB}": ("FUSIBLE", "ヒューズ"),
        "\u{23E7}": ("INTERSECTION ÉLECTRIQUE", "電気的交差(結線)"),
        "\u{2301}": ("FLÈCHE ÉLECTRIQUE", "電気矢印"),
        "\u{23E8}": ("SYMBOLE EXPOSANT DÉCIMAL", "10のべき乗"),
        "\u{23FB}": ("SYMBOLE MISE SOUS TENSION", "電源(オン・オフ)"),
        "\u{23FC}": ("SYMBOLE MARCHE-ARRÊT", "電源オン・オフ"),
        "\u{23FD}": ("SYMBOLE MISE EN MARCHE", "電源オン"),
        "\u{2B58}": ("CERCLE ÉPAIS", "電源オフ(太い丸)"),
        "\u{23FE}": ("SYMBOLE MISE EN VEILLE", "スリープ"),
        "\u{26A1}": ("SIGNAL DE HAUTE TENSION", "高電圧"),
        "\u{2127}": ("SYMBOLE OHM RENVERSÉ", "モー(コンダクタンス)"),
        "\u{00B5}": ("SYMBOLE MICRO", "マイクロ記号"),
        "\u{1F50C}": ("FICHE ÉLECTRIQUE", "電源プラグ"),
        "\u{1F50B}": ("PILE", "電池"),
        "\u{1FAAB}": ("BATTERIE FAIBLE", "電池残量低下"),
        "©": ("SYMBOLE COPYRIGHT", "著作権記号"),
        "®": ("SYMBOLE MARQUE DÉPOSÉE", "登録商標記号"),
        "①": ("CHIFFRE UN CERCLÉ", "丸付き数字1"),
        "②": ("CHIFFRE DEUX CERCLÉ", "丸付き数字2"),
        "③": ("CHIFFRE TROIS CERCLÉ", "丸付き数字3"),
        "④": ("CHIFFRE QUATRE CERCLÉ", "丸付き数字4"),
        "⑤": ("CHIFFRE CINQ CERCLÉ", "丸付き数字5"),
        "⑥": ("CHIFFRE SIX CERCLÉ", "丸付き数字6"),
        "⑦": ("CHIFFRE SEPT CERCLÉ", "丸付き数字7"),
        "⑧": ("CHIFFRE HUIT CERCLÉ", "丸付き数字8"),
        "⑨": ("CHIFFRE NEUF CERCLÉ", "丸付き数字9"),
        "⑩": ("NOMBRE DIX CERCLÉ", "丸付き数字10"),
        "⑪": ("NOMBRE ONZE CERCLÉ", "丸付き数字11"),
        "⑫": ("NOMBRE DOUZE CERCLÉ", "丸付き数字12"),
        "⑬": ("NOMBRE TREIZE CERCLÉ", "丸付き数字13"),
        "⑭": ("NOMBRE QUATORZE CERCLÉ", "丸付き数字14"),
        "⑮": ("NOMBRE QUINZE CERCLÉ", "丸付き数字15"),
        "⑯": ("NOMBRE SEIZE CERCLÉ", "丸付き数字16"),
        "⑰": ("NOMBRE DIX-SEPT CERCLÉ", "丸付き数字17"),
        "⑱": ("NOMBRE DIX-HUIT CERCLÉ", "丸付き数字18"),
        "⑲": ("NOMBRE DIX-NEUF CERCLÉ", "丸付き数字19"),
        "⑳": ("NOMBRE VINGT CERCLÉ", "丸付き数字20"),
        "㉑": ("NOMBRE VINGT ET UN CERCLÉ", "丸付き数字21"),
        "㉒": ("NOMBRE VINGT-DEUX CERCLÉ", "丸付き数字22"),
        "㉓": ("NOMBRE VINGT-TROIS CERCLÉ", "丸付き数字23"),
        "㉔": ("NOMBRE VINGT-QUATRE CERCLÉ", "丸付き数字24"),
        "㉕": ("NOMBRE VINGT-CINQ CERCLÉ", "丸付き数字25"),
        "㉖": ("NOMBRE VINGT-SIX CERCLÉ", "丸付き数字26"),
        "㉗": ("NOMBRE VINGT-SEPT CERCLÉ", "丸付き数字27"),
        "㉘": ("NOMBRE VINGT-HUIT CERCLÉ", "丸付き数字28"),
        "㉙": ("NOMBRE VINGT-NEUF CERCLÉ", "丸付き数字29"),
        "㉚": ("NOMBRE TRENTE CERCLÉ", "丸付き数字30"),
        "Ⓐ": ("LETTRE MAJUSCULE LATINE A CERCLÉE", "丸付きラテン大文字 A"),
        "Ⓑ": ("LETTRE MAJUSCULE LATINE B CERCLÉE", "丸付きラテン大文字 B"),
        "Ⓒ": ("LETTRE MAJUSCULE LATINE C CERCLÉE", "丸付きラテン大文字 C"),
        "Ⓓ": ("LETTRE MAJUSCULE LATINE D CERCLÉE", "丸付きラテン大文字 D"),
        "Ⓔ": ("LETTRE MAJUSCULE LATINE E CERCLÉE", "丸付きラテン大文字 E"),
        "Ⓕ": ("LETTRE MAJUSCULE LATINE F CERCLÉE", "丸付きラテン大文字 F"),
        "Ⓖ": ("LETTRE MAJUSCULE LATINE G CERCLÉE", "丸付きラテン大文字 G"),
        "Ⓗ": ("LETTRE MAJUSCULE LATINE H CERCLÉE", "丸付きラテン大文字 H"),
        "Ⓘ": ("LETTRE MAJUSCULE LATINE I CERCLÉE", "丸付きラテン大文字 I"),
        "Ⓙ": ("LETTRE MAJUSCULE LATINE J CERCLÉE", "丸付きラテン大文字 J"),
        "Ⓚ": ("LETTRE MAJUSCULE LATINE K CERCLÉE", "丸付きラテン大文字 K"),
        "Ⓛ": ("LETTRE MAJUSCULE LATINE L CERCLÉE", "丸付きラテン大文字 L"),
        "Ⓜ": ("LETTRE MAJUSCULE LATINE M CERCLÉE", "丸付きラテン大文字 M"),
        "Ⓝ": ("LETTRE MAJUSCULE LATINE N CERCLÉE", "丸付きラテン大文字 N"),
        "Ⓞ": ("LETTRE MAJUSCULE LATINE O CERCLÉE", "丸付きラテン大文字 O"),
        "Ⓟ": ("LETTRE MAJUSCULE LATINE P CERCLÉE", "丸付きラテン大文字 P"),
        "Ⓠ": ("LETTRE MAJUSCULE LATINE Q CERCLÉE", "丸付きラテン大文字 Q"),
        "Ⓡ": ("LETTRE MAJUSCULE LATINE R CERCLÉE", "丸付きラテン大文字 R"),
        "Ⓢ": ("LETTRE MAJUSCULE LATINE S CERCLÉE", "丸付きラテン大文字 S"),
        "Ⓣ": ("LETTRE MAJUSCULE LATINE T CERCLÉE", "丸付きラテン大文字 T"),
        "Ⓤ": ("LETTRE MAJUSCULE LATINE U CERCLÉE", "丸付きラテン大文字 U"),
        "Ⓥ": ("LETTRE MAJUSCULE LATINE V CERCLÉE", "丸付きラテン大文字 V"),
        "Ⓦ": ("LETTRE MAJUSCULE LATINE W CERCLÉE", "丸付きラテン大文字 W"),
        "Ⓧ": ("LETTRE MAJUSCULE LATINE X CERCLÉE", "丸付きラテン大文字 X"),
        "Ⓨ": ("LETTRE MAJUSCULE LATINE Y CERCLÉE", "丸付きラテン大文字 Y"),
        "Ⓩ": ("LETTRE MAJUSCULE LATINE Z CERCLÉE", "丸付きラテン大文字 Z"),
        "ⓐ": ("LETTRE MINUSCULE LATINE A CERCLÉE", "丸付きラテン小文字 a"),
        "ⓑ": ("LETTRE MINUSCULE LATINE B CERCLÉE", "丸付きラテン小文字 b"),
        "ⓒ": ("LETTRE MINUSCULE LATINE C CERCLÉE", "丸付きラテン小文字 c"),
        "ⓓ": ("LETTRE MINUSCULE LATINE D CERCLÉE", "丸付きラテン小文字 d"),
        "ⓔ": ("LETTRE MINUSCULE LATINE E CERCLÉE", "丸付きラテン小文字 e"),
        "ⓕ": ("LETTRE MINUSCULE LATINE F CERCLÉE", "丸付きラテン小文字 f"),
        "ⓖ": ("LETTRE MINUSCULE LATINE G CERCLÉE", "丸付きラテン小文字 g"),
        "ⓗ": ("LETTRE MINUSCULE LATINE H CERCLÉE", "丸付きラテン小文字 h"),
        "ⓘ": ("LETTRE MINUSCULE LATINE I CERCLÉE", "丸付きラテン小文字 i"),
        "ⓙ": ("LETTRE MINUSCULE LATINE J CERCLÉE", "丸付きラテン小文字 j"),
        "ⓚ": ("LETTRE MINUSCULE LATINE K CERCLÉE", "丸付きラテン小文字 k"),
        "ⓛ": ("LETTRE MINUSCULE LATINE L CERCLÉE", "丸付きラテン小文字 l"),
        "ⓜ": ("LETTRE MINUSCULE LATINE M CERCLÉE", "丸付きラテン小文字 m"),
        "ⓝ": ("LETTRE MINUSCULE LATINE N CERCLÉE", "丸付きラテン小文字 n"),
        "ⓞ": ("LETTRE MINUSCULE LATINE O CERCLÉE", "丸付きラテン小文字 o"),
        "ⓟ": ("LETTRE MINUSCULE LATINE P CERCLÉE", "丸付きラテン小文字 p"),
        "ⓠ": ("LETTRE MINUSCULE LATINE Q CERCLÉE", "丸付きラテン小文字 q"),
        "ⓡ": ("LETTRE MINUSCULE LATINE R CERCLÉE", "丸付きラテン小文字 r"),
        "ⓢ": ("LETTRE MINUSCULE LATINE S CERCLÉE", "丸付きラテン小文字 s"),
        "ⓣ": ("LETTRE MINUSCULE LATINE T CERCLÉE", "丸付きラテン小文字 t"),
        "ⓤ": ("LETTRE MINUSCULE LATINE U CERCLÉE", "丸付きラテン小文字 u"),
        "ⓥ": ("LETTRE MINUSCULE LATINE V CERCLÉE", "丸付きラテン小文字 v"),
        "ⓦ": ("LETTRE MINUSCULE LATINE W CERCLÉE", "丸付きラテン小文字 w"),
        "ⓧ": ("LETTRE MINUSCULE LATINE X CERCLÉE", "丸付きラテン小文字 x"),
        "ⓨ": ("LETTRE MINUSCULE LATINE Y CERCLÉE", "丸付きラテン小文字 y"),
        "ⓩ": ("LETTRE MINUSCULE LATINE Z CERCLÉE", "丸付きラテン小文字 z"),
    ]

    /// 正準等価の字(Swift の String では同じ字になる)をコードポイントで引き分ける表。names より先に見る
    static let scalarNames: [UInt32: (french: String, japanese: String)] = [
        0x2126: ("SYMBOLE OHM", "オーム記号"),
    ]

    /// 吹き出しの文。1 行め=コードポイント(複数の字からなる記号は空白で区切って並べる)。leading があれば(通貨コード等)その後ろに足す
    static func inspectText(for symbol: String, leading: String? = nil) -> String? {
        // 両方打って 1 つ戻るキー(開き‸閉じ。3976)は、開きと閉じの説明を 1 行あけて別々に出す。
        // フランスの « » のように細い空白も入れるキーは、その空白の説明も 1 回だけ挟む(3977)
        // 印はショートカットの ShortcutCursorMarker.marker と同じ字(このファイルはアプリ本体にも入るので字で書く)
        let cursorMarker: Character = "‸"
        if symbol.contains(cursorMarker) {
            var seen = Set<Character>()
            let characters = symbol.filter { $0 != cursorMarker && seen.insert($0).inserted }.map(String.init)
            let texts = characters.compactMap { inspectText(for: $0) }
            return texts.count == characters.count && !texts.isEmpty ? texts.joined(separator: "\n\n") : leading
        }
        let singleScalar = symbol.unicodeScalars.count == 1 ? symbol.unicodeScalars.first?.value : nil
        guard let entry = singleScalar.flatMap({ scalarNames[$0] }) ?? names[symbol] else {
            return leading
        }
        let codePoints = symbol.unicodeScalars.map { String(format: "U+%04X", $0.value) }.joined(separator: " ")
        let firstLine = leading.map { "\(codePoints)  \($0)" } ?? codePoints
        return "\(firstLine)\n\(entry.french)\n\(entry.japanese)"
    }
}

#if canImport(UIKit)
import UIKit

/// 絵文字面の絵文字を画像ファイルから描くための置き場(3873)。
///
/// iOS の文字描画は、一度描いたカラー絵文字の展開画像(24pt を 3 倍の解像度で約 56KB)をプロセスが終わるまで持ち続ける。
/// キーボードで絵文字のカテゴリーを見て回ると、見た絵文字の数だけ footprint が増えた(実機 11-23: 390 個で +22MB)。
/// アプリ本体が絵文字を同じ大きさ・同じ解像度で画像にして共有フォルダーに置き、キーボードはそれを貼る。
/// キーボードのプロセスでは文字描画を通らないので、メモリは画面に見えているセルの分で頭打ちになる。
/// 画像が無い・古い(iOS の更新で絵文字の絵が変わった)ときは、今までどおり文字として描く。
enum EmojiTileStore {
    static let fontSize: CGFloat = 24
    /// 絵文字セルの高さ(pt。KeyboardRootView の compactEmojiKeyHeight と同じ)。画像はこの高さで作る
    static let cellHeight: CGFloat = 28
    static let formatVersion = 2

    struct Manifest: Codable, Equatable {
        var formatVersion: Int
        var systemVersion: String
        var scale: Int
        var fontSize: Int
        var cellHeight: Int
        var count: Int
    }

    /// 絵文字面に出る絵文字(カテゴリーの順、重複なし)。
    static let allEmojis: [String] = {
        var seen = Set<String>()
        return (AppleEmojiCatalog.people + AppleEmojiCatalog.nature + AppleEmojiCatalog.foodAndDrink + AppleEmojiCatalog.activity
            + AppleEmojiCatalog.travelAndPlaces + AppleEmojiCatalog.objects + AppleEmojiCatalog.symbols + AppleEmojiCatalog.flags)
            .filter { seen.insert($0).inserted }
    }()

    static func currentManifest(scale: CGFloat) -> Manifest {
        Manifest(
            formatVersion: formatVersion,
            systemVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            scale: Int(scale.rounded()),
            fontSize: Int(fontSize),
            cellHeight: Int(cellHeight),
            count: allEmojis.count
        )
    }

    static func directory(container: URL) -> URL {
        container.appendingPathComponent("Library/Caches/EmojiTiles", isDirectory: true)
    }

    /// ファイル名は絵文字の符号位置を 16 進で並べたもの(1f600.png、1f1ef-1f1f5.png)。
    static func fileName(for emoji: String) -> String {
        emoji.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: "-") + ".png"
    }

    private static func manifestURL(in directory: URL) -> URL {
        directory.appendingPathComponent("manifest.json")
    }

    /// 置いてある画像が今の iOS・解像度・絵文字の一覧のものなら、そのフォルダーを返す。
    static func validDirectory(container: URL, scale: CGFloat) -> URL? {
        let directory = directory(container: container)
        guard let data = try? Data(contentsOf: manifestURL(in: directory)),
            let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
            manifest == currentManifest(scale: scale) else {
            return nil
        }
        return directory
    }

    /// 画像を読む。システムの画像キャッシュに載らないよう、名前でなくファイルの中身から作る。
    static func image(for emoji: String, in directory: URL, scale: CGFloat) -> UIImage? {
        let url = directory.appendingPathComponent(fileName(for: emoji))
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return nil
        }
        return UIImage(data: data, scale: scale)
    }

    /// 1 個の絵文字を、セルと同じ高さのラベルに文字として描いて画像にする。キーボードの絵文字セルと同じ描き方なので、
    /// 同じ絵になる(文字列を直接描くと、ラベルとは絵の縦の位置と大きさが 1 画素ほど違った)。メインスレッドで呼ぶ。
    static func makeRenderLabel() -> UILabel {
        let label = UILabel()
        label.font = .systemFont(ofSize: fontSize)
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = false
        return label
    }

    static func renderTile(_ emoji: String, scale: CGFloat, label: UILabel) -> UIImage? {
        label.text = emoji
        let width = ceil(label.intrinsicContentSize.width * scale) / scale
        guard width > 0 else {
            return nil
        }
        label.frame = CGRect(x: 0, y: 0, width: width, height: cellHeight)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: label.bounds.size, format: format).image { context in
            label.layer.render(in: context.cgContext)
        }
    }

    /// 作り直しの準備: 古い画像を消してフォルダーを作る。そろっていて作り直しが要らなければ nil。
    static func prepareForGeneration(container: URL, scale: CGFloat) -> URL? {
        guard validDirectory(container: container, scale: scale) == nil else {
            return nil
        }
        let directory = directory(container: container)
        try? FileManager.default.removeItem(at: directory)
        guard (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)) != nil else {
            return nil
        }
        return directory
    }

    static func write(_ image: UIImage, for emoji: String, in directory: URL) {
        guard let data = image.pngData() else {
            return
        }
        try? data.write(to: directory.appendingPathComponent(fileName(for: emoji)), options: .atomic)
    }

    /// 目録を書く。目録は最後に書くので、途中で止められた半端な状態を「そろっている」と見なさない。
    @discardableResult
    static func finishGeneration(directory: URL, scale: CGFloat) -> Bool {
        guard let data = try? JSONEncoder().encode(currentManifest(scale: scale)) else {
            return false
        }
        return (try? data.write(to: manifestURL(in: directory), options: .atomic)) != nil
    }

    /// 画像が無い・古いときに、その場で全部作る(テスト用)。作ったら true。メインスレッドで呼ぶ。
    @discardableResult
    static func generateIfNeeded(container: URL, scale: CGFloat) -> Bool {
        guard let directory = prepareForGeneration(container: container, scale: scale) else {
            return false
        }
        let label = makeRenderLabel()
        for emoji in allEmojis {
            autoreleasepool {
                if let image = renderTile(emoji, scale: scale, label: label) {
                    write(image, for: emoji, in: directory)
                }
            }
        }
        return finishGeneration(directory: directory, scale: scale)
    }

    /// アプリ本体の側: 画像が無い・古いときに、少しずつ作る。描くのはメインスレッド(ラベルは UIKit の部品)で 1 回に少数だけ、
    /// PNG への変換と書き込みは裏で行ない、書き終えてから次の組を描く(画面の動きを止めない)。メインスレッドで呼ぶ。
    static func generateInBatchesIfNeeded(scale: CGFloat, batchSize: Int = 12, completion: @escaping (Bool) -> Void) {
        let queue = DispatchQueue(label: "emoji-tile-generation", qos: .utility)
        queue.async {
            guard let container = sharedContainer(), let directory = prepareForGeneration(container: container, scale: scale) else {
                DispatchQueue.main.async { completion(false) }
                return
            }
            let emojis = allEmojis
            DispatchQueue.main.async {
                let label = makeRenderLabel()
                func renderBatch(from start: Int) {
                    let end = min(emojis.count, start + batchSize)
                    var rendered: [(String, UIImage)] = []
                    rendered.reserveCapacity(end - start)
                    for emoji in emojis[start..<end] {
                        if let image = renderTile(emoji, scale: scale, label: label) {
                            rendered.append((emoji, image))
                        }
                    }
                    queue.async {
                        for (emoji, image) in rendered {
                            autoreleasepool { write(image, for: emoji, in: directory) }
                        }
                        if end < emojis.count {
                            DispatchQueue.main.async { renderBatch(from: end) }
                        } else {
                            let finished = finishGeneration(directory: directory, scale: scale)
                            DispatchQueue.main.async { completion(finished) }
                        }
                    }
                }
                renderBatch(from: 0)
            }
        }
    }

    // キーボードの側: 画像のフォルダーはプロセスで 1 回だけ調べる(共有フォルダーの場所の問い合わせとファイル読みを
    // 絵文字面を開くたびに繰り返さない)。アプリ本体が後から作り直しても、このプロセスが終わるまでは前の判定のまま
    private static var keyboardDirectoryResolved = false
    private static var keyboardDirectoryCache: URL?

    static func keyboardDirectory(scale: CGFloat) -> URL? {
        if !keyboardDirectoryResolved {
            keyboardDirectoryResolved = true
            keyboardDirectoryCache = sharedContainer().flatMap { validDirectory(container: $0, scale: scale) }
        }
        return keyboardDirectoryCache
    }

    /// 共有フォルダー(App Group)。アプリ本体とキーボードの Info.plist に同じ ID が入っている。
    static func sharedContainer() -> URL? {
        guard let appGroupID = Bundle.main.object(forInfoDictionaryKey: "EcrituAppGroupIdentifier") as? String, !appGroupID.isEmpty else {
            return nil
        }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
    }

    /// 診断ログ用。
    static var keyboardStatusText: String {
        keyboardDirectoryResolved ? (keyboardDirectoryCache == nil ? "なし" : "あり") : "未確認"
    }
}

#endif
