#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

// ============================================================
//  AutoWiFiBT  v1.0.4  —— 无 Hook 轮询版
//  连接蓝牙设备 -> 开 WiFi；断开 -> 关WiFi/恢复原状态
//  宿主: SpringBoard   兼容: iOS 15/16 rootless
//
//  为什么改成轮询：
//  iOS 16 上 hook BluetoothDevice / SBBluetoothController 这类私有类，
//  在 SpringBoard 加载 dylib 阶段就可能崩溃（@try 抓不住 hook 应用期的崩溃），
//  表现为注销即闪退/安全模式。本版本【不使用任何 %hook】，
//  仅用 GCD 定时器轮询蓝牙状态，dylib 加载时只做最轻量的初始化。
// ============================================================

static CFStringRef const kPrefsDomain = CFSTR("com.autowifibt.prefs");
static CFStringRef const kReloadNotification = CFSTR("com.autowifibt.prefs/reload");

// ---------------- 偏好 ----------------
static BOOL awbtEnabled = YES;
static BOOL awbtOnlyTarget = YES;
static NSString *awbtTargetAddress = @"";
static BOOL awbtRestoreOnDisable = NO;

// ---------------- 运行时 ----------------
static BOOL wifiStateBeforeConnect = NO;
static BOOL awbtTargetConnected = NO;
static dispatch_source_t awbtTimer = nil;

