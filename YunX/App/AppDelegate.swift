// YunX iOS —— App 委托：进入后台时给下载引擎申请后台执行时间
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // List / Form 的滚动背景交给 AppBackground，iOS 15 没有 scrollContentBackground(.hidden)
        UITableView.appearance().backgroundColor = .clear
        return true
    }

    func application(_ application: UIApplication,
                     handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        // 当前使用前台会话 + beginBackgroundTask 保活，这里无需处理
        completionHandler()
    }
}
