import UIKit

// App Store スクリーンショット撮影用の、入力欄だけのアプリ(シミュレーター専用。出荷物ではない)。
// capture-page.html と同じ見た目(見出し「メモ」+角丸の入力欄)で、起動と同時に入力欄に入ってキーボードを出す。
// iPad のシミュレーターでは、Safari はページの autofocus でキーボードを出さず、ホーム画面に追加したページ(web クリップ)を
// 写しても白い画面になるので、これを使う(appstore/screenshots-plan.md の「iPad」の節。4016)。
// 組み立て: appstore/memo-host/build.sh

final class MemoViewController: UIViewController {
    private let titleLabel = UILabel()
    private let textView = UITextView()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .white
        overrideUserInterfaceStyle = .light

        titleLabel.text = "メモ"
        titleLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        titleLabel.textColor = UIColor(white: 0.2, alpha: 1)

        textView.font = .systemFont(ofSize: 22)
        textView.textColor = UIColor(white: 0.07, alpha: 1)
        textView.backgroundColor = .white
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 8, bottom: 12, right: 8)
        textView.layer.borderWidth = 1
        textView.layer.borderColor = UIColor(white: 0.8, alpha: 1).cgColor
        textView.layer.cornerRadius = 12
        // 入力補助(予測変換の帯・自動修正)は出さない。キーボードの上に純正の帯が写らないようにする
        textView.autocorrectionType = .no
        textView.spellCheckingType = .no
        textView.inputAssistantItem.leadingBarButtonGroups = []
        textView.inputAssistantItem.trailingBarButtonGroups = []

        for subview in [titleLabel, textView] as [UIView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: guide.topAnchor, constant: 24),
            titleLabel.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 24),
            textView.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 12),
            textView.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 24),
            textView.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -24),
            textView.heightAnchor.constraint(equalToConstant: 180),
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.textView.becomeFirstResponder()
        }
    }
}

final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = MemoViewController()
        window.makeKeyAndVisible()
        self.window = window
        return true
    }
}

UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(AppDelegate.self))
