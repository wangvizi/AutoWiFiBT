#import "RootListController.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

static CFStringRef const kPrefsDomain = CFSTR("com.autowifibt.prefs");
static CFStringRef const kReloadNotification = CFSTR("com.autowifibt.prefs/reload");

@implementation AWBTRootListController

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return _specifiers;
}

// 写入目标设备并发通知让 tweak 刷新
- (void)saveTarget:(NSString *)value {
    if (!value) value = @"";
    CFPreferencesSetAppValue(CFSTR("targetAddress"), (__bridge CFPropertyListRef)value, kPrefsDomain);
    CFPreferencesAppSynchronize(kPrefsDomain);
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         kReloadNotification, NULL, NULL, TRUE);
    [self reloadSpecifiers];
}

// 读取当前已连接的蓝牙设备，弹出列表供用户选择
- (void)showConnectedDevices {
    NSMutableArray *titles = [NSMutableArray array];
    NSMutableArray *devices = [NSMutableArray array];

    Class btMgrClass = objc_getClass("BluetoothManager");
    id mgr = nil;
    if (btMgrClass) {
        if ([btMgrClass respondsToSelector:@selector(sharedManager)]) {
            mgr = [btMgrClass performSelector:@selector(sharedManager)];
        } else if ([btMgrClass respondsToSelector:@selector(sharedInstance)]) {
            mgr = [btMgrClass performSelector:@selector(sharedInstance)];
        }
    }

    NSArray *connected = nil;
    @try {
        if (mgr && [mgr respondsToSelector:@selector(connectedDevices)]) {
            id raw = [mgr performSelector:@selector(connectedDevices)];
            if ([raw isKindOfClass:[NSArray class]]) connected = (NSArray *)raw;
        }
    } @catch (NSException *e) {
        NSLog(@"[AutoWiFiBT] 读取蓝牙设备列表异常(已忽略): %@", e.reason);
    }

    for (id dev in connected) {
        BOOL isConn = NO;
        if ([dev respondsToSelector:@selector(connected)]) {
            isConn = ((BOOL (*)(id, SEL))objc_msgSend)(dev, @selector(connected));
        }
        if (!isConn) continue;

        NSString *name = @"未知设备";
        NSString *addr = @"";
        if ([dev respondsToSelector:@selector(name)] && [dev performSelector:@selector(name)]) {
            name = [dev performSelector:@selector(name)];
        }
        if ([dev respondsToSelector:@selector(address)] && [dev performSelector:@selector(address)]) {
            addr = [dev performSelector:@selector(address)];
        }
        [devices addObject:addr.length ? addr : name];
        [titles addObject:addr.length ? [NSString stringWithFormat:@"%@ (%@)", name, addr] : name];
    }

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"选择蓝牙设备"
                                                                   message:@"选择后会自动填入目标设备。若列表为空，请先连接蓝牙设备再重试。"
                                                            preferredStyle:UIAlertControllerStyleAlert];

    for (NSInteger i = 0; i < devices.count; i++) {
        NSString *value = devices[i];
        NSString *title = titles[i];
        UIAlertAction *action = [UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [self saveTarget:value];
        }];
        [alert addAction:action];
    }

    if (devices.count == 0) {
        UIAlertAction *none = [UIAlertAction actionWithTitle:@"未发现已连接设备" style:UIAlertActionStyleDefault handler:nil];
        none.enabled = NO;
        [alert addAction:none];
    }
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];

    [self presentViewController:alert animated:YES completion:nil];
}

// 清空目标设备
- (void)clearTarget {
    [self saveTarget:@""];
}

@end
