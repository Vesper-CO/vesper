#import <Security/Security.h>
#import <stdatomic.h>
#import "VesperAccount.h"

// Vesper's Azure application (client) ID, the same public identifier desktop Vesper uses. Not a secret.
static NSString *const kClientID = @"c5249c24-698c-49e5-b047-eb7ae88913a4";
static NSString *const kScope = @"XboxLive.signin offline_access";
static NSString *const kTenant = @"https://login.microsoftonline.com/consumers/oauth2/v2.0";
static NSString *const kService = @"xyz.playvesper.account";
static NSString *const kAccount = @"microsoft";

static atomic_bool cancelled;

#pragma mark - HTTP (synchronous, only ever called off the main thread)

static NSDictionary *Send(NSMutableURLRequest *req, NSInteger *statusOut, NSString **errorOut) {
    req.timeoutInterval = 30;
    [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    __block NSData *body;
    __block NSURLResponse *resp;
    __block NSError *err;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        body = d; resp = r; err = e;
        dispatch_semaphore_signal(sem);
    }] resume];
    dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
    if (statusOut) *statusOut = [resp isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)resp).statusCode : 0;
    if (err) {
        if (errorOut) *errorOut = err.localizedDescription;
        return nil;
    }
    id json = body.length ? [NSJSONSerialization JSONObjectWithData:body options:0 error:nil] : nil;
    if (![json isKindOfClass:NSDictionary.class]) {
        if (errorOut) *errorOut = @"The server sent something that isn't JSON.";
        return nil;
    }
    return json;
}

static NSString *FormEscape(NSString *s) {
    NSMutableCharacterSet *ok = [NSCharacterSet.alphanumericCharacterSet mutableCopy];
    [ok addCharactersInString:@"-._~"];
    return [s stringByAddingPercentEncodingWithAllowedCharacters:ok];
}

static NSDictionary *PostForm(NSString *url, NSDictionary<NSString *, NSString *> *form, NSString **errorOut) {
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
    req.HTTPMethod = @"POST";
    NSMutableArray *parts = [NSMutableArray array];
    [form enumerateKeysAndObjectsUsingBlock:^(NSString *k, NSString *v, BOOL *stop) {
        [parts addObject:[NSString stringWithFormat:@"%@=%@", FormEscape(k), FormEscape(v)]];
    }];
    req.HTTPBody = [[parts componentsJoinedByString:@"&"] dataUsingEncoding:NSUTF8StringEncoding];
    [req setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];
    return Send(req, NULL, errorOut);
}

static NSDictionary *PostJSON(NSString *url, NSDictionary *json, NSString **errorOut) {
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
    req.HTTPMethod = @"POST";
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:json options:0 error:nil];
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    return Send(req, NULL, errorOut);
}

static NSString *Str(id v) {
    return [v isKindOfClass:NSString.class] && [v length] ? v : nil;
}

#pragma mark - Keychain

static NSDictionary *KeychainQuery(void) {
    return @{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
             (__bridge id)kSecAttrService: kService,
             (__bridge id)kSecAttrAccount: kAccount};
}

static NSDictionary *LoadStored(void) {
    NSMutableDictionary *q = [KeychainQuery() mutableCopy];
    q[(__bridge id)kSecReturnData] = @YES;
    q[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef data = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &data) != errSecSuccess || !data) return nil;
    NSData *d = (__bridge_transfer NSData *)data;
    id json = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
    return [json isKindOfClass:NSDictionary.class] ? json : nil;
}

