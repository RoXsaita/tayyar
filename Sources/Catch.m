#import "Catch.h"
NSString *TYCatch(void (NS_NOESCAPE ^block)(void)) {
    @try { block(); return nil; }
    @catch (NSException *e) { return e.reason ?: e.name; }
}
