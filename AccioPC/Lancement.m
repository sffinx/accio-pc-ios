// Accio PC: entry point; UIKit runs the app with its delegate.
#import <UIKit/UIKit.h>

#import "AccioAppli.h"

int main(int argc, char *argv[]) {
    NSString *delegue;
    @autoreleasepool {
        delegue = NSStringFromClass(AccioAppli.class);
    }
    return UIApplicationMain(argc, argv, nil, delegue);
}
