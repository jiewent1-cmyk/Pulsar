#include "PulsarC.h"

#include <dlfcn.h>
#include <libkern/OSByteOrder.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>

_Static_assert(sizeof(SMCKeyData_t) == 80, "Unexpected SMC request size");
_Static_assert(offsetof(SMCKeyData_t, keyInfo) == 28, "Unexpected SMC key info offset");
_Static_assert(offsetof(SMCKeyData_t, data32) == 44, "Unexpected SMC index offset");
_Static_assert(offsetof(SMCKeyData_t, bytes) == 48, "Unexpected SMC data offset");

enum {
    kSMCHandleYPCEvent = 2,
    kSMCReadBytes = 5,
    kSMCReadIndex = 8,
    kSMCReadKeyInfo = 9,
    kIOHIDEventTypeTemperature = 15
};

io_connect_t PulsarSMCOpen(void) {
    CFMutableDictionaryRef matching = IOServiceMatching("AppleSMC");
    if (!matching) return IO_OBJECT_NULL;
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, matching);
    if (!service) return IO_OBJECT_NULL;

    io_connect_t connection = IO_OBJECT_NULL;
    kern_return_t result = IOServiceOpen(service, mach_task_self(), 0, &connection);
    IOObjectRelease(service);
    return result == KERN_SUCCESS ? connection : IO_OBJECT_NULL;
}

static bool smcCall(io_connect_t connection, const SMCKeyData_t *input, SMCKeyData_t *output) {
    size_t size = sizeof(*output);
    kern_return_t result = IOConnectCallStructMethod(connection, kSMCHandleYPCEvent,
                                                     input, sizeof(*input), output, &size);
    return result == KERN_SUCCESS && size == sizeof(*output) && output->result == 0;
}

bool PulsarSMCKeyAtIndex(io_connect_t connection, uint32_t index, uint32_t *key) {
    if (!key) return false;
    SMCKeyData_t input = { .data8 = kSMCReadIndex, .data32 = index };
    SMCKeyData_t output = {0};
    if (!smcCall(connection, &input, &output)) return false;
    *key = output.key;
    return true;
}

bool PulsarSMCKeyInfo(io_connect_t connection, uint32_t key, SMCKeyInfoData_t *info) {
    if (!info) return false;
    SMCKeyData_t input = { .key = key, .data8 = kSMCReadKeyInfo };
    SMCKeyData_t output = {0};
    if (!smcCall(connection, &input, &output)) return false;
    *info = output.keyInfo;
    return true;
}

bool PulsarSMCRead(io_connect_t connection, uint32_t key, SMCKeyInfoData_t info, double *value) {
    if (!value) return false;
    unsigned expectedSize;
    switch (info.dataType) {
        case 'ui8 ': case 'si8 ': expectedSize = 1; break;
        case 'ui16': case 'si16': case 'sp78': case 'fpe2': expectedSize = 2; break;
        case 'ui32': case 'flt ': expectedSize = 4; break;
        case 'ioft': expectedSize = 8; break;
        default: return false;
    }
    if (info.dataSize != expectedSize) return false;

    SMCKeyData_t input = { .key = key, .keyInfo.dataSize = info.dataSize, .data8 = kSMCReadBytes };
    SMCKeyData_t output = {0};
    if (!smcCall(connection, &input, &output)) return false;

    const uint8_t *bytes = output.bytes;
    uint16_t word = ((uint16_t)bytes[0] << 8) | bytes[1];
    switch (info.dataType) {
        case 'ui8 ': *value = bytes[0]; break;
        case 'si8 ': *value = (int8_t)bytes[0]; break;
        case 'ui16': *value = word; break;
        case 'si16': *value = (int16_t)word; break;
        case 'ui32': *value = ((uint32_t)word << 16) | ((uint32_t)bytes[2] << 8) | bytes[3]; break;
        case 'sp78': *value = (int16_t)word / 256.0; break;
        case 'fpe2': *value = word / 4.0; break;
        case 'flt ': {
            uint32_t bits;
            float number;
            memcpy(&bits, bytes, sizeof(bits));
            bits = OSSwapLittleToHostInt32(bits);
            memcpy(&number, &bits, sizeof(number));
            *value = number;
            break;
        }
        case 'ioft': {
            uint64_t bits;
            memcpy(&bits, bytes, sizeof(bits));
            *value = (int64_t)OSSwapLittleToHostInt64(bits) / 65536.0;
            break;
        }
        default: return false;
    }
    return true;
}