static BOOL SaveStored(NSDictionary *stored) {
    NSData *d = [NSJSONSerialization dataWithJSONObject:stored options:0 error:nil];
    if (!d) return NO;
    SecItemDelete((__bridge CFDictionaryRef)KeychainQuery());
    NSMutableDictionary *add = [KeychainQuery() mutableCopy];
    add[(__bridge id)kSecValueData] = d;
    add[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
    return SecItemAdd((__bridge CFDictionaryRef)add, NULL) == errSecSuccess;
}

#pragma mark - Xbox / Minecraft chain (auth.rs xbox_chain)

static NSString *SkinOf(NSDictionary *profile) {
    NSArray *skins = [profile[@"skins"] isKindOfClass:NSArray.class] ? profile[@"skins"] : @[];
    NSDictionary *skin = nil;
    for (NSDictionary *s in skins) {
        if ([s isKindOfClass:NSDictionary.class] && [s[@"state"] isEqual:@"ACTIVE"]) { skin = s; break; }
    }
    if (!skin && skins.count && [skins[0] isKindOfClass:NSDictionary.class]) skin = skins[0];
    NSString *url = Str(skin[@"url"]) ?: @"";
    return [url hasPrefix:@"http://"] ? [@"https://" stringByAppendingString:[url substringFromIndex:7]] : url;
}

// {name, uuid, skin, mc_token, mc_expires} or nil with *errorOut set.
static NSDictionary *XboxChain(NSString *msAccess, NSString **errorOut) {
    NSString *err;
    NSDictionary *xbl = PostJSON(@"https://user.auth.xboxlive.com/user/authenticate", @{
        @"Properties": @{@"AuthMethod": @"RPS", @"SiteName": @"user.auth.xboxlive.com", @"RpsTicket": [@"d=" stringByAppendingString:msAccess]},
        @"RelyingParty": @"http://auth.xboxlive.com", @"TokenType": @"JWT"}, &err);
    NSString *xblToken = Str(xbl[@"Token"]);
    if (!xblToken) { *errorOut = err ?: @"Xbox Live sign-in failed."; return nil; }

    NSDictionary *xsts = PostJSON(@"https://xsts.auth.xboxlive.com/xsts/authorize", @{
        @"Properties": @{@"SandboxId": @"RETAIL", @"UserTokens": @[xblToken]},
        @"RelyingParty": @"rp://api.minecraftservices.com/", @"TokenType": @"JWT"}, &err);
    if ([xsts[@"XErr"] respondsToSelector:@selector(longLongValue)]) {
        long long x = [xsts[@"XErr"] longLongValue];
        *errorOut = x == 2148916233LL ? @"This Microsoft account has no Xbox profile. Sign in once at minecraft.net to create one."
                  : x == 2148916235LL ? @"Xbox Live is not available in your country or region."
                  : x == 2148916238LL ? @"This is a child account. An adult must add it to a Microsoft family before it can play."
                  : [NSString stringWithFormat:@"Xbox sign-in was refused (code %lld).", x];
        return nil;
    }
    NSString *xtoken = Str(xsts[@"Token"]);
    NSArray *xui = [xsts[@"DisplayClaims"] isKindOfClass:NSDictionary.class] ? xsts[@"DisplayClaims"][@"xui"] : nil;
    NSString *uhs = [xui isKindOfClass:NSArray.class] && xui.count && [xui[0] isKindOfClass:NSDictionary.class] ? Str(xui[0][@"uhs"]) : nil;
    if (!xtoken || !uhs) { *errorOut = err ?: @"Xbox sign-in failed (XSTS)."; return nil; }

    NSDictionary *mc = PostJSON(@"https://api.minecraftservices.com/authentication/login_with_xbox",
        @{@"identityToken": [NSString stringWithFormat:@"XBL3.0 x=%@;%@", uhs, xtoken]}, &err);
    NSString *token = Str(mc[@"access_token"]);
    if (!token) {
        *errorOut = [NSString stringWithFormat:@"Minecraft sign-in was refused: %@", Str(mc[@"errorMessage"]) ?: err ?: @"unknown error"];
        return nil;
    }
    long long expiresIn = [mc[@"expires_in"] respondsToSelector:@selector(longLongValue)] ? [mc[@"expires_in"] longLongValue] : 86400;
    long long expires = (long long)NSDate.date.timeIntervalSince1970 + MAX(0, expiresIn - 60);

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://api.minecraftservices.com/minecraft/profile"]];
    [req setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
    NSInteger status = 0;
    NSDictionary *prof = Send(req, &status, &err);
    if (status == 404) { *errorOut = @"This account does not own Minecraft: Java Edition."; return nil; }
    NSString *uuid = Str(prof[@"id"]);
    if (!uuid) { *errorOut = err ?: [NSString stringWithFormat:@"Couldn't read the Minecraft profile (%ld).", (long)status]; return nil; }
    return @{@"name": Str(prof[@"name"]) ?: @"Player", @"uuid": uuid, @"skin": SkinOf(prof),
             @"mc_token": token, @"mc_expires": @(expires)};
}

static NSDictionary *PublicInfo(NSDictionary *stored) {
    if (!Str(stored[@"refresh_token"])) return @{@"signedIn": @NO};
    return @{@"signedIn": @YES, @"name": stored[@"name"] ?: @"Player", @"uuid": stored[@"uuid"] ?: @"", @"skin": stored[@"skin"] ?: @""};
}

#pragma mark - API

NSDictionary *VesperAccountStatus(void) {
    return PublicInfo(LoadStored());
}

void VesperAccountLoginStart(VesperAccountReply reply) {
    atomic_store(&cancelled, false);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *err;
        NSDictionary *r = PostForm([kTenant stringByAppendingString:@"/devicecode"], @{@"client_id": kClientID, @"scope": kScope}, &err);
        if (!r) return reply(nil, err ?: @"Couldn't reach Microsoft.");
        if (Str(r[@"error"])) return reply(nil, [NSString stringWithFormat:@"Microsoft refused the request: %@ (%@)", r[@"error_description"] ?: @"", r[@"error"]]);
        reply(@{@"user_code": Str(r[@"user_code"]) ?: @"",
                @"verification_uri": Str(r[@"verification_uri"]) ?: @"https://www.microsoft.com/link",
                @"device_code": Str(r[@"device_code"]) ?: @"",
                @"interval": r[@"interval"] ?: @5,
                @"expires_in": r[@"expires_in"] ?: @900}, nil);
    });
}

