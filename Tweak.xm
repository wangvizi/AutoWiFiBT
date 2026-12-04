#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

// 私有类声明（无需私有框架头文件，让编译器认识 %hook 的目标）
@interface BluetoothDevice : NSObject
- (BOOL)connected;
- (id)address;
- (id)name;
@end

@interface SBBluetoothController : NSObject
- (void)connectedDevicesChanged:(id)arg1;
- (void)removeDeviceNotification:(id)arg1;
- (id)connectedDevices;
@end

// ============================================================
//  AutoWiFiBT
//  连接指定蓝牙设备 -> 打开 WiFi
//  断开指定蓝牙设备 -> 关闭 WiFi
//  宿主进程: SpringBoard
//  兼容: iOS 15 / 16  rootless (Dopamine 等)
//  偏好读写: 原生 CFPreferences（无 Cephei 依赖）
// ============================================================

static CFStringRef const kPrefsDomain = CFSTR("com.autowifibt.prefs");
static CFStringRef const kReloadNotification = CFSTR("com.autowifibt.prefs/reload");

// ---------------- 偏好设置变量 ----------------
static BOOL awbtEnabled = YES;              // 插件总开关
static BOOL awbtOnlyTarget = YES;           // 仅对指定设备生效（NO = 任意设备）
static NSString *awbtTargetAddress = @"";   // 目标设备地址 / 名称（模糊匹配）
static BOOL awbtRestoreOnDisable = NO;      // 断开时是否恢复连接前的 WiFi 状态

// ---------------- 运行时状态 ----------------
static BOOL wifiStateBeforeConnect = NO;    // 连接前的 WiFi 状态
static BOOL targetIsConnected = NO;         // 目标设备当前是否处于连接状态

// ============================================================
//  偏好设置读取（原生 CFPreferences）
// ============================================================
static BOOL awbtPrefBool(CFStringRef key, BOOL defaultValue) {
    CFPropertyListRef value = CFPreferencesCopyAppValue(key, kPrefsDomain);
    if (value) {
        BOOL result = NO;
        if (CFGetTypeID(value) == CFBooleanGetTypeID()) {
            result = CFBooleanGetValue((CFBooleanRef)value);
            CFRelease(value);
            return result;
        }
        // 部分 PSSwitchCell 会写成 NSNumber，兼容 CFNumber
        if (CFGetTypeID(value) == CFNumberGetTypeID()) {
            int32_t num = 0;
            if (CFNumberGetValue((CFNumberRef)value, kCFNumberSInt32Type, &num)) {
                result = (num != 0);
            }
            CFRelease(value);
            return result;
        }
        CFRelease(value);
    }
    return defaultValue;
}

static NSString *awbtPrefString(CFStringRef key) {
    CFPropertyListRef value = CFPreferencesCopyAppValue(key, kPrefsDomain);
    if (value) {
        if (CFGetTypeID(value) == CFStringGetTypeID()) {
            return (__bridge_transfer NSString *)value;
        }
        CFRelease(value);
    }
    return @"";
}

static void awbtLoadPrefs(void) {
    awbtEnabled          = awbtPrefBool(CFSTR("enabled"), YES);
    awbtOnlyTarget       = awbtPrefBool(CFSTR("onlyTarget"), YES);
    awbtRestoreOnDisable = awbtPrefBool(CFSTR("restoreOnDisable"), NO);
    awbtTargetAddress    = awbtPrefString(CFSTR("targetAddress"));
    NSLog(@"[AutoWiFiBT] 设置已加载 | 开关:%@ 仅指定设备:%@ 目标:%@",
          awbtEnabled ? @"开" : @"关", awbtOnlyTarget ? @"是" : @"否", awbtTargetAddress);
}

// 设置界面改动后通过 Darwin 通知实时刷新
static void awbtReloadPrefs(CFNotificationCenterRef center, void *observer,
                            CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    awbtLoadPrefs();
}

// ============================================================
//  WiFi 开关控制
//  iOS 不同版本私有类不同，这里做运行时多重探测，保证兼容性:
//   iOS 15/16: WiFiManager (AppleWiFi.framework) 的 +sharedManager / -setWiFiEnabled:
//   备选: SBWiFiManager / SBSettings 的 setWiFiEnabled:
// ============================================================

static id awbtWiFiManager(void) {
    // 方案 1: WiFiManager (iOS 12+)
    Class wifiMgrClass = objc_getClass("WiFiManager");
    if (wifiMgrClass) {
        id mgr = [wifiMgrClass performSelector:@selector(sharedManager)];
        if (mgr && [mgr respondsToSelector:@selector(setWiFiEnabled:)]) {
            return mgr;
        }
    }
    // 方案 2: SBWiFiManager (较老版本)
    Class sbWifiClass = objc_getClass("SBWiFiManager");
    if (sbWifiClass) {
        id mgr = [sbWifiClass performSelector:@selector(sharedInstance)];
        if (mgr && [mgr respondsToSelector:@selector(setWiFiEnabled:)]) {
            return mgr;
        }
    }
    return nil;
}

