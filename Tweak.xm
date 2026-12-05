#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

// 私有类声明（让编译器认识 %hook 目标，无需私有框架头文件）
@interface BluetoothDevice : NSObject
- (BOOL)connected;
- (id)address;
- (id)name;
@end

// ============================================================
//  AutoWiFiBT  v1.0.1  —— 安全加固版
//  连接指定蓝牙设备 -> 打开 WiFi；断开 -> 关闭/恢复 WiFi
//  宿主进程: SpringBoard   兼容: iOS 15 / 16 rootless
//  说明: 全程防御式编程，所有私有 API 严格检查 + @try/@catch 兜底，
//        任何单点失败只让功能失效，绝不导致 SpringBoard 崩溃进安全模式。
// ============================================================

static CFStringRef const kPrefsDomain = CFSTR("com.autowifibt.prefs");
static CFStringRef const kReloadNotification = CFSTR("com.autowifibt.prefs/reload");

// ---------------- 偏好设置 ----------------
static BOOL awbtEnabled = YES;
static BOOL awbtOnlyTarget = YES;
static NSString *awbtTargetAddress = @"";
static BOOL awbtRestoreOnDisable = NO;

// ---------------- 运行时状态 ----------------
static BOOL wifiStateBeforeConnect = NO;
static BOOL targetIsConnected = NO;

#pragma mark - 偏好读取（全部容错）

static NSString *awbtSafeString(id obj) {
    return (obj && [obj isKindOfClass:[NSString class]]) ? (NSString *)obj : nil;
}

static BOOL awbtPrefBool(CFStringRef key, BOOL defaultValue) {
    BOOL result = defaultValue;
    @try {
        CFPropertyListRef value = CFPreferencesCopyAppValue(key, kPrefsDomain);
        if (value) {
            CFTypeID type = CFGetTypeID(value);
            if (type == CFBooleanGetTypeID()) {
                result = CFBooleanGetValue((CFBooleanRef)value);
            } else if (type == CFNumberGetTypeID()) {
                int32_t num = 0;
                if (CFNumberGetValue((CFNumberRef)value, kCFNumberSInt32Type, &num)) {
                    result = (num != 0);
                }
            }
            CFRelease(value);
        }
    } @catch (NSException *e) {
        NSLog(@"[AutoWiFiBT] 读偏好异常: %@", e.reason);
    }
    return result;
}

static NSString *awbtPrefString(CFStringRef key) {
    NSString *result = @"";
    @try {
        CFPropertyListRef value = CFPreferencesCopyAppValue(key, kPrefsDomain);
        if (value) {
            if (CFGetTypeID(value) == CFStringGetTypeID()) {
                result = (__bridge_transfer NSString *)value;
                value = NULL;
            }
            if (value) CFRelease(value);
        }
    } @catch (NSException *e) {
        NSLog(@"[AutoWiFiBT] 读偏好字符串异常: %@", e.reason);
    }
    return result;
}

static void awbtLoadPrefs(void) {
    @try {
        awbtEnabled          = awbtPrefBool(CFSTR("enabled"), YES);
        awbtOnlyTarget       = awbtPrefBool(CFSTR("onlyTarget"), YES);
        awbtRestoreOnDisable = awbtPrefBool(CFSTR("restoreOnDisable"), NO);
        awbtTargetAddress    = awbtPrefString(CFSTR("targetAddress"));
        if (![awbtTargetAddress isKindOfClass:[NSString class]]) awbtTargetAddress = @"";
        NSLog(@"[AutoWiFiBT] 设置已加载 | 开关:%@ 仅指定:%@ 目标:%@",
              awbtEnabled ? @"开" : @"关", awbtOnlyTarget ? @"是" : @"否", awbtTargetAddress);
    } @catch (NSException *e) {
        NSLog(@"[AutoWiFiBT] 加载设置异常: %@", e.reason);
    }
}

static void awbtReloadPrefs(CFNotificationCenterRef center, void *observer,
                            CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    awbtLoadPrefs();
}

#pragma mark - WiFi 控制（严格探测，绝不抛异常）

// 只返回「确认可用」的 manager：类存在 + 单例方法存在 + setWiFiEnabled: 存在
static id awbtWiFiManager(void) {
    id result = nil;
    @try {
        // 方案 1: WiFiManager (iOS 12+)
        Class cls = objc_getClass("WiFiManager");
        if (cls && [cls respondsToSelector:@selector(sharedManager)]) {
            id mgr = [cls performSelector:@selector(sharedManager)];
            if (mgr && [mgr respondsToSelector:@selector(setWiFiEnabled:)]) {
                result = mgr;
            }
        }
        // 方案 2: SBWiFiManager
        if (!result) {
            cls = objc_getClass("SBWiFiManager");
            if (cls && [cls respondsToSelector:@selector(sharedInstance)]) {
                id mgr = [cls performSelector:@selector(sharedInstance)];
                if (mgr && [mgr respondsToSelector:@selector(setWiFiEnabled:)]) {
                    result = mgr;
                }
            }
        }
    } @catch (NSException *e) {
        NSLog(@"[AutoWiFiBT] 获取 WiFiManager 异常(已忽略): %@", e.reason);
    }
    return result;
}

