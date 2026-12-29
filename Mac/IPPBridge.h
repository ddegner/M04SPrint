#ifndef M04S_IPP_BRIDGE_H
#define M04S_IPP_BRIDGE_H

#include <stdbool.h>
#include <stdint.h>

typedef struct M04SIPPServer M04SIPPServer;

// Floor of 65,535 raster rows at 300 dots per inch.
#define M04SIPP_MAX_LENGTH_MM 5548

enum {
    M04SIPP_OK,
    M04SIPP_OFFLINE,
    M04SIPP_NO_PAPER,
    M04SIPP_COVER_OPEN,
    M04SIPP_INVALID,
    M04SIPP_UNCERTAIN
};

typedef int (*M04SIPPBegin)(void *context, int jobID, int rollMM, int lengthHundredthsMM, int quality,
                           const void *jobOptions, char *message, int capacity);
typedef int (*M04SIPPPage)(void *context, void *printJob, int jobID, const uint8_t *gray,
                          int width, int height, char *message, int capacity);
typedef void (*M04SIPPEnd)(void *context, int jobID);

typedef struct {
    const char *path;
    const void *jobOptions;
    int rollMM;
    int lengthHundredthsMM;
    int quality;
    int copies;
    unsigned firstPage;
    unsigned lastPage;
} M04SIPPPDFInfo;

typedef int (*M04SIPPPDF)(void *context, void *printJob, const M04SIPPPDFInfo *info,
                         char *message, int capacity);

M04SIPPServer *M04SIPPCreate(const char *spool, const char *log, int port, int rollMM,
                           void *context, M04SIPPBegin begin, M04SIPPPage page, M04SIPPEnd end, M04SIPPPDF pdf);
void M04SIPPRun(M04SIPPServer *server);
void M04SIPPStop(M04SIPPServer *server);
bool M04SIPPIsIdle(M04SIPPServer *server);
bool M04SMacQueueIsIdle(const char *address);
bool M04SIPPSetRoll(M04SIPPServer *server, int rollMM);
const char *M04SIPPJobOption(const void *jobOptions, const char *name);
bool M04SIPPJobCanceled(void *printJob);
void M04SIPPSetPageCount(void *printJob, int pages);
void M04SIPPPageCompleted(void *printJob, bool completedCopy);

#endif
