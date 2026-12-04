// YunX iOS —— 下载并发连接数的全局读取点（由 App 启动时注入 SettingsStore 的值）
import Foundation

enum ConnectionsStore {
    /// 每文件分片连接数；默认 32，迅雷在 connections(for:) 里单独封顶 8
    nonisolated(unsafe) static var value: Int = 32
}
