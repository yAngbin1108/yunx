//
//  SandboxBridge.h
//  云析 · 应用数据读取（worse_query 机制的独立实现）
//
//  原理（公开描述，非抄代码）：
//   1. container_query 申请「本 App 的 App Group」Library/Caches 这一段（class 7 / part 3）；
//   2. 把 <group>/Library/Caches 换成指向目标目录的符号链接；
//   3. 拿到该容器的 sandbox token 并 consume —— 沙盒扩展按路径解析符号链接，
//      于是目标目录整棵子树都获得了读权限；
//   4. 立刻删掉符号链接并恢复空目录，权限句柄仍然有效直到 release。
//
//  只读实现：不提供写入/删除 API，避免误伤别人的数据。
//

#ifndef SandboxBridge_h
#define SandboxBridge_h

#import <Foundation/Foundation.h>
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

/// 当前系统是否具备 worse_query 通道（iOS 26.0+；27.3 beta2 起被 Apple 修掉）
BOOL wq_supported(void);

/// 申请某个绝对路径的读权限；返回 >0 的句柄，失败返回负数错误码。
/// group 传本 App 的 App Group 标识（必须与 entitlements 一致）。
int64_t wq_grant(const char *target, const char *group);

/// 释放句柄
void wq_release(int64_t handle);

/// 上一次失败的错误说明（UI 直接用）
NSString *wq_last_error(void);

/// 已安装应用列表：[{ bundleID, name, dataPath }]
NSArray<NSDictionary<NSString *, NSString *> *> *wq_installed_apps(void);

NS_ASSUME_NONNULL_END

#endif /* SandboxBridge_h */