#pragma mark - 诊断日志（写文件，可用 Filza 查看 /var/jb/tmp/autowifibt.log）
static void awbtLog(NSString *msg) {
    @try {
        NSLog(@"[AutoWiFiBT] %@", msg);
        NSString *line = [NSString stringWithFormat:@"%@ %@\n", [NSDate date], msg];
        NSString *path = @"/var/jb/tmp/autowifibt.log";
        NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
        if (fh) {
            [fh seekToEndOfFile];
            [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
            [fh closeFile];
        } else {
            [[NSFileManager defaultManager] createFileAtPath:path contents:nil attributes:nil];
            [line writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil];
        }
    } @catch (NSException *e) { /* 日志失败绝不影响功能 */ }
}
#define AWBTLog(fmt, ...) awbtLog([NSString stringWithFormat:fmt, ##__VA_ARGS__])

#pragma mark - 偏好读取（容错）
static NSString *awbtSafeString(id obj) {
    return (obj && [obj isKindOfClass:[NSString class]]) ? (NSString *)obj : nil;
}

static BOOL awbtPrefBool(CFStringRef key, BOOL def) {
    BOOL r = def;
    @try {
        CFPropertyListRef v = CFPreferencesCopyAppValue(key, kPrefsDomain);
        if (v) {
            CFTypeID t = CFGetTypeID(v);
            if (t == CFBooleanGetTypeID()) r = CFBooleanGetValue((CFBooleanRef)v);
            else if (t == CFNumberGetTypeID()) {
                int32_t n = 0;
                if (CFNumberGetValue((CFNumberRef)v, kCFNumberSInt32Type, &n)) r = (n != 0);
            }
            CFRelease(v);
        }
    } @catch (NSException *e) {}
    return r;
}

static NSString *awbtPrefString(CFStringRef key) {
    NSString *r = @"";
    @try {
        CFPropertyListRef v = CFPreferencesCopyAppValue(key, kPrefsDomain);
        if (v) {
            if (CFGetTypeID(v) == CFStringGetTypeID()) { r = (__bridge_transfer NSString *)v; v = NULL; }
            if (v) CFRelease(v);
        }
    } @catch (NSException *e) {}
    return r;
}

static void awbtLoadPrefs(void) {
    @try {
        awbtEnabled          = awbtPrefBool(CFSTR("enabled"), YES);
        awbtOnlyTarget       = awbtPrefBool(CFSTR("onlyTarget"), YES);
        awbtRestoreOnDisable = awbtPrefBool(CFSTR("restoreOnDisable"), NO);
        awbtTargetAddress    = awbtPrefString(CFSTR("targetAddress"));
        if (![awbtTargetAddress isKindOfClass:[NSString class]]) awbtTargetAddress = @"";
        AWBTLog(@"设置加载: 开关=%@ 仅指定=%@ 目标=%@", awbtEnabled?@"开":@"关", awbtOnlyTarget?@"是":@"否", awbtTargetAddress);
    } @catch (NSException *e) {}
}

static void awbtReloadPrefs(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, CFDictionaryRef ui) {
    awbtLoadPrefs();
}

#pragma mark - WiFi 控制（严格检查，绝不抛异常）
static id awbtWiFiManager(void) {
    id mgr = nil;
    @try {
        Class cls = objc_getClass("WiFiManager");
        if (cls && [cls respondsToSelector:@selector(sharedManager)]) {
            id m = [cls performSelector:@selector(sharedManager)];
            if (m && [m respondsToSelector:@selector(setWiFiEnabled:)]) mgr = m;
        }
        if (!mgr) {
            cls = objc_getClass("SBWiFiManager");
            if (cls && [cls respondsToSelector:@selector(sharedInstance)]) {
                id m = [cls performSelector:@selector(sharedInstance)];
                if (m && [m respondsToSelector:@selector(setWiFiEnabled:)]) mgr = m;
            }
        }
    } @catch (NSException *e) {
        AWBTLog(@"获取 WiFiManager 异常(已忽略): %@", e.reason);
    }
    return mgr;
}

static BOOL awbtReadWiFiState(void) {
    BOOL s = NO;
    @try {
        id mgr = awbtWiFiManager();
        if (mgr && [mgr respondsToSelector:@selector(isWiFiEnabled)])
            s = ((BOOL (*)(id, SEL))objc_msgSend)(mgr, @selector(isWiFiEnabled));
    } @catch (NSException *e) {}
    return s;
}

static void awbtSetWiFi(BOOL enabled) {
    @try {
        id mgr = awbtWiFiManager();
        if (mgr && [mgr respondsToSelector:@selector(setWiFiEnabled:)]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(mgr, @selector(setWiFiEnabled:), enabled);
            AWBTLog(@"WiFi -> %@", enabled ? @"开" : @"关");
        } else {
            AWBTLog(@"未找到可用 WiFiManager，跳过切换");
        }
    } @catch (NSException *e) {
        AWBTLog(@"设置 WiFi 异常(已忽略): %@", e.reason);
    }
}

#pragma mark - 蓝牙状态查询（运行时，不 hook）
static NSArray *awbtConnectedDevices(void) {
    @try {
        Class cls = objc_getClass("BluetoothManager");
        if (!cls) return @[];
        id mgr = nil;
        if ([cls respondsToSelector:@selector(sharedManager)]) mgr = [cls performSelector:@selector(sharedManager)];
        else if ([cls respondsToSelector:@selector(sharedInstance)]) mgr = [cls performSelector:@selector(sharedInstance)];
        if (!mgr || ![mgr respondsToSelector:@selector(connectedDevices)]) return @[];
        id raw = [mgr performSelector:@selector(connectedDevices)];
        return [raw isKindOfClass:[NSArray class]] ? (NSArray *)raw : @[];
    } @catch (NSException *e) {
        AWBTLog(@"读取蓝牙设备异常(已忽略): %@", e.reason);
        return @[];
    }
}

static BOOL awbtDeviceMatches(id dev) {
    if (!awbtOnlyTarget || awbtTargetAddress.length == 0) return YES;
    BOOL match = NO;
    @try {
        NSString *addr = nil, *name = nil;
        if (dev && [dev respondsToSelector:@selector(address)]) addr = awbtSafeString([dev performSelector:@selector(address)]);
        if (dev && [dev respondsToSelector:@selector(name)])     name = awbtSafeString([dev performSelector:@selector(name)]);
        if (addr && [addr rangeOfString:awbtTargetAddress options:NSCaseInsensitiveSearch].location != NSNotFound) match = YES;
        if (!match && name && [name rangeOfString:awbtTargetAddress options:NSCaseInsensitiveSearch].location != NSNotFound) match = YES;
    } @catch (NSException *e) {}
    return match;
}

#pragma mark - 轮询检查
static void awbtCheck(void) {
    @try {
        if (!awbtEnabled) return;
        NSArray *devices = awbtConnectedDevices();
        BOOL hasTarget = NO;
        for (id dev in devices) {
            @try {
                if (dev && [dev respondsToSelector:@selector(connected)] &&
                    ((BOOL (*)(id, SEL))objc_msgSend)(dev, @selector(connected)) &&
                    awbtDeviceMatches(dev)) { hasTarget = YES; break; }
            } @catch (NSException *e) { /* 跳过异常设备 */ }
        }
        if (hasTarget == awbtTargetConnected) return;  // 状态没变，不做任何操作
        awbtTargetConnected = hasTarget;

        if (hasTarget) {
            AWBTLog(@"检测到目标设备连接 -> 0.5s 后开 WiFi");
            wifiStateBeforeConnect = awbtReadWiFiState();
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                @try { if (awbtTargetConnected) awbtSetWiFi(YES); }
                @catch (NSException *e) { AWBTLog(@"延迟开WiFi异常: %@", e.reason); }
            });
        } else {
            AWBTLog(@"检测到目标设备断开 -> 关闭/恢复 WiFi");
            awbtSetWiFi(awbtRestoreOnDisable ? wifiStateBeforeConnect : NO);
        }
    } @catch (NSException *e) {
        AWBTLog(@"轮询检查异常(已忽略): %@", e.reason);
    }
}

static void awbtStartPolling(void) {
    @try {
        if (awbtTimer) return;
        awbtTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_timer(awbtTimer, dispatch_walltime(NULL, 0), 2 * NSEC_PER_SEC, 1 * NSEC_PER_SEC);
        dispatch_source_set_event_handler(awbtTimer, ^{ awbtCheck(); });
        dispatch_resume(awbtTimer);
        AWBTLog(@"轮询已启动（每 2 秒检查一次）");
    } @catch (NSException *e) {
        AWBTLog(@"启动轮询异常: %@", e.reason);
    }
}

#pragma mark - 构造函数（极简，无 hook）
%ctor {
    @try {
        awbtLoadPrefs();
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                        NULL, awbtReloadPrefs, kReloadNotification, NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);
        // 延迟 5 秒再启动轮询，避开 SpringBoard 启动风暴期
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ awbtStartPolling(); });
        AWBTLog(@"AutoWiFiBT 已加载（无 Hook 轮询版 v1.0.4）");
    } @catch (NSException *e) {
        NSLog(@"[AutoWiFiBT] 初始化异常(已忽略): %@", e.reason);
    }
}
