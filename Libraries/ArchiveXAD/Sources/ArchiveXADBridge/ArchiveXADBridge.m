#import "ArchiveXADBridge.h"
#import <XADMaster/XADArchiveParser.h>
#import <XADMaster/XADException.h>
#import <XADMaster/XADPath.h>

NSErrorDomain const FTXADErrorDomain = @"com.anteo.Crossbelt.XADMaster";

static void SetArchiveError(NSError **error, FTXADErrorCode code, XADError reason) {
    if (error) {
        *error = [NSError errorWithDomain:FTXADErrorDomain
                                     code:code
                                 userInfo:@{NSLocalizedDescriptionKey: [XADException describeXADError:reason]}];
    }
}

@interface FTXADEntry ()
@property (nonatomic, readwrite) NSString *path;
@property (nonatomic, readwrite, nullable) NSNumber *size;
@property (nonatomic, readwrite, nullable) NSDate *modified;
@property (nonatomic, readwrite) FTXADEntryKind kind;
@property (nonatomic, readwrite) BOOL encrypted;
@property (nonatomic) NSDictionary *dictionary;
@end

@implementation FTXADEntry
@end

@interface FTXADStream ()
@property (nonatomic) FTXADArchive *archive;
@property (nonatomic) CSHandle *handle;
@property (nonatomic, nullable) NSNumber *size;
@property (nonatomic) unsigned long long bytesRead;
@property (nonatomic) BOOL encrypted;
@end

@interface FTXADArchive ()
@property (nonatomic, readwrite) NSArray<FTXADEntry *> *entries;
@property (nonatomic, readwrite) BOOL requestedCatalogPassword;
@property (nonatomic) XADArchiveParser *parser;
@property (nonatomic, nullable, copy) NSString *password;
@property (nonatomic, copy) BOOL (^cancelled)(void);
@property (nonatomic) NSMutableArray<FTXADEntry *> *catalog;
@property (nonatomic) BOOL requestedPassword;
- (void)setReadError:(NSError **)error reason:(XADError)reason encrypted:(BOOL)encrypted;
@end

@implementation FTXADArchive

- (instancetype)initWithURL:(NSURL *)url password:(NSString *)password
                  cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    self = [super init];
    if (!self) return nil;
    self.password = password;
    self.cancelled = cancelled;
    self.catalog = [NSMutableArray array];

    @try {
        XADError parserError = XADNoError;
        self.parser = [XADArchiveParser archiveParserForPath:url.path error:&parserError];
        if (!self.parser) {
            [self setReadError:error reason:parserError encrypted:NO];
            return nil;
        }
        [self.parser setDelegate:self];
        [self.parser parse];
        if (self.cancelled()) {
            SetArchiveError(error, FTXADErrorCodeCancelled, XADBreakError);
            return nil;
        }
        self.requestedCatalogPassword = self.requestedPassword;
        self.entries = [self.catalog copy];
        self.catalog = nil;
        return self;
    } @catch (NSException *exception) {
        [self setReadError:error reason:[XADException parseException:exception] encrypted:self.requestedPassword];
        return nil;
    }
}

- (void)archiveParserNeedsPassword:(XADArchiveParser *)parser {
    self.requestedPassword = YES;
    if (!self.password) [XADException raisePasswordException];
    [parser setPassword:self.password];
}

- (BOOL)archiveParsingShouldStop:(XADArchiveParser *)parser {
    return self.cancelled();
}

