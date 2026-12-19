// Independent of the order API so saved labels remain reachable with no signal.
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreImage/CoreImage.h>
#import <CommonCrypto/CommonDigest.h>
#import <objc/runtime.h>

static NSURL *HVFolder(void) {
    NSURL *base = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
                                                     inDomains:NSUserDomainMask].firstObject;
    return [base URLByAppendingPathComponent:@"HVOffline" isDirectory:YES];
}

static NSArray<NSURL *> *HVFiles(void) {
    NSArray *files = [NSFileManager.defaultManager contentsOfDirectoryAtURL:HVFolder()
        includingPropertiesForKeys:nil options:NSDirectoryEnumerationSkipsHiddenFiles error:nil];
    NSMutableArray *images = [NSMutableArray array];
    for (NSURL *url in files) if ([url.pathExtension isEqual:@"png"]) [images addObject:url];
    return [images sortedArrayUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) {
        return [b.lastPathComponent compare:a.lastPathComponent];
    }];
}

// Serialize detection, writes and deletions. Never put the QR payload in a filename.
static dispatch_queue_t HVWorker(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("hv.offline", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

static BOOL HVSave(UIImage *image, BOOL automatic) {
    NSData *png = UIImagePNGRepresentation(image);
    if (!png.length || png.length > 16 * 1024 * 1024) return NO;
    NSURL *folder = HVFolder();
    if (![NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:YES
        attributes:nil error:nil] || ![folder setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil]) return NO;
    NSString *suffix = NSUUID.UUID.UUIDString;
    if (automatic) {
        unsigned char digest[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(png.bytes, (CC_LONG)png.length, digest);
        NSMutableString *hex = [NSMutableString string];
        for (NSUInteger i = 0; i < sizeof digest; i++) [hex appendFormat:@"%02x", digest[i]];
        suffix = [NSString stringWithFormat:@"QR-%@.png", hex];
        NSUInteger count = 0;
        for (NSURL *file in HVFiles()) {
            if ([file.lastPathComponent hasSuffix:suffix]) return YES;
            if ([file.lastPathComponent containsString:@"-QR-"]) count++;
        }
        if (count >= 50) return NO;
    } else {
        suffix = [suffix stringByAppendingString:@".png"];
    }
    NSString *name = [NSString stringWithFormat:@"%.0f-%@", NSDate.date.timeIntervalSince1970 * 1000, suffix];
    return [png writeToURL:[folder URLByAppendingPathComponent:name]
                   options:NSDataWritingAtomic | NSDataWritingFileProtectionComplete error:nil];
}

@interface HVOfflineList : UITableViewController
@property(nonatomic, copy) NSArray<NSURL *> *files;
@end

@implementation HVOfflineList
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    self.files = HVFiles();
    self.title = self.files.count ? @"Saved offline" : @"No saved images";
    [self.tableView reloadData];
}
- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section {
    return self.files.count;
}
- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)index {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    NSURL *file = self.files[index.row];
    UIListContentConfiguration *content = cell.defaultContentConfiguration;
    content.text = [file.lastPathComponent containsString:@"-QR-"] ? @"QR code" : @"Saved screen";
    NSDate *date = [NSDate dateWithTimeIntervalSince1970:file.lastPathComponent.doubleValue / 1000];
    content.secondaryText = [NSDateFormatter localizedStringFromDate:date dateStyle:NSDateFormatterMediumStyle
                                                          timeStyle:NSDateFormatterMediumStyle];
    content.image = [[UIImage imageWithContentsOfFile:file.path] imageByPreparingThumbnailOfSize:CGSizeMake(60,60)];
    cell.contentConfiguration = content;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}
- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)index {
    UIImage *image = [UIImage imageWithContentsOfFile:self.files[index.row].path];
    if (!image) return;
    UIViewController *page = [UIViewController new];
    UIImageView *view = [[UIImageView alloc] initWithImage:image];
    view.backgroundColor = UIColor.whiteColor;
    view.contentMode = UIViewContentModeScaleAspectFit;
    view.layer.magnificationFilter = kCAFilterNearest;
    page.view.backgroundColor = UIColor.whiteColor;
    [page.view addSubview:view];
    view.translatesAutoresizingMaskIntoConstraints = NO;
    UILayoutGuide *area = page.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [view.leadingAnchor constraintEqualToAnchor:area.leadingAnchor constant:12],
        [view.trailingAnchor constraintEqualToAnchor:area.trailingAnchor constant:-12],
        [view.topAnchor constraintEqualToAnchor:area.topAnchor],
        [view.bottomAnchor constraintEqualToAnchor:area.bottomAnchor]
    ]];
    [self.navigationController pushViewController:page animated:YES];
}
- (void)tableView:(UITableView *)table commitEditingStyle:(UITableViewCellEditingStyle)style
forRowAtIndexPath:(NSIndexPath *)index {
    if (style != UITableViewCellEditingStyleDelete) return;
    NSURL *file = self.files[index.row];
    dispatch_sync(HVWorker(), ^{ [NSFileManager.defaultManager removeItemAtURL:file error:nil]; });
    self.files = HVFiles();
    [table reloadData];
}
@end

