// The native sheet follows the page view while Chromium owns the dialog.
#ifndef LAN_PAGE_DIALOG_SHEET_H_
#define LAN_PAGE_DIALOG_SHEET_H_

#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface LanPageDialogSheet : NSView
- (instancetype)initWithTitle:(NSString*)title
                      message:(NSString*)message
                       accept:(NSString*)accept
                       cancel:(nullable NSString*)cancel
                       prompt:(nullable NSString*)prompt;
- (void)showOverView:(NSView*)view completion:(void (^)(NSModalResponse))completion;
- (NSString*)userInput;
// Chromium already resolved the dialog. Remove its UI without answering again.
- (void)close;
@end

NS_ASSUME_NONNULL_END

#endif  // LAN_PAGE_DIALOG_SHEET_H_
