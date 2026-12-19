#import <Foundation/Foundation.h>

BOOL HVPageRequest(NSURLRequest *request);
BOOL HVPageOfflineError(NSError *error);
void HVStorePage(NSURLRequest *request, NSHTTPURLResponse *response, NSData *body);
NSCachedURLResponse *HVReadPage(NSURLRequest *request);
void HVClearPages(void);
