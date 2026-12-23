#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs `block` and returns the Objective-C exception it raised, or nil.
/// Swift cannot catch NSException; without this, one thrown by Cocoa (e.g. ScriptingBridge
/// enumerating a browser window that closed mid-poll) aborts the whole app.
NSException * _Nullable RSCatchObjCException(NS_NOESCAPE void (^block)(void));

NS_ASSUME_NONNULL_END
