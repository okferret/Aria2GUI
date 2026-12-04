// Originally based on MacGap (Copyright 2012 Twitter / Alex MacCaw).
#import "AppDelegate.h"
#import <WebKit/WebKit.h>
#import <UserNotifications/UserNotifications.h>

static NSString *const LocalRPC = @"http://localhost:6800/jsonrpc";
// The legacy startaria.sh sent a Safari user agent; some mirrors reject aria2's default one.
static NSString *const SafariUserAgent = @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15";

@interface AppDelegate () <WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandlerWithReply, UNUserNotificationCenterDelegate, NSURLSessionTaskDelegate>
@property (nonatomic, strong) NSWindow *window;
@property (nonatomic, strong) WKWebView *webView;
@property (nonatomic, strong) NSURL *pageURL;
@property (nonatomic, strong) NSTask *ariaTask;
@property (nonatomic, strong) NSURLSession *rpcSession;
@property (nonatomic, strong) NSURL *configURL;
@property (nonatomic, copy) NSString *startupError;
@property (nonatomic) BOOL waitingForExit;
@property (nonatomic, strong) NSWindow *configWindow;
@property (nonatomic, strong) NSTextView *configTextView;
@end

@implementation AppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    [self startAria];
    UNUserNotificationCenter.currentNotificationCenter.delegate = self;
    self.rpcSession = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration delegate:self delegateQueue:nil];
    self.pageURL = [NSBundle.mainBundle URLForResource:@"index" withExtension:@"html" subdirectory:@"public"];
    WKWebViewConfiguration *config = [[WKWebViewConfiguration alloc] init];
    [config.userContentController addScriptMessageHandlerWithReply:self contentWorld:WKContentWorld.pageWorld name:@"desktop"];
    self.webView = [[WKWebView alloc] initWithFrame:NSZeroRect configuration:config];
    self.webView.navigationDelegate = self;
    self.webView.UIDelegate = self;

    NSWindowStyleMask style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;
    self.window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 900, 650) styleMask:style backing:NSBackingStoreBuffered defer:NO];
    self.window.releasedWhenClosed = NO;
    self.window.title = @"Aria2GUI";
    self.window.contentMinSize = NSMakeSize(360, 360);
    self.window.contentView = self.webView;
    [self.window center];
    [self.window setFrameAutosaveName:@"MacGapWindow"];
    [self.window makeKeyAndOrderFront:nil];
    [self.webView loadFileURL:self.pageURL allowingReadAccessToURL:self.pageURL.URLByDeletingLastPathComponent];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)application hasVisibleWindows:(BOOL)visibleWindows {
    if (!visibleWindows) [self.window makeKeyAndOrderFront:nil];
    return YES;
}

- (IBAction)showSettings:(id)sender {
    [self.window makeKeyAndOrderFront:nil];
    [self.webView evaluateJavaScript:@"document.getElementById('setting-btn').click()" completionHandler:nil];
}

- (NSString *)bundledAria2Path {
    // The bundled binary is a universal Mach-O, so the same slice runs on every architecture.
    return [NSBundle.mainBundle pathForResource:@"aria2c" ofType:@""];
}

- (NSString *)defaultConfigTemplateWithDownloads:(NSString *)downloads {
    NSString *template = [NSString stringWithContentsOfURL:[NSBundle.mainBundle URLForResource:@"aria2" withExtension:@"conf"]
                                                  encoding:NSUTF8StringEncoding error:NULL];
    if (!template) return nil;
    // Only the generated copy is rewritten; the bundled template stays untouched.
    return [[template stringByReplacingOccurrencesOfString:@"{{DOWNLOADS}}" withString:downloads]
            stringByReplacingOccurrencesOfString:@"{{USER_AGENT}}" withString:SafariUserAgent];
}

// Seeds the editable config on first launch. An existing file is never overwritten, so
// user edits survive upgrades.
- (NSURL *)ensureConfigAtSupport:(NSURL *)support downloads:(NSURL *)downloads error:(NSError **)error {
    NSURL *config = [support URLByAppendingPathComponent:@"aria2.conf"];
    if ([NSFileManager.defaultManager fileExistsAtPath:config.path]) return config;
    NSString *contents = [self defaultConfigTemplateWithDownloads:downloads.path];
    if (!contents) {
        // No template in the bundle; fall back to aria2's built-in defaults.
        return [NSFileManager.defaultManager createFileAtPath:config.path contents:NSData.data attributes:nil] ? config : nil;
    }
    return [contents writeToURL:config atomically:YES encoding:NSUTF8StringEncoding error:error] ? config : nil;
}

