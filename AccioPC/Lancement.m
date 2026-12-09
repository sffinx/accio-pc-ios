// Accio PC: entry point; UIKit runs the app with its delegate.
#import <UIKit/UIKit.h>

#import "AppDelegate.h"

int main(int argc, char *argv[]) {
    NSString *delegue;
    @autoreleasepool {
        delegue = NSStringFromClass(AppDelegate.class);
    }
    return UIApplicationMain(argc, argv, nil, delegue);
}
