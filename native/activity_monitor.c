#ifdef __APPLE__
#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>

// Register as a UI element to give the VM a name without adding a Dock icon.
// As in py-setproctitle, resolve the private Launch Services symbols at runtime.
// https://github.com/dvarrazzo/py-setproctitle/blob/version-1.3.7/src/darwin_set_process_name.c
static void register_name(void *services, CFStringRef name)
{
    void (*connect)(uint64_t, void *) = dlsym(services, "_LSSetApplicationLaunchServicesServerConnectionStatus");
    CFDictionaryRef (*check_in)(int, CFDictionaryRef) = dlsym(services, "_LSApplicationCheckIn");
    CFTypeRef (*current_asn)(void) = dlsym(services, "_LSGetCurrentApplicationASN");
    OSStatus (*set_item)(int, CFTypeRef, CFStringRef, CFTypeRef, CFDictionaryRef *) =
        dlsym(services, "_LSSetApplicationInformationItem");
    const CFStringRef *key = dlsym(services, "_kLSDisplayNameKey");
    if (!connect || !check_in || !current_asn || !set_item || !key || !*key) return;

    CFBundleRef bundle = CFBundleGetMainBundle();
    CFDictionaryRef info = bundle ? CFBundleGetInfoDictionary(bundle) : NULL;
    if (!info) return;
    CFMutableDictionaryRef options = CFDictionaryCreateMutableCopy(NULL, 0, info);
    if (!options) return;
    CFDictionarySetValue(options, CFSTR("LSUIElement"), kCFBooleanTrue);

    const int default_session = -2;
    connect(0, NULL);
    check_in(default_session, options);
    CFRelease(options);

    CFTypeRef asn = current_asn();
    if (asn) set_item(default_session, asn, *key, name, NULL);
}

// Called once by the VM at boot. Failure to set a name must not block boot.
void unspin_set_display_name(const char *title)
{
    void *services = dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices",
                            RTLD_LAZY | RTLD_LOCAL);
    if (!services) return;
    CFStringRef name = CFStringCreateWithCString(NULL, title, kCFStringEncodingUTF8);
    if (name) {
        register_name(services, name);
        CFRelease(name);
    }
    dlclose(services);
}
#endif