- (IBAction)openConfigFile:(id)sender {
    if (!self.configURL) {
        NSBeep();
        return;
    }
    if (!self.configWindow) {
        [self buildConfigWindow];
    }
    // Re-read on every open so the editor never shows a stale copy, unless there are
    // unsaved edits the user would lose.
    if (self.configTextView.string.length == 0 || [self configIsUnmodified]) {
        [self loadConfigIntoTextView];
    }
    [NSApp activateIgnoringOtherApps:YES];
    [self.configWindow makeKeyAndOrderFront:nil];
}

- (BOOL)configIsUnmodified {
    NSString *onDisk = [NSString stringWithContentsOfURL:self.configURL encoding:NSUTF8StringEncoding error:NULL];
    return onDisk && [onDisk isEqualToString:self.configTextView.string];
}

// Editing happens inside the app. Handing a .conf to LaunchServices is unreliable here:
// Surge registers that UTI on many machines and swallows the open request.
- (void)buildConfigWindow {
    NSWindowStyleMask style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable;
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 720, 560)
                                                   styleMask:style
                                                     backing:NSBackingStoreBuffered
                                                       defer:NO];
    window.releasedWhenClosed = NO;
    window.title = @"编辑 aria2 配置";
    window.contentMinSize = NSMakeSize(420, 300);

    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    scroll.hasVerticalScroller = YES;
    scroll.hasHorizontalScroller = NO;
    scroll.autohidesScrollers = YES;
    scroll.borderType = NSNoBorder;

    NSLayoutManager *layout = [[NSLayoutManager alloc] init];
    NSTextContainer *container = [[NSTextContainer alloc] initWithSize:NSMakeSize(0, CGFLOAT_MAX)];
    container.widthTracksTextView = YES;
    [layout addTextContainer:container];
    NSTextStorage *storage = [[NSTextStorage alloc] init];
    [storage addLayoutManager:layout];

    NSTextView *textView = [[NSTextView alloc] initWithFrame:NSZeroRect textContainer:container];
    textView.minSize = NSMakeSize(0, 0);
    textView.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
    textView.verticallyResizable = YES;
    textView.horizontallyResizable = NO;
    textView.autoresizingMask = NSViewWidthSizable;
    textView.textContainerInset = NSMakeSize(10, 10);
    textView.font = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
    textView.automaticQuoteSubstitutionEnabled = NO;
    textView.automaticDashSubstitutionEnabled = NO;
    textView.automaticTextReplacementEnabled = NO;
    textView.allowsUndo = YES;
    scroll.documentView = textView;
    self.configTextView = textView;

    NSButton *save = [NSButton buttonWithTitle:@"保存" target:self action:@selector(saveConfigFile:)];
    save.keyEquivalent = @"s";
    save.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    save.bezelStyle = NSBezelStyleRounded;
    NSButton *reload = [NSButton buttonWithTitle:@"重新载入" target:self action:@selector(reloadConfigFile:)];
    reload.bezelStyle = NSBezelStyleRounded;
    NSButton *reveal = [NSButton buttonWithTitle:@"在 Finder 中显示" target:self action:@selector(revealConfigInFinder)];
    reveal.bezelStyle = NSBezelStyleRounded;

    NSView *spacer = NSView.new;
    [spacer setContentHuggingPriority:NSLayoutPriorityDefaultLow - 1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSStackView *buttons = [NSStackView stackViewWithViews:@[reload, reveal, spacer, save]];
    buttons.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    buttons.spacing = 8;
    buttons.edgeInsets = NSEdgeInsetsMake(8, 12, 10, 12);
    buttons.distribution = NSStackViewDistributionFill;

    NSView *content = NSView.new;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    buttons.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:scroll];
    [content addSubview:buttons];
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:content.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [buttons.topAnchor constraintEqualToAnchor:scroll.bottomAnchor],
        [buttons.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [buttons.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [buttons.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],
    ]];
    window.contentView = content;
    [window center];
    self.configWindow = window;
}

- (void)loadConfigIntoTextView {
    NSString *text = [NSString stringWithContentsOfURL:self.configURL encoding:NSUTF8StringEncoding error:NULL];
    self.configTextView.string = text ?: @"";
    // Loading a fresh document must not leave the previous undo stack around.
    [self.configTextView.undoManager removeAllActions];
}

