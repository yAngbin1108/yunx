//
//  SandboxBridge.m
//  云析 · 应用数据读取
//

#import "SandboxBridge.h"
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <xpc/xpc.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/sysctl.h>

// ── libsystem_containermanager 的私有符号 ────────────────────────────────
typedef void *(*cq_create_fn)(void);
typedef void (*cq_set_class_fn)(void *, uint64_t);
typedef void (*cq_set_group_ids_fn)(void *, xpc_object_t);
typedef void (*cq_set_flags_fn)(void *, uint64_t);
typedef void (*cq_set_part_fn)(void *, uint64_t);
typedef void *(*cq_get_result_fn)(void *);
typedef void (*cq_free_fn)(void *);
typedef char *(*cq_copy_token_fn)(void *);
typedef int64_t (*sx_consume_fn)(const char *);
typedef int (*sx_release_fn)(int64_t);

static __thread char g_lastError[512];

static void wq_set_error(int code, const char *detail) {
    snprintf(g_lastError, sizeof(g_lastError), "%s(%d)", detail ? detail : "", code);
}

NSString *wq_last_error(void) {
    return g_lastError[0] ? [NSString stringWithUTF8String:g_lastError] : @"";
}

BOOL wq_supported(void) {
    NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
    // worse_query 从 iOS 26 起存在；27.3 beta2 被修，运行时由授权结果决定
    return v.majorVersion >= 26;
}

static BOOL wq_viable_target(const char *path) {
    if (!path || path[0] != '/') return NO;
    struct stat st;
    if (lstat(path, &st) != 0) return NO;
    NSString *p = [NSString stringWithUTF8String:path];
    if ([p isEqualToString:@"/"] || [p isEqualToString:@"/private/var"] || [p isEqualToString:@"/var"]) return NO;
    if ([p containsString:@"../"]) return NO;
    return YES;
}

