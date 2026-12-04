// YunX iOS —— App 委托：承接「后台下载完成」事件（后台 URLSession 的收尾入口）
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        ChunkedDownloader.shared.handleEventsForBackground(completionHandler)
    }
}
