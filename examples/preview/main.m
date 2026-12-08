#import "LanCEF.h"

static NSString *const HistoryMethod = @"Lan.getHistory";

static NSString *JSON(id value) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:value options:0 error:nil];
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

@interface Preview : NSObject <NSApplicationDelegate, NSWindowDelegate>
@property(nonatomic) BOOL smoke, complete;
@property(nonatomic, strong) NSWindow *window;
@property(nonatomic, strong) LanBrowser *browser;
@property(nonatomic, strong) NSURL *page;
@property(nonatomic, copy) NSString *screenshot;
@end

@implementation Preview

- (void)fail:(NSString *)message {
    fprintf(stderr, "Preview failed: %s\n", message.UTF8String);
    [LanCEFRuntime closeAllBrowsersAndQuit];
}

- (void)send:(NSString *)method params:(NSDictionary *)params then:(void (^)(NSDictionary *))then {
    [self.browser sendDevToolsMethod:method params:JSON(params) completion:^(NSString *result, NSString *error) {
        NSData *data = [result dataUsingEncoding:NSUTF8StringEncoding];
        id object = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (error || ![object isKindOfClass:NSDictionary.class]) {
            [self fail:[NSString stringWithFormat:@"%@: %@", method, error ?: @"invalid reply"]];
            return;
        }
        then(object);
    }];
}

- (void)capture {
    [self send:@"Page.captureScreenshot" params:@{@"format": @"png"} then:^(NSDictionary *result) {
        id payload = result[@"data"];
        NSData *png = [payload isKindOfClass:NSString.class] ?
            [[NSData alloc] initWithBase64EncodedString:payload options:0] : nil;
        NSBitmapImageRep *image = png ? [NSBitmapImageRep imageRepWithData:png] : nil;
        if (image.pixelsWide < 300 || image.pixelsHigh < 200 || ![png writeToFile:self.screenshot atomically:YES]) {
            [self fail:@"could not save the rendered page"]; return;
        }
        self.complete = YES;
        printf("Chromium %s · %s · JavaScript, Canvas and %s passed\n%s\n",
               LanCEFRuntime.chromiumVersion.UTF8String, [NSBundle bundleForClass:LanBrowser.class].bundleIdentifier.UTF8String,
               HistoryMethod.UTF8String, self.screenshot.fileSystemRepresentation);
        fflush(stdout);
        if (self.smoke) [LanCEFRuntime closeAllBrowsersAndQuit];
    }];
}

- (void)verifyPage {
    NSString *applicationClass = NSStringFromClass(NSApp.class);
    NSString *browserClass = NSStringFromClass(self.browser.class);
    if (![applicationClass isEqualToString:@"LanApplication"] || ![browserClass isEqualToString:@"LanBrowser"]) {
        [self fail:[NSString stringWithFormat:@"unexpected native classes %@ and %@", applicationClass, browserClass]];
        return;
    }
    [self send:HistoryMethod params:@{} then:^(NSDictionary *history) {
        id encoded = history[@"history"];
        NSData *entries = [encoded isKindOfClass:NSString.class] ?
            [[NSData alloc] initWithBase64EncodedString:encoded options:0] : nil;
        if (![history[@"url"] isEqual:self.page.absoluteString] || ![history[@"index"] isEqual:@0] || !entries.length) {
            [self fail:@"the engine did not return the local page in its history"]; return;
        }
        NSDictionary *runtime = @{@"version": LanCEFRuntime.chromiumVersion,
            @"framework": [NSBundle bundleForClass:LanBrowser.class].bundleIdentifier,
            @"applicationClass": applicationClass, @"browserClass": browserClass,
            @"method": HistoryMethod, @"entry": self.page.lastPathComponent};
        // Wait for the browser to present the updated DOM before capturing it. Check
        // both the background pixel and the ink the wave actually drew across the center.
        NSString *expression = [NSString stringWithFormat:
            @"(async () => { showEngine(%@); await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));"
             "const c = document.querySelector('canvas'), ctx = c.getContext('2d');"
             "const bg = Array.from(ctx.getImageData(0, 0, 1, 1).data);"
             "const rows = ctx.getImageData(c.width / 2, 0, 1, c.height).data;"
             "const ink = rows.filter((v, i) => i %% 4 === 1 && v > 100).length;"
             "return { pixel: bg, ink }; })()", JSON(runtime)];
        [self send:@"Runtime.evaluate" params:@{@"expression": expression, @"returnByValue": @YES, @"awaitPromise": @YES}
             then:^(NSDictionary *result) {
            NSDictionary *proof = result[@"result"][@"value"];
            if (![proof isKindOfClass:NSDictionary.class] || ![proof[@"pixel"] isEqual:@[@16,@36,@53,@255]]
                || [proof[@"ink"] integerValue] < 8) {
                [self fail:@"JavaScript did not return the rendered canvas pixels"]; return;
            }
            [self capture];
        }];
    }];
}