static BOOL awbtReadWiFiState(void) {
    id mgr = awbtWiFiManager();
    if (!mgr) return NO;
    if ([mgr respondsToSelector:@selector(isWiFiEnabled)]) {
        return ((BOOL (*)(id, SEL))objc_msgSend)(mgr, @selector(isWiFiEnabled));
    }
    return NO;
}

static void awbtSetWiFi(BOOL enabled) {
    id mgr = awbtWiFiManager();
    if (!mgr) {
        NSLog(@"[AutoWiFiBT] ⚠️ 未找到可用的 WiFiManager，无法切换 WiFi");
        return;
    }
    if ([mgr respondsToSelector:@selector(setWiFiEnabled:)]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(mgr, @selector(setWiFiEnabled:), enabled);
        NSLog(@"[AutoWiFiBT] WiFi 已设为: %@", enabled ? @"开" : @"关");
    }
}

// ============================================================
//  蓝牙设备匹配
//  通过 BluetoothDevice 的 address / name 与目标值做模糊匹配
// ============================================================
static BOOL awbtDeviceMatches(id device) {
    if (!awbtOnlyTarget || awbtTargetAddress.length == 0) {
        return YES; // 未指定目标或未开启"仅指定设备" -> 任意设备都算
    }
    NSString *address = nil;
    NSString *name = nil;
    if ([device respondsToSelector:@selector(address)]) address = [device performSelector:@selector(address)];
    if ([device respondsToSelector:@selector(name)])     name     = [device performSelector:@selector(name)];

    if (address && [address rangeOfString:awbtTargetAddress options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
    if (name && [name rangeOfString:awbtTargetAddress options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
    return NO;
}

// ============================================================
//  连接 / 断开处理
// ============================================================
static void awbtHandleConnect(id device) {
    if (!awbtEnabled || targetIsConnected) return;
    if (!awbtDeviceMatches(device)) return;

    targetIsConnected = YES;
    wifiStateBeforeConnect = awbtReadWiFiState();
    // 延迟一点，等蓝牙完全建立连接后再开 WiFi，减少冲突
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (targetIsConnected) {
            awbtSetWiFi(YES);
        }
    });
    NSLog(@"[AutoWiFiBT] 目标蓝牙设备已连接 -> 打开 WiFi");
}

static void awbtHandleDisconnect(void) {
    if (!awbtEnabled || !targetIsConnected) return;
    targetIsConnected = NO;
    if (awbtRestoreOnDisable) {
        awbtSetWiFi(wifiStateBeforeConnect);
    } else {
        awbtSetWiFi(NO);
    }
    NSLog(@"[AutoWiFiBT] 目标蓝牙设备已断开 -> 关闭/恢复 WiFi");
}

// ============================================================
//  Hooks
// ============================================================

// BluetoothDevice 的 connected 属性反映设备连接状态
%hook BluetoothDevice

- (BOOL)connected {
    BOOL connected = %orig;
    if (connected) {
        awbtHandleConnect(self);
    } else {
        awbtHandleDisconnect();
    }
    return connected;
}

%end

// SpringBoard 中蓝牙控制器在设备连接状态变化时刷新，
// 用它做二次确认，覆盖某些 BluetoothDevice 回调不触发的情况
%hook SBBluetoothController

- (void)connectedDevicesChanged:(id)arg1 {
    %orig;
    if (!awbtEnabled) return;
    NSArray *devices = nil;
    if ([self respondsToSelector:@selector(connectedDevices)]) {
        devices = [self performSelector:@selector(connectedDevices)];
    }
    BOOL hasTarget = NO;
    id targetDevice = nil;
    for (id dev in devices) {
        BOOL isConn = NO;
        if ([dev respondsToSelector:@selector(connected)]) {
            isConn = ((BOOL (*)(id, SEL))objc_msgSend)(dev, @selector(connected));
        }
        if (isConn && awbtDeviceMatches(dev)) { hasTarget = YES; targetDevice = dev; break; }
    }
    if (hasTarget && !targetIsConnected) {
        awbtHandleConnect(targetDevice);
    } else if (!hasTarget && targetIsConnected) {
        awbtHandleDisconnect();
        NSLog(@"[AutoWiFiBT] 蓝牙控制器确认断开 -> 关闭/恢复 WiFi");
    }
}

// 设备被移除时的回调：只有目标设备被移除才触发，避免误关
- (void)removeDeviceNotification:(id)arg1 {
    %orig;
    if (!awbtEnabled || !targetIsConnected) return;
    id removedDevice = arg1;
    if ([removedDevice isKindOfClass:[NSNotification class]]) {
        removedDevice = ((NSNotification *)removedDevice).object;
    }
    if (!removedDevice || ![removedDevice respondsToSelector:@selector(connected)] || awbtDeviceMatches(removedDevice)) {
        awbtHandleDisconnect();
        NSLog(@"[AutoWiFiBT] 目标设备移除 -> 关闭/恢复 WiFi");
    }
}

%end

// ============================================================
//  构造函数：读取偏好 + 注册设置刷新通知
// ============================================================
%ctor {
    awbtLoadPrefs();
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                    NULL,
                                    awbtReloadPrefs,
                                    kReloadNotification,
                                    NULL,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);
}
