// HVDiagnostics.h — counters, recent-request log and an on-screen badge whose
// "Copy report" button puts a plain-text report on the clipboard.
// The report contains hosts, paths (query values stripped), counts and one sample
// listing. It never contains request headers, cookies or tokens.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

void HVDiagIncrement(NSString *key);
/// Counts per-key sub-values, e.g. HVDiagCount(@"fallbackHTTP", @"404").
void HVDiagCount(NSString *key, NSString *value);
/// Records every request URL the protocol is asked about.
void HVDiagSawRequest(NSURLRequest *request, BOOL accepted, NSString *_Nullable reason);
/// One line per handled response, newest kept.
void HVDiagLogHandled(NSString *line);
/// Keeps only the first value for `key`.
void HVDiagSetSample(NSString *key, NSString *value);
/// Path plus query *names* only (values dropped).
NSString *HVDiagSafePath(NSURL *url);

/// Appends a line to a small log kept across launches (debug build only).
void HVDiagPersistLine(NSString *line);

NSString *HVDiagReport(NSDictionary *_Nullable rewriterStats);
/// Shows / hides the on-screen badge and remembers the choice.
void HVDiagSetBadgeVisible(BOOL visible);
BOOL HVDiagBadgeVisible(void);
/// The full plain-text report (same as long-pressing the badge).
NSString *HVDiagCurrentReport(void);
void HVDiagInstallOverlay(NSDictionary *_Nullable (^statsProvider)(void));

NS_ASSUME_NONNULL_END
