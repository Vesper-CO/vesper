#import <Foundation/Foundation.h>

// Microsoft sign-in for Java Edition, the same flow as desktop Vesper (src-tauri/src/auth.rs):
// a device code from Microsoft (the player enters it at microsoft.com/link), then Xbox Live,
// XSTS and Minecraft services. Only the refresh token and the current Minecraft token are kept,
// in the Keychain (this device only). Horizon gets the session as a one-time file at Play.

typedef void (^VesperAccountReply)(id _Nullable result, NSString *_Nullable error);

NS_ASSUME_NONNULL_BEGIN

// {signedIn, name, uuid, skin}; never contains a token.
NSDictionary *VesperAccountStatus(void);

// {user_code, verification_uri, device_code, interval, expires_in}
void VesperAccountLoginStart(VesperAccountReply reply);

// Polls Microsoft until the player finished signing in, then fetches the Minecraft profile.
// Replies {signedIn, name, uuid, skin}, or an error (also "Sign-in cancelled").
void VesperAccountLoginFinish(NSString *deviceCode, NSInteger interval, NSInteger expiresIn, VesperAccountReply reply);

void VesperAccountLoginCancel(void);
void VesperAccountSignOut(void);

// A fresh session for Horizon: {name, uuid, access_token, user_type: "msa"}, refreshing the
// Minecraft token when it is about to expire. Calls back on a background queue.
void VesperAccountSession(void (^done)(NSDictionary *_Nullable session, NSString *_Nullable error));

NS_ASSUME_NONNULL_END
