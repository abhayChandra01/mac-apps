#import <AppKit/AppKit.h>
int main(void){@autoreleasepool{
NSApplication *app=[NSApplication sharedApplication];
[app setActivationPolicy:NSApplicationActivationPolicyAccessory];
NSPanel *p=[[NSPanel alloc]initWithContentRect:NSMakeRect(300,300,200,32) styleMask:NSWindowStyleMaskBorderless|NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
p.contentView.wantsLayer=YES;p.contentView.layer.backgroundColor=NSColor.blackColor.CGColor;
[p orderFrontRegardless];[app run];}}
