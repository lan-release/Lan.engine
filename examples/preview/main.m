#import "LanEngine.h"
#import <objc/runtime.h>
#import <sqlite3.h>

static NSString *const HistoryMethod = @"Lan.getHistory";

static NSString *JSON(id value) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:value options:0 error:nil];
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

// preview.sh owns this disposable profile. Never read the history of an installed browser.
static NSString *HistoryFixture(void) {
    NSString *profile = NSProcessInfo.processInfo.environment[@"LAN_PREVIEW_PROFILE"];
    NSString *path = [profile stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    sqlite3 *db = NULL;
    int status = sqlite3_open(path.fileSystemRepresentation, &db);
    if (status == SQLITE_OK) {
        status = sqlite3_exec(db,
            "CREATE TABLE visits(url, title, visits, typed, last);"
            "INSERT INTO visits VALUES ('https://lan-smoke.test/import', 'LanSmokeImport', 7, 2, 13380000000000000),"
            "('file:///skipped', 'LanSmokeImport', 1, 0, 13380000000000000);"
            // Cross the importer's 500-row yield boundary.
            "WITH RECURSIVE batch(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM batch WHERE n<500) "
            "INSERT INTO visits SELECT 'https://lan-smoke.test/batch/'||n, 'Batch', 1, 0, 13380000000000000 FROM batch;",
            NULL, NULL, NULL);
    }
    sqlite3_close(db);
    return status == SQLITE_OK ? path : nil;
}

@interface Preview : NSObject <NSApplicationDelegate, NSWindowDelegate>
@property(nonatomic) BOOL smoke, complete;
@property(nonatomic, strong) NSWindow *window;
@property(nonatomic, strong) LanBrowser *browser, *duplicate, *peek, *privateCopy;
@property(nonatomic, strong) NSURL *page;
@property(nonatomic, copy) NSString *screenshot;
@end

@implementation Preview

- (void)fail:(NSString *)message {
    fprintf(stderr, "Preview failed: %s\n", message.UTF8String);
    [LanEngineRuntime closeAllBrowsersAndQuit];
}

- (void)send:(NSString *)method on:(LanBrowser *)browser params:(NSDictionary *)params then:(void (^)(NSDictionary *))then {
    [browser sendDevToolsMethod:method params:JSON(params) completion:^(NSString *result, NSString *error) {
        NSData *data = [result dataUsingEncoding:NSUTF8StringEncoding];
        id object = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (error || ![object isKindOfClass:NSDictionary.class]) {
            [self fail:[NSString stringWithFormat:@"%@: %@", method, error ?: @"invalid reply"]];
            return;
        }
        then(object);
    }];
}

- (void)whenLoaded:(LanBrowser *)browser at:(NSString *)url then:(void (^)(void))then {
    [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *timer) {
        if (browser.hasCommittedLoad && !browser.isLoading && [browser.currentURL isEqual:url]) {
            [timer invalidate];
            then();
        }
    }];
}

- (void)finish {
    self.complete = YES;
    printf("Chromium %s · %s · JavaScript, Canvas and %s passed\n%s\n",
           LanEngineRuntime.chromiumVersion.UTF8String, [NSBundle bundleForClass:LanBrowser.class].bundleIdentifier.UTF8String,
           HistoryMethod.UTF8String, self.screenshot.fileSystemRepresentation);
    if (self.smoke) puts("Page handover color, tab duplication, Peek session storage, history import and password prompt API passed");
    fflush(stdout);
    if (self.smoke) [LanEngineRuntime closeAllBrowsersAndQuit];
}

- (void)verifyRetry:(NSString *)path query:(NSString *)query {
    [LanEngineRuntime importHistoryFrom:path query:query profilePath:nil completion:^(NSInteger added) {
        if (added != 0) { [self fail:@"re-importing the same history added visits"]; return; }
        NSString *absent = [path stringByAppendingString:@".missing"];
        [LanEngineRuntime importHistoryFrom:absent query:query profilePath:nil completion:^(NSInteger result) {
            if (result != -1 || [NSFileManager.defaultManager fileExistsAtPath:absent]) {
                [self fail:@"missing history should fail without creating a database"]; return;
            }
            [self finish];
        }];
    }];
}

