// HVLabels.m
//
// "£7.70 incl." -> "£7.70 total" on the feed cards.
//
// The label comes from Vinted's translations, which the app caches and only
// re-downloads now and then, so changing the download alone isn't reliable.
// Instead the text is changed as it's put on screen: -[UILabel setText:] and
// -setAttributedText: are wrapped, and only text that is exactly a price followed
// by "incl." is touched (see +[HVRewriter inclRangeInPriceText:]), and only when
// that price is a total the rewriter wrote into a card. Any other "£5.95 incl."
// (rewriting off, postage unknown, a page that isn't rewritten) is still item +
// buyer protection only, so it keeps saying "incl.".

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "HVRewriter.h"
#import "HVDiagnostics.h"

static BOOL HVRelabelOn(void) {
    NSUserDefaults *u = [NSUserDefaults standardUserDefaults];
    return ![u boolForKey:@"HonestVintedKeepInclLabel"] && ![u boolForKey:@"HonestVintedDisabled"];
}

static NSString *HVRelabelString(NSString *s) {
    if (![s isKindOfClass:[NSString class]] || !HVRelabelOn()) return s;
    NSRange r = [[HVRewriter shared] totalLabelRangeInPriceText:s];
    if (r.location == NSNotFound) return s;
    HVDiagIncrement(@"inclLabelsShownAsTotal");
    return [s stringByReplacingCharactersInRange:r withString:@"total"];
}

static NSAttributedString *HVRelabelAttributed(NSAttributedString *a) {
    if (![a isKindOfClass:[NSAttributedString class]] || !HVRelabelOn()) return a;
    NSRange r = [[HVRewriter shared] totalLabelRangeInPriceText:a.string];
    if (r.location == NSNotFound) return a;
    HVDiagIncrement(@"inclLabelsShownAsTotal");
    NSMutableAttributedString *m = [a mutableCopy];
    [m replaceCharactersInRange:r withString:@"total"];   // keeps the attributes of that range
    return m;
}

void HVInstallLabelFix(void) {
    Class cls = [UILabel class];

    SEL setText = @selector(setText:);
    Method m1 = class_getInstanceMethod(cls, setText);
    if (m1) {
        IMP orig = method_getImplementation(m1);
        method_setImplementation(m1, imp_implementationWithBlock(^(UILabel *label, NSString *text) {
            ((void (*)(id, SEL, NSString *))orig)(label, setText, HVRelabelString(text));
        }));
    }

    SEL setAttr = @selector(setAttributedText:);
    Method m2 = class_getInstanceMethod(cls, setAttr);
    if (m2) {
        IMP orig = method_getImplementation(m2);
        method_setImplementation(m2, imp_implementationWithBlock(^(UILabel *label, NSAttributedString *text) {
            ((void (*)(id, SEL, NSAttributedString *))orig)(label, setAttr, HVRelabelAttributed(text));
        }));
    }
}
