#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>

// 调试日志开关：1 开启，0 关闭
#define SKIP_AD_DEBUG 1

#if SKIP_AD_DEBUG
#define SALog(fmt, ...) NSLog(@"[SkipAdTweak] " fmt, ##__VA_ARGS__)
#else
#define SALog(fmt, ...)
#endif

// 启动或回到前台后，仅在该窗口期内扫描开屏广告（秒）
static const NSTimeInterval kScanDuration = 8.0;
// 扫描间隔（秒）
static const NSTimeInterval kScanInterval = 0.15;
// 点击后的冷却时间，避免同一广告页重复触发（秒）
static const NSTimeInterval kClickCooldown = 1.5;

static NSTimer *gScanTimer = nil;
static NSDate *gScanEndTime = nil;
static NSDate *gLastClickTime = nil;
static NSInteger gSkipCount = 0;
static const NSInteger kMaxSkipPerSession = 2;

#pragma mark - 文本与位置匹配

static BOOL SATextMatchesSkipKeyword(NSString *rawText) {
    if (!rawText || rawText.length == 0) return NO;

    NSString *text = [rawText stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    // 跳过按钮文字通常很短（例如 "跳过"、"跳过 3s"、"3 跳过"、"跳过广告"、"Skip"）
    if (text.length == 0 || text.length > 12) return NO;

    NSString *lower = text.lowercaseString;
    if ([lower containsString:@"跳过"] || [lower isEqualToString:@"skip"] || [lower hasPrefix:@"skip "]) {
        return YES;
    }
    return NO;
}

static BOOL SAViewInReasonableArea(UIView *view, UIWindow *window) {
    if (!view || !window) return NO;
    CGRect frame = [view convertRect:view.bounds toView:window];
    CGRect winBounds = window.bounds;

    // 必须是可见的正常大小按钮（防止误判整屏容器或 1x1 隐藏视图）
    if (frame.size.width < 20 || frame.size.height < 14) return NO;
    if (frame.size.width > winBounds.size.width * 0.45) return NO;
    if (frame.size.height > winBounds.size.height * 0.12) return NO;

    // 开屏跳过按钮通常位于顶部或右上角区域；如果同时在屏幕下半部分，过滤掉
    // （如需兼容极少数底部跳过按钮，可放宽此条件）
    if (CGRectGetMidY(frame) > winBounds.size.height * 0.35 &&
        CGRectGetMidY(frame) < winBounds.size.height * 0.85) {
        return NO;
    }

    return YES;
}

#pragma mark - 模拟触发点击

static BOOL SATriggerGestureOnView(UIView *view) {
    for (UIGestureRecognizer *gr in view.gestureRecognizers) {
        if ([gr isKindOfClass:[UITapGestureRecognizer class]] && gr.enabled) {
            // 通过 KVC 读取 _targets，调用原始 target/action
            NSArray *targets = nil;
            @try {
                targets = [gr valueForKey:@"_targets"];
            } @catch (NSException *exception) {
                continue;
            }
            if (!targets) continue;

            for (id targetPair in targets) {
                id target = nil;
                SEL action = NULL;
                @try {
                    target = [targetPair valueForKey:@"_target"];
                    Ivar actionIvar = class_getInstanceVariable([targetPair class], "_action");
                    if (actionIvar) {
                        action = *(SEL *)((__bridge void *)targetPair + ivar_getOffset(actionIvar));
                    }
                } @catch (NSException *exception) {
                    continue;
                }
                if (target && action && [target respondsToSelector:action]) {
                    SALog(@"Trigger tap gesture on %@ -> %@ %@", NSStringFromClass(view.class), NSStringFromClass([target class]), NSStringFromSelector(action));
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
                    [target performSelector:action withObject:gr];
#pragma clang diagnostic pop
                    return YES;
                }
            }
        }
    }
    return NO;
}

static BOOL SATryClickView(UIView *view) {
    // 1. UIButton / UIControl 优先触发 TouchUpInside
    if ([view isKindOfClass:[UIControl class]]) {
        UIControl *ctrl = (UIControl *)view;
        if (ctrl.enabled && !ctrl.hidden && ctrl.alpha > 0.05) {
            SALog(@"Trigger UIControl TouchUpInside: %@", NSStringFromClass(view.class));
            [ctrl sendActionsForControlEvents:UIControlEventTouchUpInside];
            return YES;
        }
    }

    // 2. 尝试自身及父视图上的 UITapGestureRecognizer
    UIView *cursor = view;
    int depth = 0;
    while (cursor && depth < 4) {
        if ([cursor isKindOfClass:[UIControl class]]) {
            UIControl *ctrl = (UIControl *)cursor;
            if (ctrl.enabled && !ctrl.hidden && ctrl.alpha > 0.05) {
                SALog(@"Trigger parent UIControl: %@", NSStringFromClass(cursor.class));
                [ctrl sendActionsForControlEvents:UIControlEventTouchUpInside];
                return YES;
            }
        }
        if (SATriggerGestureOnView(cursor)) {
            return YES;
        }
        cursor = cursor.superview;
        depth++;
    }

    return NO;
}

#pragma mark - 遍历视图层级

static BOOL SAScanViewHierarchy(UIView *view, UIWindow *window, int depth) {
    if (!view || depth > 25) return NO;
    if (view.hidden || view.alpha < 0.05) return NO;

    NSString *matchedText = nil;
    if ([view isKindOfClass:[UIButton class]]) {
        UIButton *btn = (UIButton *)view;
        NSString *title = [btn titleForState:UIControlStateNormal] ?: btn.currentTitle;
        if (SATextMatchesSkipKeyword(title)) {
            matchedText = title;
        }
    } else if ([view isKindOfClass:[UILabel class]]) {
        UILabel *label = (UILabel *)view;
        NSString *text = label.text ?: label.attributedText.string;
        if (SATextMatchesSkipKeyword(text)) {
            matchedText = text;
        }
    }

    if (matchedText && SAViewInReasonableArea(view, window)) {
        SALog(@"Found candidate skip view: %@ text=\"%@\"", NSStringFromClass(view.class), matchedText);
        if (SATryClickView(view)) {
            return YES;
        }
    }

    // 逆序遍历（优先检查最上层覆盖视图）
    for (UIView *sub in [view.subviews reverseObjectEnumerator]) {
        if (SAScanViewHierarchy(sub, window, depth + 1)) {
            return YES;
        }
    }

    return NO;
}

static NSArray<UIWindow *> *SAGetActiveWindows(void) {
    NSMutableArray<UIWindow *> *result = [NSMutableArray array];
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]] &&
                scene.activationState == UISceneActivationStateForegroundActive) {
                UIWindowScene *ws = (UIWindowScene *)scene;
                for (UIWindow *w in ws.windows) {
                    if (!w.hidden && w.alpha > 0.05) {
                        [result addObject:w];
                    }
                }
            }
        }
    }
    if (result.count == 0) {
        for (UIWindow *w in UIApplication.sharedApplication.windows) {
            if (!w.hidden && w.alpha > 0.05) {
                [result addObject:w];
            }
        }
    }
    return result;
}