- (void)reloadConfigFile:(id)sender {
    [self loadConfigIntoTextView];
}

// Persists options changed from the in-app settings dialog back into aria2.conf, so
// they survive a restart instead of living only in the running aria2 process.
- (BOOL)applyOptions:(NSDictionary<NSString *, NSString *> *)options error:(NSError **)error {
    NSString *text = [NSString stringWithContentsOfURL:self.configURL encoding:NSUTF8StringEncoding error:error];
    if (!text) return NO;
    NSMutableArray<NSString *> *lines = [[text componentsSeparatedByString:@"\n"] mutableCopy];
    NSMutableSet<NSString *> *appended = [NSMutableSet set];

    for (NSString *key in options) {
        NSString *value = options[key];
        // Only plain scalar values; a newline would let a crafted value inject options.
        if (![value isKindOfClass:NSString.class] || [value containsString:@"\n"] || [value containsString:@"\r"]) continue;

        NSString *k = key;
        // `parameterized-uri` is a UI-only toggle, not an aria2 option.
        if ([k isEqualToString:@"parameterized-uri"]) continue;

        // Compare the key directly. A regex here is a trap: NSPredicate's MATCHES anchors
        // to the whole string, so "^key=" would never match "key=value".
        NSUInteger index = [lines indexOfObjectPassingTest:^(NSString *line, NSUInteger idx, BOOL *stop) {
            NSString *trimmed = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            if (![trimmed hasPrefix:k]) return NO;
            NSString *rest = [trimmed substringFromIndex:k.length];
            rest = [rest stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            return [rest hasPrefix:@"="];
        }];
        NSString *newLine = [NSString stringWithFormat:@"%@=%@", k, value];
        if (index != NSNotFound) {
            lines[index] = newLine;
        } else {
            [appended addObject:newLine];
        }
    }

    if (appended.count) {
        if (lines.count && [[lines lastObject] length] != 0) [lines addObject:@""];
        [lines addObject:@"## 由应用内「设置」写入 ##"];
        // Sorting keeps repeated saves from reshuffling the appended block.
        [lines addObjectsFromArray:[appended.allObjects sortedArrayUsingSelector:@selector(compare:)]];
    }

    return [[lines componentsJoinedByString:@"\n"] writeToURL:self.configURL atomically:YES encoding:NSUTF8StringEncoding error:error];
}

- (void)saveConfigFile:(id)sender {
    NSError *error = nil;
    if (![self.configTextView.string writeToURL:self.configURL atomically:YES encoding:NSUTF8StringEncoding error:&error]) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"保存失败";
        alert.informativeText = error.localizedDescription ?: @"无法写入配置文件。";
        [alert beginSheetModalForWindow:self.configWindow completionHandler:nil];
        return;
    }
    // aria2 only reads the config at launch, so make that explicit instead of pretending it is live.
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"配置已保存";
    alert.informativeText = @"重启应用后生效。";
    [alert addButtonWithTitle:@"好"];
    [alert beginSheetModalForWindow:self.configWindow completionHandler:nil];
}

// Last resort: show the enclosing folder with the file selected.
- (void)revealConfigInFinder {
    [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[self.configURL]];
}

