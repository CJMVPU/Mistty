// C imports here are exposed to Swift.

#import <CoreGraphics/CoreGraphics.h>
#import "../Session/SessionChild.h"
#import "ObjCExceptionCatcher.h"

// WindowServer's per-window radius API is shared by normal and quick windows.
extern int32_t CGSDefaultConnectionForThread(void);
extern int32_t CGSSetWindowBackgroundBlurRadius(int32_t connection, CGWindowID window, int32_t radius);