- (void)archiveParser:(XADArchiveParser *)parser foundEntryWithDictionary:(NSDictionary *)dictionary {
    if ([dictionary[XADIsResourceForkKey] boolValue]) return;
    XADPath *path = dictionary[XADFileNameKey];
    if (![path isKindOfClass:[XADPath class]] || [path isAbsolute]) return;

    FTXADEntry *entry = [[FTXADEntry alloc] init];
    entry.path = [path string];
    entry.dictionary = dictionary;
    entry.size = dictionary[XADFileSizeKey];
    entry.modified = dictionary[XADLastModificationDateKey];
    entry.encrypted = [dictionary[XADIsEncryptedKey] boolValue];
    if ([dictionary[XADIsLinkKey] boolValue] || [dictionary[XADIsHardLinkKey] boolValue] ||
        dictionary[XADLinkDestinationKey]) {
        entry.kind = FTXADEntryKindLink;
    } else if ([dictionary[XADIsCorruptedKey] boolValue] ||
               [dictionary[XADIsCharacterDeviceKey] boolValue] ||
               [dictionary[XADIsBlockDeviceKey] boolValue] || [dictionary[XADIsFIFOKey] boolValue]) {
        entry.kind = FTXADEntryKindOther;
    } else {
        entry.kind = [dictionary[XADIsDirectoryKey] boolValue] ? FTXADEntryKindDirectory : FTXADEntryKindFile;
    }
    [self.catalog addObject:entry];
}

- (FTXADStream *)streamForEntry:(FTXADEntry *)entry error:(NSError **)error {
    if (entry.kind != FTXADEntryKindFile) {
        SetArchiveError(error, FTXADErrorCodeLibrary, XADNotSupportedError);
        return nil;
    }
    if (entry.encrypted && !self.password) {
        SetArchiveError(error, FTXADErrorCodePasswordRequired, XADPasswordError);
        return nil;
    }
    @try {
        CSHandle *handle = [self.parser handleForEntryWithDictionary:entry.dictionary wantChecksum:YES];
        if (!handle) {
            SetArchiveError(error, FTXADErrorCodeUnsupported, XADNotSupportedError);
            return nil;
        }
        FTXADStream *stream = [[FTXADStream alloc] init];
        stream.archive = self;
        stream.handle = handle;
        stream.size = entry.size;
        stream.encrypted = entry.encrypted;
        return stream;
    } @catch (NSException *exception) {
        [self setReadError:error reason:[XADException parseException:exception] encrypted:entry.encrypted];
        return nil;
    }
}

- (void)setReadError:(NSError **)error reason:(XADError)reason encrypted:(BOOL)encrypted {
    if (self.cancelled()) {
        SetArchiveError(error, FTXADErrorCodeCancelled, XADBreakError);
    } else if (reason == XADPasswordError) {
        SetArchiveError(error, self.password ? FTXADErrorCodeIncorrectPassword : FTXADErrorCodePasswordRequired, reason);
    } else if (reason == XADNotSupportedError) {
        SetArchiveError(error, FTXADErrorCodeUnsupported, reason);
    } else if (encrypted && self.password &&
               (reason == XADChecksumError || reason == XADIllegalDataError ||
                reason == XADInputError || reason == XADDecrunchError)) {
        SetArchiveError(error, FTXADErrorCodeIncorrectPassword, reason);
    } else {
        SetArchiveError(error, FTXADErrorCodeLibrary, reason == XADNoError ? XADFiletypeError : reason);
    }
}
@end

@implementation FTXADStream

- (NSData *)readUpToLength:(int)length error:(NSError **)error {
    @try {
        NSData *bytes = [self.handle readDataOfLengthAtMost:length];
        self.bytesRead += bytes.length;
        if (self.size && self.bytesRead > self.size.unsignedLongLongValue) {
            [self.archive setReadError:error reason:XADIllegalDataError encrypted:self.encrypted];
            return nil;
        }
        if (bytes.length == 0 &&
            ((self.size && self.bytesRead != self.size.unsignedLongLongValue) ||
             ([self.handle hasChecksum] && ![self.handle isChecksumCorrect]))) {
            [self.archive setReadError:error reason:XADChecksumError encrypted:self.encrypted];
            return nil;
        }
        return bytes;
    } @catch (NSException *exception) {
        [self.archive setReadError:error reason:[XADException parseException:exception] encrypted:self.encrypted];
        return nil;
    }
}
@end
