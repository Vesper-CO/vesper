// Receive Java Edition's prepared resources from desktop Vesper ("Send to iPhone") over Wi-Fi.
// Desktop: src-tauri/src/phone.rs, which documents the protocol.
#import <Foundation/Foundation.h>

// Finds computers sharing on this network (Bonjour _vesper-share._tcp). `found` runs on the main
// queue with every computer seen so far: [{name, host, port}].
void VesperShareBrowse(void (^found)(NSArray<NSDictionary *> *computers));
void VesperShareStopBrowse(void);

// Checks the code, downloads every file into Horizon/resources.incoming, checks the stream's
// SHA-256 and only then replaces Horizon/resources. `done` gets {files, bytes} or an error.
void VesperShareReceive(NSString *host, NSInteger port, NSString *code,
                        void (^progress)(int64_t got, int64_t total),
                        void (^done)(NSDictionary *result, NSString *error));
void VesperShareCancel(void);
