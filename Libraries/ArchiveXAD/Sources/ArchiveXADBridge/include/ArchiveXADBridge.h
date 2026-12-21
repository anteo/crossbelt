#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSErrorDomain const FTXADErrorDomain;

typedef NS_ENUM(NSInteger, FTXADErrorCode) {
    FTXADErrorCodeLibrary = 1,
    FTXADErrorCodePasswordRequired,
    FTXADErrorCodeIncorrectPassword,
    FTXADErrorCodeCancelled,
    FTXADErrorCodeUnsupported,
};

typedef NS_ENUM(NSInteger, FTXADEntryKind) {
    FTXADEntryKindFile,
    FTXADEntryKindDirectory,
    FTXADEntryKindLink,
    FTXADEntryKindOther,
};

@interface FTXADEntry : NSObject
@property (nonatomic, readonly) NSString *path;
@property (nonatomic, readonly, nullable) NSNumber *size;
@property (nonatomic, readonly, nullable) NSDate *modified;
@property (nonatomic, readonly) FTXADEntryKind kind;
@property (nonatomic, readonly) BOOL encrypted;
@end

@interface FTXADStream : NSObject
- (nullable NSData *)readUpToLength:(int)length error:(NSError **)error NS_SWIFT_NAME(read(upTo:));
@end

@interface FTXADArchive : NSObject
@property (nonatomic, readonly) NSArray<FTXADEntry *> *entries;
@property (nonatomic, readonly) BOOL requestedCatalogPassword;

- (nullable instancetype)initWithURL:(NSURL *)url
                            password:(nullable NSString *)password
                           cancelled:(BOOL (^)(void))cancelled
                               error:(NSError **)error NS_SWIFT_NAME(init(url:password:cancelled:));
- (nullable FTXADStream *)streamForEntry:(FTXADEntry *)entry
                                  error:(NSError **)error NS_SWIFT_NAME(stream(for:));
@end

NS_ASSUME_NONNULL_END