int64_t wq_grant(const char *target, const char *group) {
    if (!wq_viable_target(target)) { wq_set_error(-255, "目标路径不可用"); return -255; }
    if (!group || !group[0]) { wq_set_error(-1, "没有 App Group"); return -1; }

    NSFileManager *files = [NSFileManager defaultManager];
    NSURL *groupRoot = [files containerURLForSecurityApplicationGroupIdentifier:
                        [NSString stringWithUTF8String:group]];
    if (!groupRoot) {
        wq_set_error(-1, "签名缺少 App Group（免费证书不支持）");
        return -1;
    }
    NSString *caches = [[groupRoot URLByAppendingPathComponent:@"Library/Caches"] path];

    void *mgr = dlopen("/usr/lib/system/libsystem_containermanager.dylib", RTLD_NOW | RTLD_LOCAL);
    if (!mgr) { wq_set_error(-2, "无法加载 containermanager"); return -2; }

    cq_create_fn q_create = (cq_create_fn)dlsym(mgr, "container_query_create");
    cq_set_class_fn q_set_class = (cq_set_class_fn)dlsym(mgr, "container_query_set_class");
    cq_set_group_ids_fn q_set_groups = (cq_set_group_ids_fn)dlsym(mgr, "container_query_set_group_identifiers");
    cq_set_flags_fn q_set_flags = (cq_set_flags_fn)dlsym(mgr, "container_query_operation_set_flags");
    cq_set_part_fn q_set_part = (cq_set_part_fn)dlsym(mgr, "container_query_operation_set_part");
    cq_get_result_fn q_result = (cq_get_result_fn)dlsym(mgr, "container_query_get_single_result");
    cq_free_fn q_free = (cq_free_fn)dlsym(mgr, "container_query_free");
    cq_copy_token_fn q_token = (cq_copy_token_fn)dlsym(mgr, "container_copy_sandbox_token");
    sx_consume_fn consume = (sx_consume_fn)dlsym(RTLD_DEFAULT, "sandbox_extension_consume");

    if (!q_create || !q_set_class || !q_set_groups || !q_set_flags || !q_set_part ||
        !q_result || !q_free || !q_token || !consume) {
        dlclose(mgr);
        wq_set_error(-2, "系统接口缺失（此版本可能已修补）");
        return -2;
    }

    void *query = q_create();
    if (!query) { dlclose(mgr); wq_set_error(-3, "query 创建失败"); return -3; }

    q_set_class(query, 7);                       // class 7 = App Group
    xpc_object_t id = xpc_string_create(group);
    q_set_groups(query, id);
    q_set_part(query, 3);                        // part 3 = Library/Caches

    // iOS 26.x 与 27.x 的 flags 不同，先后都试一遍
    uint64_t flagSets[2] = { 0x0000000800000000ULL, 0x0000008000000000ULL };
    int64_t handle = -5;
    char *token = NULL;

    for (int attempt = 0; attempt < 2 && handle < 0; attempt++) {
        q_set_flags(query, flagSets[attempt]);

        [files removeItemAtPath:caches error:nil];
        if (![files createSymbolicLinkAtPath:caches
                         withDestinationPath:[NSString stringWithUTF8String:target]
                                       error:nil]) {
            wq_set_error(-4, "无法在 App Group 里创建符号链接");
            handle = -4;
            break;
        }

        void *result = q_result(query);
        if (!result) {
            [files removeItemAtPath:caches error:nil];
            [files createDirectoryAtPath:caches withIntermediateDirectories:NO attributes:nil error:nil];
            handle = (attempt == 0) ? -5 : handle;
            continue;
        }
        token = q_token(result);
        if (!token) {
            [files removeItemAtPath:caches error:nil];
            [files createDirectoryAtPath:caches withIntermediateDirectories:NO attributes:nil error:nil];
            handle = (attempt == 0) ? -6 : handle;
            continue;
        }
        handle = consume(token);
        free(token);
        if (handle < 0 && attempt == 0) {
            [files removeItemAtPath:caches error:nil];
            [files createDirectoryAtPath:caches withIntermediateDirectories:NO attributes:nil error:nil];
        }
    }

    q_free(query);
    // ARC 禁止显式 release，走函数指针调用（失败就不释放，量级可以忽略）
    void (*xpcRelease)(xpc_object_t) = (void (*)(xpc_object_t))dlsym(RTLD_DEFAULT, "xpc_release");
    if (id && xpcRelease) xpcRelease(id);
    dlclose(mgr);

    // 恢复干净的 Caches 目录（句柄已经拿到，替换不影响已授予的权限）
    [files removeItemAtPath:caches error:nil];
    [files createDirectoryAtPath:caches withIntermediateDirectories:NO attributes:nil error:nil];

    if (handle < 0) {
        wq_set_error((int)handle, handle == -5 ? "系统拒绝了容器查询（可能已修补）" : "授权失败");
    }
    return handle;
}

void wq_release(int64_t handle) {
    if (handle <= 0) return;
    sx_release_fn releaseFn = (sx_release_fn)dlsym(RTLD_DEFAULT, "sandbox_extension_release");
    if (releaseFn) releaseFn(handle);
}

// ── 已安装应用枚举（LSApplicationWorkspace，公开可调的私有类）──────────────
NSArray<NSDictionary<NSString *, NSString *> *> *wq_installed_apps(void) {
    NSMutableArray *list = [NSMutableArray array];

    Class workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
    if (!workspaceClass) return list;

    id workspace = [workspaceClass performSelector:@selector(defaultWorkspace)];
    if (!workspace) return list;

    NSArray *apps = [workspace performSelector:@selector(allInstalledApplications)];
    if (![apps isKindOfClass:[NSArray class]]) return list;

    for (id proxy in apps) {
        @try {
            NSString *bundleID = [proxy valueForKey:@"applicationIdentifier"];
            NSString *name = [proxy valueForKey:@"localizedName"];
            NSURL *dataURL = [proxy valueForKey:@"dataContainerURL"];
            if (![bundleID isKindOfClass:[NSString class]] || bundleID.length == 0) continue;

            NSString *path = [dataURL isKindOfClass:[NSURL class]] ? [(NSURL *)dataURL path] : @"";
            if (path.length == 0) continue;
            if (![name isKindOfClass:[NSString class]] || name.length == 0) name = bundleID;

            [list addObject:@{ @"bundleID": bundleID,
                               @"name": name,
                               @"dataPath": path }];
        } @catch (NSException *e) {
            continue;
        }
    }

    [list sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"name"] localizedStandardCompare:b[@"name"]];
    }];
    return list;
}
