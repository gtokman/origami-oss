#import <Foundation/Foundation.h>

@class DEModelController;
@class DEPatchContainer;

NS_ASSUME_NONNULL_BEGIN

typedef void (^DEDesignChatResult)(NSString *_Nullable reply, NSError *_Nullable error);
typedef void (^DEDesignChatToolResult)(NSDictionary<NSString *, id> *result);
typedef void (^DEDesignChatTool)(NSString *name, NSDictionary<NSString *, id> *arguments, DEDesignChatToolResult reply);
typedef void (^DEDesignChatTransportReply)(NSData *_Nullable data, NSError *_Nullable error);
typedef void (^DEDesignChatTransport)(NSDictionary<NSString *, id> *request, DEDesignChatTransportReply reply);

FOUNDATION_EXPORT NSDictionary<NSString *, id> *DEDesignChatEditArguments(NSDictionary<NSString *, id> *arguments);
FOUNDATION_EXPORT DEDesignChatTool DEDesignChatDocumentTools(DEModelController *modelController,
                                                             DEPatchContainer *_Nullable (^requestContainer)(void));
FOUNDATION_EXPORT NSString *const DEDesignChatCredentialIdentifier;

@interface DEDesignChat : NSObject

- (instancetype)initWithTransport:(DEDesignChatTransport)transport tool:(DEDesignChatTool)tool;
+ (DEDesignChatTransport)gatewayTransportWithAPIKeyProvider:(NSString *_Nullable (^)(void))apiKeyProvider;
- (void)send:(NSString *)message completion:(DEDesignChatResult)completion;
- (void)cancel;

@end

NS_ASSUME_NONNULL_END