- (void)verifyImport {
    NSString *path = HistoryFixture();
    if (!path) { [self fail:@"could not create synthetic history"]; return; }
    NSString *query = @"SELECT url, title, visits, typed, last FROM visits";
    [LanEngineRuntime importHistoryFrom:path query:query profilePath:nil completion:^(NSInteger added) {
        if (added != 501) { [self fail:@"expected all 501 HTTPS rows and no local file"]; return; }
        [LanEngineRuntime searchHistory:@"LanSmokeImport" profilePath:nil maxCount:5 completion:^(NSArray *rows) {
            NSDictionary *row = rows.firstObject;
            if (rows.count != 1 || ![row[@"url"] isEqual:@"https://lan-smoke.test/import"] ||
                ![row[@"visitCount"] isEqual:@7] || ![row[@"typedCount"] isEqual:@2]) {
                [self fail:@"imported history did not match the synthetic visit"]; return;
            }
            [self verifyRetry:path query:query];
        }];
    }];
}

- (void)verifyPrivateCopy {
    // A different browser context must load only the requested address.
    NSString *url = self.browser.currentURL;
    self.privateCopy = [[LanBrowser alloc] initWithFrame:self.browser.containerView.bounds url:url
        delegate:nil incognito:YES profilePath:nil duplicating:self.browser];
    [self.browser.containerView addSubview:self.privateCopy.containerView];
    [self whenLoaded:self.privateCopy at:url then:^{
        NSString *check = @"history.length === 1 && sessionStorage.getItem('marker') === null";
        [self send:@"Runtime.evaluate" on:self.privateCopy params:@{@"expression":check} then:^(NSDictionary *result) {
            if (![result[@"result"][@"value"] isEqual:@YES]) {
                [self fail:@"private tab inherited the source tab's history or session storage"]; return;
            }
            [self verifyImport];
        }];
    }];
}

- (void)verifyCopy:(LanBrowser *)browser historyLength:(NSInteger)length then:(void (^)(void))then {
    NSString *check = [NSString stringWithFormat:
        @"history.length === %ld && sessionStorage.getItem('marker') === 'source' && "
         "(sessionStorage.setItem('marker','copy'), sessionStorage.getItem('marker') === 'copy')", (long)length];
    [self send:@"Runtime.evaluate" on:browser params:@{@"expression":check} then:^(NSDictionary *copy) {
        if (![copy[@"result"][@"value"] isEqual:@YES]) {
            [self fail:[NSString stringWithFormat:@"unexpected history or session storage at %@", browser.currentURL]];
            return;
        }
        [self send:@"Runtime.evaluate" on:self.browser params:@{@"expression":@"sessionStorage.getItem('marker')"}
             then:^(NSDictionary *original) {
            if (![original[@"result"][@"value"] isEqual:@"source"]) {
                [self fail:@"writing to the copy changed the source"]; return;
            }
            then();
        }];
    }];
}

- (void)verifyPeek {
    // A link opened in Peek keeps this site's session but starts a new history.
    NSString *url = [self.page.absoluteString stringByAppendingString:@"?peek"];
    self.peek = [[LanBrowser alloc] initWithFrame:self.browser.containerView.bounds url:url
        delegate:nil incognito:NO profilePath:nil duplicating:self.browser];
    [self.browser.containerView addSubview:self.peek.containerView];
    [self whenLoaded:self.peek at:url then:^{
        [self verifyCopy:self.peek historyLength:1 then:^{ [self verifyPrivateCopy]; }];
    }];
}

- (void)verifyDuplicate {
    NSString *url = [self.page.absoluteString stringByAppendingString:@"#copy"];
    NSString *seed = @"sessionStorage.setItem('marker','source'); history.pushState(null,'','#copy'); location.href";
    [self send:@"Runtime.evaluate" on:self.browser params:@{@"expression":seed} then:^(NSDictionary *result) {
        if (![result[@"result"][@"value"] isEqual:url]) { [self fail:@"could not seed the source tab"]; return; }
        // Let the browser commit the fragment before the engine checks the source's current URL.
        [self whenLoaded:self.browser at:url then:^{
            self.duplicate = [[LanBrowser alloc] initWithFrame:self.browser.containerView.bounds url:url
                delegate:nil incognito:NO profilePath:nil duplicating:self.browser];
            [self.browser.containerView addSubview:self.duplicate.containerView];
            [self whenLoaded:self.duplicate at:url then:^{
                [self verifyCopy:self.duplicate historyLength:2 then:^{ [self verifyPeek]; }];
            }];
        }];
    }];
}

