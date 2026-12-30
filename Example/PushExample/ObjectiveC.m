// The same SDK from Objective-C, as an app written in it, or the native side of a bridge, calls it.
// The Swift app does not run this: it is here so that the build proves the calls exist.
@import Pushroute;
@import UserNotifications;

void PushExampleFromObjectiveC(NSURL *baseURL);

void PushExampleFromObjectiveC(NSURL *baseURL) {
    [PRPush initializeWithAppId:@"demo" appKey:@"pk_replace_me" baseURL:baseURL options:@{@"opensLinks": @YES}];
    [PRPush addTags:@{@"plan": @"pro", @"level": @3, @"beta": @YES, @"topics": @[@"a", @"b"]}];
    [PRPush joinGroup:@"offers"];
    [PRPush setLoginProofProvider:^(NSString *userId, void (^reply)(NSString *proof)) { reply(nil); }];
    [PRPush onClick:^(NSDictionary<NSString *, id> *event) {
        NSLog(@"opened %@, button %@", event[@"messageId"], event[@"buttonId"]);
    }];
    [PRPush onChangeRefused:^(NSDictionary<NSString *, id> *refusal) {
        NSLog(@"refused %@ with %@", refusal[@"change"][@"type"], refusal[@"status"]);
    }];
    [PRPush requestPermissionProvisional:NO completion:^(BOOL granted) {
        NSLog(@"allowed: %d, state: %@", granted, PRPush.state);
    }];
    [PRPush eraseDataWithCompletion:^(NSError *error) {
        if (error) { NSLog(@"%@ %ld: %@", error.domain, (long)error.code, error.localizedDescription); }
    }];
}