struct PulsarHID {
    CFTypeRef client;
    CFArrayRef services;
    void *framework;
    CFTypeRef (*copyProperty)(CFTypeRef, CFStringRef);
    CFTypeRef (*copyEvent)(CFTypeRef, int64_t, int32_t, int64_t);
    double (*eventFloat)(CFTypeRef, int32_t);
};

PulsarHID *PulsarHIDOpen(void) {
    PulsarHID *hid = calloc(1, sizeof(*hid));
    if (!hid) return NULL;
    hid->framework = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY | RTLD_LOCAL);
    if (!hid->framework) goto failure;

    CFTypeRef (*create)(CFAllocatorRef) = dlsym(hid->framework, "IOHIDEventSystemClientCreate");
    void (*setMatching)(CFTypeRef, CFDictionaryRef) = dlsym(hid->framework, "IOHIDEventSystemClientSetMatching");
    CFArrayRef (*copyServices)(CFTypeRef) = dlsym(hid->framework, "IOHIDEventSystemClientCopyServices");
    hid->copyProperty = dlsym(hid->framework, "IOHIDServiceClientCopyProperty");
    hid->copyEvent = dlsym(hid->framework, "IOHIDServiceClientCopyEvent");
    hid->eventFloat = dlsym(hid->framework, "IOHIDEventGetFloatValue");
    if (!create || !setMatching || !copyServices || !hid->copyProperty ||
        !hid->copyEvent || !hid->eventFloat) goto failure;

    hid->client = create(kCFAllocatorDefault);
    if (!hid->client) goto failure;
    const void *keys[] = { CFSTR("PrimaryUsagePage"), CFSTR("PrimaryUsage") };
    int page = 0xff00, usage = 5;
    CFNumberRef pageNumber = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &page);
    CFNumberRef usageNumber = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &usage);
    CFDictionaryRef matching = NULL;
    if (pageNumber && usageNumber) {
        const void *values[] = { pageNumber, usageNumber };
        matching = CFDictionaryCreate(kCFAllocatorDefault, keys, values, 2,
                                      &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    }
    if (pageNumber) CFRelease(pageNumber);
    if (usageNumber) CFRelease(usageNumber);
    if (!matching) goto failure;

    setMatching(hid->client, matching);
    CFRelease(matching);
    hid->services = copyServices(hid->client);
    if (!hid->services) goto failure;
    return hid;

failure:
    PulsarHIDClose(hid);
    return NULL;
}

void PulsarHIDClose(PulsarHID *hid) {
    if (!hid) return;
    if (hid->services) CFRelease(hid->services);
    if (hid->client) CFRelease(hid->client);
    if (hid->framework) dlclose(hid->framework);
    free(hid);
}

CFIndex PulsarHIDCount(const PulsarHID *hid) {
    return hid ? CFArrayGetCount(hid->services) : 0;
}

CFStringRef PulsarHIDCopyName(const PulsarHID *hid, CFIndex index) {
    if (index < 0 || index >= PulsarHIDCount(hid)) return NULL;
    CFTypeRef service = CFArrayGetValueAtIndex(hid->services, index);
    if (!service) return NULL;
    CFTypeRef name = hid->copyProperty(service, CFSTR("Product"));
    if (!name) return NULL;
    if (CFGetTypeID(name) == CFStringGetTypeID()) return name;
    CFRelease(name);
    return NULL;
}

bool PulsarHIDRead(const PulsarHID *hid, CFIndex index, double *value) {
    if (!value || index < 0 || index >= PulsarHIDCount(hid)) return false;
    CFTypeRef service = CFArrayGetValueAtIndex(hid->services, index);
    if (!service) return false;
    CFTypeRef event = hid->copyEvent(service, kIOHIDEventTypeTemperature, 0, 0);
    if (!event) return false;
    *value = hid->eventFloat(event, kIOHIDEventTypeTemperature << 16);
    CFRelease(event);
    return true;
}