void HVOpenOffline(UIViewController *from) {
    [from.navigationController pushViewController:[HVOfflineList new] animated:YES];
}

@interface HVCollector : NSObject
@property(nonatomic, weak) UIWindow *window;
@property(nonatomic, strong) NSHashTable<UIImage *> *seen;
@property(nonatomic) BOOL busy;
@end

@implementation HVCollector
- (UIImage *)candidate:(UIView *)view {
    if (view.hidden || view.alpha < 0.1) return nil;
    if ([view isKindOfClass:UIImageView.class]) {
        UIImage *image = ((UIImageView *)view).image;
        CGSize size = image.size;
        if (image.CGImage && size.width == size.height && view.bounds.size.width >= 100 &&
            CGImageGetWidth(image.CGImage) <= 4096 && ![self.seen containsObject:image] &&
            CGRectIntersectsRect([view convertRect:view.bounds toView:self.window], self.window.bounds)) return image;
    }
    for (UIView *child in view.subviews.reverseObjectEnumerator) {
        UIImage *image = [self candidate:child];
        if (image) return image;
    }
    return nil;
}
- (void)scan {
    if (self.busy || ![NSUserDefaults.standardUserDefaults boolForKey:@"HVAutoQR"] ||
        !self.window.isKeyWindow || self.window.windowScene.activationState != UISceneActivationStateForegroundActive) return;
    UIViewController *top = self.window.rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    if ([top isKindOfClass:UINavigationController.class] &&
        [((UINavigationController *)top).viewControllers.firstObject isKindOfClass:NSClassFromString(@"HVMenuController")]) return;
    UIImage *image = [self candidate:top.view];
    if (!image) return;
    [self.seen addObject:image];
    self.busy = YES;
    dispatch_async(HVWorker(), ^{
        static CIDetector *detector;
        if (!detector) detector = [CIDetector detectorOfType:CIDetectorTypeQRCode context:nil options:nil];
        CIImage *input = [CIImage imageWithCGImage:image.CGImage];
        if ([detector featuresInImage:input].count && [NSUserDefaults.standardUserDefaults boolForKey:@"HVAutoQR"])
            HVSave(image, YES);
        dispatch_async(dispatch_get_main_queue(), ^{ self.busy = NO; });
    });
}
- (void)hold:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) return;
    UIWindow *window = self.window;
    UIViewController *top = window.rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    if (!top || [top isKindOfClass:UIAlertController.class]) return;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithBounds:window.bounds];
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [window drawViewHierarchyInRect:window.bounds afterScreenUpdates:NO];
    }];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Save this screen offline?"
        message:@"Everything visible will remain in Honest Vinted, even after signing out."
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        dispatch_async(HVWorker(), ^{
            BOOL saved = HVSave(image, NO);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                UIAlertController *result = [UIAlertController alertControllerWithTitle:saved ? @"Saved offline" : @"Unable to save"
                    message:nil preferredStyle:UIAlertControllerStyleAlert];
                [result addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                [top presentViewController:result animated:YES completion:nil];
            });
        });
    }]];
    [top presentViewController:alert animated:YES completion:nil];
}
@end

void HVInstallOffline(UIWindow *window) {
    static char key;
    if (objc_getAssociatedObject(window, &key)) return;
    HVCollector *collector = [HVCollector new];
    collector.window = window;
    collector.seen = NSHashTable.weakObjectsHashTable;
    objc_setAssociatedObject(window, &key, collector, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc] initWithTarget:collector action:@selector(hold:)];
    hold.minimumPressDuration = 1;
    hold.numberOfTouchesRequired = 2;
    [window addGestureRecognizer:hold];
    __weak HVCollector *weakCollector = collector;
    [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *timer) {
        if (!weakCollector) [timer invalidate];
        else [weakCollector scan];
    }];
}
