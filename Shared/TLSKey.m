#import "TLSKey.h"

void MagicWandAddTLSKey(sec_protocol_options_t options, NSData *key) {
    static const char identity[] = "magicwand-local-v1";
    dispatch_data_t identityData = dispatch_data_create(identity, sizeof(identity) - 1, NULL, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    dispatch_data_t keyData = dispatch_data_create(key.bytes, key.length, NULL, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    sec_protocol_options_add_pre_shared_key(options, keyData, identityData);
}
