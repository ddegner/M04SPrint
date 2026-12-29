#ifndef M04S_PRINT_QUEUE_H
#define M04S_PRINT_QUEUE_H

#include <cups/cups.h>
#include <string.h>

typedef enum { QueueUnknown, QueueIdle, QueueActive } M04SQueueState;

// Use the same local device URI for starting and quitting, including renamed queues.
// A failed lookup is not evidence that it is safe to exit.
static inline M04SQueueState printQueueState(const char *address) {
    cupsSetServer("/private/var/run/cupsd");
    cups_job_t *jobs = NULL;
    int count = cupsGetJobs(&jobs, NULL, 1, CUPS_WHICHJOBS_ACTIVE);
    if (count < 0 || (count == 0 && cupsLastError() >= IPP_STATUS_REDIRECTION_OTHER_SITE))
        return QueueUnknown;

    M04SQueueState state = QueueIdle;
    for (int i = 0; i < count && state != QueueActive; i++) {
        cups_dest_t *dest = cupsGetNamedDest(CUPS_HTTP_DEFAULT, jobs[i].dest, NULL);
        if (!dest) {
            state = QueueUnknown;
            continue;
        }
        const char *uri = cupsGetOption("device-uri", dest->num_options, dest->options);
        if (!uri) state = QueueUnknown;
        else if (strcmp(uri, address) == 0) state = QueueActive;
        cupsFreeDests(1, dest);
    }
    if (count > 0) cupsFreeJobs(count, jobs);
    return state;
}
#endif