static BOOL awbtReadWiFiState(void) {
    BOOL state = NO;
    @try {
        id mgr = awbtWiFiManager();
        if (mgr && [mgr respondsToSelector:@selector(isWiFiEnabled)]) {
            state = ((BOOL (*)(id, SEL))objc_msgSend)(mgr, @selector(isWiFiEnabled));
        }
    } @catch (NSException *e) {
        NSLog(@"[AutoWiFiBT] 读 WiFi 状态异常(已忽略): %@", e.reason);
    }
    return state;
}

static void awbtSetWiFi(BOOL enabled) {
    @try {
        id mgr = awbtWiFiManager();
        if (mgr && [mgr respondsToSelector:@selector(setWiFiEnabled:)]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(mgr, @selector(setWiFiEnabled:), enabled);
            NSLog(@"[AutoWiFiBT] WiFi -> %@", enabled ? @"开" : @"关");
        } else {
            NSLog(@"[AutoWiFiBT] 未找到可用 WiFiManager，跳过切换");
        }
    } @catch (NSException *e) {
        NSLog(@"[AutoWiFiBT] 设置 WiFi 异常(已忽略): %@", e.reason);
    }
}

#pragma mark - 设备匹配（严格类型检查）

static BOOL awbtDeviceMatches(id device) {
    if (!awbtOnlyTarget || awbtTargetAddress.length == 0) return YES;
    BOOL match = NO;
    @try {
        NSString *address = nil, *name = nil;
        if (device && [device respondsToSelector:@selector(address)]) {
            address = awbtSafeString([device performSelector:@selector(address)]);
        }
        if (device && [device respondsToSelector:@selector(name)]) {
            name = awbtSafeString([device performSelector:@selector(name)]);
        }
        if (address && [address rangeOfString:awbtTargetAddress options:NSCaseInsensitiveSearch].location != NSNotFound) {
            match = YES;
        }
        if (!match && name && [name rangeOfString:awbtTargetAddress options:NSCaseInsensitiveSearch].location != NSNotFound) {
            match = YES;
        }
    } @catch (NSException *e) {
        NSLog(@"[AutoWiFiBT] 设备匹配异常(已忽略): %@", e.reason);
    }
    return match;
}

#pragma mark - 连接/断开处理（全部容错）

static void awbtHandleConnect(id device) {
    @try {
        if (!awbtEnabled || targetIsConnected) return;
        if (!awbtDeviceMatches(device)) return;
        targetIsConnected = YES;
        wifiStateBeforeConnect = awbtReadWiFiState();
        // 延迟 0.5s，等蓝牙连接稳定后再开 WiFi
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            @try {
                if (targetIsConnected) awbtSetWiFi(YES);
            } @catch (NSException *e) {
                NSLog(@"[AutoWiFiBT] 延迟开 WiFi 异常(已忽略): %@", e.reason);
            }
        });
        NSLog(@"[AutoWiFiBT] 目标蓝牙设备已连接");
    } @catch (NSException *e) {
        NSLog(@"[AutoWiFiBT] 连接处理异常(已忽略): %@", e.reason);
    }
}

static void awbtHandleDisconnect(void) {
    @try {
        if (!awbtEnabled || !targetIsConnected) return;
        targetIsConnected = NO;
        awbtSetWiFi(awbtRestoreOnDisable ? wifiStateBeforeConnect : NO);
        NSLog(@"[AutoWiFiBT] 目标蓝牙设备已断开");
    } @catch (NSException *e) {
        NSLog(@"[AutoWiFiBT] 断开处理异常(已忽略): %@", e.reason);
    }
}

#pragma mark - Hooks
// 只保留经过验证的 BluetoothDevice -connected 单一 hook，
// 移除 iOS 16 上签名不确定的 SBBluetoothController 相关 hook 以消除崩溃面。

%hook BluetoothDevice

- (BOOL)connected {
    BOOL connected = NO;
    @try {
        connected = %orig;
        if (connected) {
            awbtHandleConnect(self);
        } else {
            awbtHandleDisconnect();
        }
    } @catch (NSException *e) {
        NSLog(@"[AutoWiFiBT] connected hook 异常(已忽略): %@", e.reason);
    }
    return connected;
}

%end

#pragma mark - 构造函数

%ctor {
    @try {
        awbtLoadPrefs();
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                        NULL,
                                        awbtReloadPrefs,
                                        kReloadNotification,
                                        NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);
        NSLog(@"[AutoWiFiBT] 已注入 SpringBoard (安全加固版)");
    } @catch (NSException *e) {
        NSLog(@"[AutoWiFiBT] 初始化异常(已忽略): %@", e.reason);
    }
}
