#import <Foundation/Foundation.h>
/// Runs the block. Returns the reason if it raised an Objective-C exception (Swift cannot catch those), else nil.
NSString *_Nullable TYCatch(void (NS_NOESCAPE ^_Nonnull block)(void));
