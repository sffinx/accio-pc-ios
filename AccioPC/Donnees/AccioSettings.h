// Copie des réglages enregistrés. Les modifier ne change rien avant AccioStore saveSettings:.

#import <Foundation/Foundation.h>

// Valeurs enregistrées (preferredCodec) : ne pas les renuméroter.
typedef NS_ENUM(int, AccioCodec) {
    AccioCodecAuto = 0,
    AccioCodecH264 = 1,
    AccioCodecHEVC = 2,
    AccioCodecAV1 = 3,
};

@interface AccioSettings : NSObject
@property (nonatomic, strong) NSNumber *bitrate;
@property (nonatomic, strong) NSNumber *framerate;
@property (nonatomic, strong) NSNumber *height;
@property (nonatomic, strong) NSNumber *width;
@property (nonatomic, strong) NSNumber *audioConfig;
@property (nonatomic, strong) NSNumber *onscreenControls;
@property (nonatomic, strong) NSString *uniqueId;
@property (nonatomic) AccioCodec preferredCodec;
@property (nonatomic) BOOL useFramePacing;
@property (nonatomic) BOOL multiController;
@property (nonatomic) BOOL swapABXYButtons;
@property (nonatomic) BOOL playAudioOnPC;
@property (nonatomic) BOOL optimizeGames;
@property (nonatomic) BOOL enableHdr;
@property (nonatomic) BOOL btMouseSupport;
@property (nonatomic) BOOL absoluteTouchMode;
@property (nonatomic) BOOL statsOverlay;
@end