- (void)startAria {
    NSFileManager *files = NSFileManager.defaultManager;
    NSString *executable = [self bundledAria2Path];
    if (![files isExecutableFileAtPath:executable]) {
#if defined(__arm64__)
        NSString *preferred = @"/opt/homebrew/bin/aria2c";
#else
        NSString *preferred = @"/usr/local/bin/aria2c";
#endif
        for (NSString *candidate in @[preferred, @"/opt/local/bin/aria2c", @"/usr/local/bin/aria2c", @"/opt/homebrew/bin/aria2c"]) {
            if ([files isExecutableFileAtPath:candidate]) {
                executable = candidate;
                break;
            }
        }
    }
    if (!executable) {
        self.startupError = @"未找到 aria2c。应用包内的引擎缺失，请重新构建应用，或在设置中连接已有的 RPC 服务。";
        return;
    }

    NSError *error = nil;
    NSURL *support = [[files URLForDirectory:NSApplicationSupportDirectory inDomain:NSUserDomainMask appropriateForURL:nil create:YES error:&error] URLByAppendingPathComponent:@"Aria2GUI" isDirectory:YES];
    if (!support || ![files createDirectoryAtURL:support withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0700} error:&error]) {
        self.startupError = error.localizedDescription ?: @"无法创建 aria2 数据目录。";
        return;
    }
    NSURL *session = [support URLByAppendingPathComponent:@"aria2.session"];
    if (![files fileExistsAtPath:session.path]) {
        if (![NSData.data writeToURL:session options:NSDataWritingAtomic error:&error]) {
            self.startupError = error.localizedDescription;
            return;
        }
    }
    NSURL *downloads = [files URLForDirectory:NSDownloadsDirectory inDomain:NSUserDomainMask appropriateForURL:nil create:YES error:&error];
    if (!downloads) {
        self.startupError = error.localizedDescription ?: @"无法打开下载目录。";
        return;
    }

    self.configURL = [self ensureConfigAtSupport:support downloads:downloads error:&error];
    if (!self.configURL) {
        self.startupError = error.localizedDescription ?: @"无法创建 aria2 配置文件。";
        return;
    }

    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:executable];
    // Command-line arguments win over the config file; everything the user may tune
    // (dir, connections, limits, UA) is left to aria2.conf.
    task.arguments = @[[@"--conf-path=" stringByAppendingString:self.configURL.path],
                       @"--enable-rpc=true", @"--rpc-listen-all=false", @"--rpc-listen-port=6800",
                       [@"--input-file=" stringByAppendingString:session.path],
                       [@"--save-session=" stringByAppendingString:session.path], @"--save-session-interval=10",
                       @"--console-log-level=warn", @"--summary-interval=0"];
    __weak typeof(self) weakSelf = self;
    task.terminationHandler = ^(NSTask *finishedTask) {
        dispatch_async(dispatch_get_main_queue(), ^{
            AppDelegate *owner = weakSelf;
            owner.ariaTask = nil;
            if (owner.waitingForExit) {
                [NSApp replyToApplicationShouldTerminate:YES];
            } else {
                owner.startupError = [NSString stringWithFormat:@"本地 aria2 已退出（状态 %d）。请检查端口 6800 和启动日志。", finishedTask.terminationStatus];
            }
        });
    };
    if ([task launchAndReturnError:&error]) {
        self.ariaTask = task;
    } else {
        self.startupError = [NSString stringWithFormat:@"无法启动 aria2c：%@", error.localizedDescription];
    }
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    if (!self.ariaTask.running) return NSTerminateNow;
    self.waitingForExit = YES;
    [self.ariaTask terminate];
    return NSTerminateLater;
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    [self.webView.configuration.userContentController removeScriptMessageHandlerForName:@"desktop" contentWorld:WKContentWorld.pageWorld];
    [self.rpcSession invalidateAndCancel];
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action decisionHandler:(void (^)(WKNavigationActionPolicy))decide {
    NSURL *url = action.request.URL;
    if (action.targetFrame.isMainFrame && [url.path isEqualToString:self.pageURL.path] && url.isFileURL) {
        decide(WKNavigationActionPolicyAllow);
    } else {
        if (action.navigationType == WKNavigationTypeLinkActivated && [@[@"https", @"http"] containsObject:url.scheme.lowercaseString]) {
            [NSWorkspace.sharedWorkspace openURL:url];
        }
        decide(WKNavigationActionPolicyCancel);
    }
}

- (void)webView:(WKWebView *)webView runOpenPanelWithParameters:(WKOpenPanelParameters *)parameters initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(NSArray<NSURL *> *))complete {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.allowsMultipleSelection = parameters.allowsMultipleSelection;
    panel.canChooseDirectories = parameters.allowsDirectories;
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result) {
        complete(result == NSModalResponseOK ? panel.URLs : nil);
    }];
}

- (void)webView:(WKWebView *)webView runJavaScriptConfirmPanelWithMessage:(NSString *)message initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(BOOL))complete {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = message;
    [alert addButtonWithTitle:@"确认"];
    [alert addButtonWithTitle:@"取消"];
    [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result) {
        complete(result == NSAlertFirstButtonReturn);
    }];
}

- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message replyHandler:(void (^)(id, NSString *))reply {
    if (!message.frameInfo.isMainFrame || ![message.frameInfo.request.URL.path isEqualToString:self.pageURL.path] ||
        !message.frameInfo.request.URL.isFileURL || ![message.body isKindOfClass:NSDictionary.class]) {
        reply(nil, @"请求来自非受信页面");
        return;
    }
    NSDictionary *body = message.body;
    if (([body[@"action"] isEqual:@"localRPC"] || [body[@"action"] isEqual:@"rpc"]) && [body[@"data"] isKindOfClass:NSString.class]) {
        BOOL isLocal = [body[@"action"] isEqual:@"localRPC"];
        NSURL *endpoint = isLocal ? [NSURL URLWithString:LocalRPC] : [NSURL URLWithString:([body[@"endpoint"] isKindOfClass:NSString.class] ? body[@"endpoint"] : @"")];
        // Remote endpoints are proxied too, so file:// pages are not blocked by CORS.
        if (!endpoint || ![endpoint.scheme.lowercaseString isEqual:@"http"] || !endpoint.host.length) {
            reply(nil, @"无效的 RPC 地址，只支持 http 协议");
            return;
        }
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:endpoint cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:15];
        request.HTTPMethod = @"POST";
        request.HTTPBody = [body[@"data"] dataUsingEncoding:NSUTF8StringEncoding];
        [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        if ([body[@"authorization"] isKindOfClass:NSString.class]) {
            [request setValue:body[@"authorization"] forHTTPHeaderField:@"Authorization"];
        }
        [self requestLocalRPC:request retry:(isLocal ? 5 : 0) reply:reply];
    } else if ([body[@"action"] isEqual:@"saveAria2Options"] && [body[@"options"] isKindOfClass:NSDictionary.class]) {
        NSError *error = nil;
        BOOL saved = [self applyOptions:body[@"options"] error:&error];
        reply(@(saved), saved ? nil : (error.localizedDescription ?: @"无法写入 aria2 配置文件"));
    } else if ([body[@"action"] isEqual:@"requestNotifications"]) {
        UNUserNotificationCenter *center = UNUserNotificationCenter.currentNotificationCenter;
        center.delegate = self;
        [center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound) completionHandler:^(BOOL allowed, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{ reply(@(allowed), error.localizedDescription); });
        }];
    } else if ([body[@"action"] isEqual:@"notify"] && [body[@"title"] isKindOfClass:NSString.class] && [body[@"text"] isKindOfClass:NSString.class]) {
        UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
        content.title = body[@"title"];
        content.body = body[@"text"];
        // The legacy MacGap notice played the default alert sound unless told otherwise.
        content.sound = [body[@"sound"] isEqual:@NO] ? nil : UNNotificationSound.defaultSound;
        content.userInfo = @{@"gid": [body[@"gid"] isKindOfClass:NSString.class] ? body[@"gid"] : @""};
        UNNotificationRequest *request = [UNNotificationRequest requestWithIdentifier:NSUUID.UUID.UUIDString content:content trigger:nil];
        [UNUserNotificationCenter.currentNotificationCenter addNotificationRequest:request withCompletionHandler:^(NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{ reply(@(error == nil), error.localizedDescription); });
        }];
    } else {
        reply(nil, @"不支持的原生操作");
    }
}

- (void)requestLocalRPC:(NSURLRequest *)request retry:(NSUInteger)retries reply:(void (^)(id, NSString *))reply {
    [[self.rpcSession dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (retries && error.code == NSURLErrorCannotConnectToHost && self.ariaTask.running) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                    [self requestLocalRPC:request retry:retries - 1 reply:reply];
                });
                return;
            }
            // aria2 can return a JSON-RPC error body with a non-2xx HTTP status.
            if (data.length && !error) {
                NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
                reply(text, text ? nil : @"RPC 响应不是 UTF-8");
            } else {
                reply(nil, self.startupError ?: error.localizedDescription ?: @"RPC 响应为空");
            }
        });
    }] resume];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request completionHandler:(void (^)(NSURLRequest *))complete {
    complete(nil);
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center willPresentNotification:(UNNotification *)notification withCompletionHandler:(void (^)(UNNotificationPresentationOptions))complete {
    complete(UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionList | UNNotificationPresentationOptionSound);
}

// Clicking a completion notice should bring the download list back to the front.
- (void)userNotificationCenter:(UNUserNotificationCenter *)center didReceiveNotificationResponse:(UNNotificationResponse *)response withCompletionHandler:(void (^)(void))complete {
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSApp activateIgnoringOtherApps:YES];
        [self.window makeKeyAndOrderFront:nil];
        NSString *gid = response.notification.request.content.userInfo[@"gid"];
        if (gid.length) {
            NSString *script = [NSString stringWithFormat:@"(function(){var r=document.getElementById('task-gid-%@');if(r){r.scrollIntoView({block:'center'});}},)", gid];
            [self.webView evaluateJavaScript:script completionHandler:nil];
        }
        complete();
    });
}

@end