void VesperAccountLoginCancel(void) {
    atomic_store(&cancelled, true);
}

void VesperAccountLoginFinish(NSString *deviceCode, NSInteger interval, NSInteger expiresIn, VesperAccountReply reply) {
    if (!deviceCode.length) return reply(nil, @"No sign-in code.");
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:MAX(60, expiresIn)];
        NSInteger every = MAX(3, interval);
        for (;;) {
            [NSThread sleepForTimeInterval:every];
            if (atomic_load(&cancelled)) return reply(nil, @"Sign-in cancelled");
            if (deadline.timeIntervalSinceNow < 0) return reply(nil, @"The sign-in code expired. Start again.");
            NSString *err;
            NSDictionary *r = PostForm([kTenant stringByAppendingString:@"/token"], @{
                @"grant_type": @"urn:ietf:params:oauth:grant-type:device_code",
                @"client_id": kClientID, @"device_code": deviceCode}, &err);
            if (!r) continue; // offline for a moment (e.g. while Safari was in front): try again
            NSString *e = Str(r[@"error"]);
            if ([e isEqualToString:@"authorization_pending"]) continue;
            if ([e isEqualToString:@"slow_down"]) { every += 5; continue; }
            if (e) return reply(nil, [NSString stringWithFormat:@"Sign-in failed: %@ (%@)", r[@"error_description"] ?: @"", e]);
            NSString *access = Str(r[@"access_token"]), *refresh = Str(r[@"refresh_token"]);
            if (!access || !refresh) return reply(nil, @"Microsoft returned no token.");
            NSDictionary *c = XboxChain(access, &err);
            if (!c) return reply(nil, err);
            NSMutableDictionary *stored = [c mutableCopy];
            stored[@"refresh_token"] = refresh;
            if (!SaveStored(stored)) return reply(nil, @"Couldn't save the account in the Keychain.");
            return reply(PublicInfo(stored), nil);
        }
    });
}

void VesperAccountSignOut(void) {
    SecItemDelete((__bridge CFDictionaryRef)KeychainQuery());
}

void VesperAccountSession(void (^done)(NSDictionary *, NSString *)) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableDictionary *stored = [LoadStored() mutableCopy];
        NSString *refresh = Str(stored[@"refresh_token"]);
        if (!refresh) return done(nil, @"Not signed in.");
        long long now = (long long)NSDate.date.timeIntervalSince1970;
        if (!Str(stored[@"mc_token"]) || [stored[@"mc_expires"] longLongValue] < now + 300) {
            NSString *err;
            NSDictionary *r = PostForm([kTenant stringByAppendingString:@"/token"], @{
                @"grant_type": @"refresh_token", @"client_id": kClientID, @"refresh_token": refresh, @"scope": kScope}, &err);
            if (!r) return done(nil, [NSString stringWithFormat:@"Couldn't reach Microsoft: %@", err ?: @"no connection"]);
            NSString *access = Str(r[@"access_token"]);
            if (!access) return done(nil, @"Your Microsoft sign-in has expired. Sign in again.");
            NSDictionary *c = XboxChain(access, &err);
            if (!c) return done(nil, err);
            [stored addEntriesFromDictionary:c];
            if (Str(r[@"refresh_token"])) stored[@"refresh_token"] = r[@"refresh_token"];
            SaveStored(stored);
        }
        done(@{@"name": stored[@"name"] ?: @"Player", @"uuid": stored[@"uuid"] ?: @"",
               @"access_token": stored[@"mc_token"], @"user_type": @"msa"}, nil);
    });
}