- (void)open {
    self.page = [NSBundle.mainBundle URLForResource:@"index" withExtension:@"html"];
    if (!self.page) { [self fail:@"missing local page"]; return; }
    NSRect frame = NSMakeRect(0, 0, 880, 575);
    self.window = [[NSWindow alloc] initWithContentRect:frame
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable
        backing:NSBackingStoreBuffered defer:NO];
    self.window.title = @"Lan.engine";
    self.window.minSize = NSMakeSize(550, 400);
    self.window.releasedWhenClosed = NO;
    self.window.delegate = self;
    self.browser = [[LanBrowser alloc] initWithFrame:frame url:self.page.absoluteString delegate:nil];
    self.window.contentView = self.browser.containerView;
    [self.window center];
    if (self.smoke) {
        [self.window orderFront:nil];
    } else {
        [self.window makeKeyAndOrderFront:nil];
        [NSApp activateIgnoringOtherApps:YES];
    }
    [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *timer) {
        if (self.browser.hasCommittedLoad && !self.browser.isLoading && [self.browser.currentURL isEqual:self.page.absoluteString]) {
            [timer invalidate];
            [self verifyPage];
        }
    }];
}

- (void)windowWillClose:(NSNotification *)notification {
    [LanCEFRuntime closeAllBrowsersAndQuit];
}

@end

int main(void) {
    @autoreleasepool {
        NSApplication *app = [LanApplication sharedApplication];
        Preview *preview = [Preview new];
        NSDictionary *env = NSProcessInfo.processInfo.environment;
        preview.smoke = [env[@"LAN_PREVIEW_MODE"] isEqual:@"smoke"];
        preview.screenshot = env[@"LAN_PREVIEW_SCREENSHOT"];
        NSString *profile = env[@"LAN_PREVIEW_PROFILE"];
        if (!profile.length || !preview.screenshot.length) return 2;
        app.delegate = preview;
        [app setActivationPolicy:preview.smoke ? NSApplicationActivationPolicyAccessory : NSApplicationActivationPolicyRegular];
        NSMenu *menu = [NSMenu new];
        NSMenuItem *appMenu = [menu addItemWithTitle:@"Lan.engine" action:nil keyEquivalent:@""];
        appMenu.submenu = [NSMenu new];
        [appMenu.submenu addItemWithTitle:@"Quit Lan.engine" action:@selector(terminate:) keyEquivalent:@"q"];
        app.mainMenu = menu;
        if (![LanCEFRuntime initializeWithCachePath:profile userAgentProduct:@""
            logPath:[profile stringByAppendingPathComponent:@"chromium.log"] locale:nil useChromeStyle:NO useMockKeychain:YES]) return 1;
        if (@available(macOS 27, *)) [LanCEFRuntime setEnabledFeatures:@[@"MacOcclusionForceShutoff"]];
        [LanCEFRuntime whenReady:^{
            dispatch_async(dispatch_get_main_queue(), ^{ [preview open]; });
        }];
        [NSTimer scheduledTimerWithTimeInterval:40 repeats:NO block:^(NSTimer *timer) {
            if (!preview.complete) [preview fail:@"timed out waiting for the page and its engine replies"];
        }];
        [LanCEFRuntime runMessageLoop];
        [LanCEFRuntime shutdown];
        return preview.complete ? 0 : 1;
    }
}