#pragma mark - 扫描调度

static void SAStopScanning(void) {
    if (gScanTimer) {
        [gScanTimer invalidate];
        gScanTimer = nil;
    }
}

static void SAScanTick(void) {
    if (!gScanEndTime || [[NSDate date] compare:gScanEndTime] == NSOrderedDescending || gSkipCount >= kMaxSkipPerSession) {
        SAStopScanning();
        return;
    }

    if (gLastClickTime && [[NSDate date] timeIntervalSinceDate:gLastClickTime] < kClickCooldown) {
        return;
    }

    NSArray<UIWindow *> *windows = SAGetActiveWindows();
    // 从 windowLevel 较高的窗口开始扫（开屏广告有时会覆盖在单独的高层级 UIWindow 上）
    NSArray<UIWindow *> *sorted = [windows sortedArrayUsingComparator:^NSComparisonResult(UIWindow *a, UIWindow *b) {
        if (a.windowLevel > b.windowLevel) return NSOrderedAscending;
        if (a.windowLevel < b.windowLevel) return NSOrderedDescending;
        return NSOrderedSame;
    }];

    for (UIWindow *win in sorted) {
        if (SAScanViewHierarchy(win, win, 0)) {
            gLastClickTime = [NSDate date];
            gSkipCount++;
            SALog(@"Skipped ad successfully (session count: %ld)", (long)gSkipCount);
            break;
        }
    }
}

static void SAStartScanning(void) {
    SAStopScanning();
    gScanEndTime = [NSDate dateWithTimeIntervalSinceNow:kScanDuration];
    gSkipCount = 0;

    SALog(@"Start scanning splash ads for %.1fs", kScanDuration);
    gScanTimer = [NSTimer scheduledTimerWithTimeInterval:kScanInterval
                                                 repeats:YES
                                                   block:^(NSTimer * _Nonnull timer) {
        SAScanTick();
    }];
}

#pragma mark - 插件入口

static BOOL SAShouldRunInCurrentProcess(void) {
    NSString *bundleID = [NSBundle mainBundle].bundleIdentifier;
    if (!bundleID || bundleID.length == 0) return NO;

    // 跳过系统核心进程与桌面，避免无意义扫描
    if ([bundleID hasPrefix:@"com.apple."]) {
        return NO;
    }
    return YES;
}

%ctor {
    @autoreleasepool {
        if (!SAShouldRunInCurrentProcess()) {
            return;
        }
        SALog(@"Loaded in %@", [NSBundle mainBundle].bundleIdentifier);

        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification * _Nonnull note) {
            SAStartScanning();
        }];

        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationWillEnterForegroundNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification * _Nonnull note) {
            SAStartScanning();
        }];

        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidEnterBackgroundNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification * _Nonnull note) {
            SAStopScanning();
        }];
    }
}
