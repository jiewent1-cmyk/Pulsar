#ifndef PULSAR_C_H
#define PULSAR_C_H

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <stdbool.h>
#include <stdint.h>

typedef struct {
    uint8_t major, minor, build, reserved;
    uint16_t release;
} SMCVersion_t;

typedef struct {
    uint16_t version, length;
    uint32_t cpuPLimit, gpuPLimit, memPLimit;
} SMCPLimitData_t;

typedef struct {
    uint32_t dataSize, dataType;
    uint8_t dataAttributes;
} SMCKeyInfoData_t;

typedef struct {
    uint32_t key;
    SMCVersion_t vers;
    SMCPLimitData_t pLimitData;
    SMCKeyInfoData_t keyInfo;
    uint8_t result, status, data8;
    uint32_t data32;
    uint8_t bytes[32];
} SMCKeyData_t;

io_connect_t PulsarSMCOpen(void);
bool PulsarSMCKeyAtIndex(io_connect_t connection, uint32_t index, uint32_t *key);
bool PulsarSMCKeyInfo(io_connect_t connection, uint32_t key, SMCKeyInfoData_t *info);
bool PulsarSMCRead(io_connect_t connection, uint32_t key, SMCKeyInfoData_t info, double *value);

typedef struct PulsarHID PulsarHID;
PulsarHID *PulsarHIDOpen(void);
void PulsarHIDClose(PulsarHID *hid);
CFIndex PulsarHIDCount(const PulsarHID *hid);
CFStringRef PulsarHIDCopyName(const PulsarHID *hid, CFIndex index) CF_RETURNS_RETAINED;
bool PulsarHIDRead(const PulsarHID *hid, CFIndex index, double *value);

#endif