- (void)capture {
    [self send:@"Page.captureScreenshot" on:self.browser params:@{@"format": @"png"} then:^(NSDictionary *result) {
        id payload = result[@"data"];
        NSData *png = [payload isKindOfClass:NSString.class] ?
            [[NSData alloc] initWithBase64EncodedString:payload options:0] : nil;
        NSBitmapImageRep *image = png ? [NSBitmapImageRep imageRepWithData:png] : nil;
        if (image.pixelsWide < 300 || image.pixelsHigh < 200 || ![png writeToFile:self.screenshot atomically:YES]) {
            [self fail:@"could not save the rendered page"]; return;
        }
        if (self.smoke) [self verifyDuplicate];
        else [self finish];
    }];
}

- (void)verifyPage {
    NSString *applicationClass = NSStringFromClass(NSApp.class);
    NSString *browserClass = NSStringFromClass(self.browser.class);
    if (![applicationClass isEqualToString:@"LanApplication"] || ![browserClass isEqualToString:@"LanBrowser"]) {
        [self fail:[NSString stringWithFormat:@"unexpected native classes %@ and %@", applicationClass, browserClass]];
        return;
    }
    if (self.smoke && (![LanBrowser instancesRespondToSelector:@selector(initWithFrame:url:delegate:incognito:profilePath:duplicating:)] ||
        ![LanEngineRuntime respondsToSelector:@selector(importHistoryFrom:query:profilePath:completion:)] ||
        !protocol_getMethodDescription(@protocol(LanBrowserDelegate), @selector(browser:asksPasswordSave:completion:), NO, YES).name)) {
        [self fail:@"missing tab duplication, history import or optional password prompt API"]; return;
    }
    if (self.smoke) {
        if (![self.browser respondsToSelector:@selector(setHandoverColor:)] ||
            ![self.browser respondsToSelector:@selector(handoverColor)]) {
            [self fail:@"missing page handover color API"]; return;
        }
        NSMutableString *color = [@"#102435" mutableCopy];
        self.browser.handoverColor = color;
        [color setString:@"#FFFFFF"];
        if (![self.browser.handoverColor isEqual:@"#102435"]) { [self fail:@"page did not copy its handover color"]; return; }
        self.browser.handoverColor = nil;
        if (self.browser.handoverColor) { [self fail:@"page did not clear its handover color"]; return; }
    }
    [self send:HistoryMethod on:self.browser params:@{} then:^(NSDictionary *history) {
        id encoded = history[@"history"];
        NSData *entries = [encoded isKindOfClass:NSString.class] ?
            [[NSData alloc] initWithBase64EncodedString:encoded options:0] : nil;
        if (![history[@"url"] isEqual:self.page.absoluteString] || ![history[@"index"] isEqual:@0] || !entries.length) {
            [self fail:@"the engine did not return the local page in its history"]; return;
        }
        NSDictionary *runtime = @{@"version": LanEngineRuntime.chromiumVersion,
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
        [self send:@"Runtime.evaluate" on:self.browser params:@{@"expression": expression, @"returnByValue": @YES, @"awaitPromise": @YES}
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
    [self whenLoaded:self.browser at:self.page.absoluteString then:^{ [self verifyPage]; }];
}

- (void)windowWillClose:(NSNotification *)notification {
    [LanEngineRuntime closeAllBrowsersAndQuit];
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
        if (![LanEngineRuntime initializeWithCachePath:profile userAgentProduct:@""
            logPath:[profile stringByAppendingPathComponent:@"chromium.log"] locale:nil useChromeStyle:NO useMockKeychain:YES]) return 1;
        if (@available(macOS 27, *)) [LanEngineRuntime setEnabledFeatures:@[@"MacOcclusionForceShutoff"]];
        [LanEngineRuntime whenReady:^{
            dispatch_async(dispatch_get_main_queue(), ^{ [preview open]; });
        }];
        [NSTimer scheduledTimerWithTimeInterval:40 repeats:NO block:^(NSTimer *timer) {
            if (!preview.complete) [preview fail:@"timed out waiting for the page and its engine replies"];
        }];
        [LanEngineRuntime runMessageLoop];
        [LanEngineRuntime shutdown];
        return preview.complete ? 0 : 1;
    }
}
