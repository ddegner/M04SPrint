#include "IPPBridge.h"
#include "../LaunchOnPrint/PrintQueue.h"

#include <pappl/pappl.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct M04SIPPServer {
    pappl_system_t *system;
    pappl_printer_t *printer;
    void *context;
    M04SIPPBegin begin;
    M04SIPPPage page;
    M04SIPPEnd end;
    M04SIPPPDF pdf;
    int rollMM;
};

typedef struct {
    uint8_t *gray;
    unsigned width;
    unsigned height;
    unsigned nextRow;
} RasterJob;

#define NAMED_MEDIA(width, length) "custom_m04s-" #width "x" #length "_" #width "x" #length "mm"
#define STRINGIFY_INNER(value) #value
#define STRINGIFY(value) STRINGIFY_INNER(value)
#define ROLL_MEDIA(width) { NAMED_MEDIA(width, 50), NAMED_MEDIA(width, 100), NAMED_MEDIA(width, 150), \
                            "roll_min_" #width "x10mm", "roll_max_" #width "x" STRINGIFY(M04SIPP_MAX_LENGTH_MM) "mm" }
static const struct {
    int width;
    const char *media[5];
} rolls[] = {
    { 53, ROLL_MEDIA(53) }, { 80, ROLL_MEDIA(80) }, { 110, ROLL_MEDIA(110) }
};

static const struct {
    const char *name;
    int count;
    const char *values[4];
} thermalOptions[] = {
    { "m04s-rendering", 3, { "app", "text", "photo" } },
    { "m04s-dithering", 4, { "app", "floyd-steinberg", "atkinson", "blue-noise" } },
    { "m04s-photo-tone", 4, { "app", "standard", "lifted", "calibrated-110" } },
    { "m04s-auto-contrast", 3, { "app", "off", "on" } },
    { "m04s-local-contrast", 3, { "app", "off", "on" } },
    { "m04s-darkness", 3, { "app", "light", "normal" } },
    { "m04s-trim-blank-paper", 3, { "app", "off", "on" } },
    { "m04s-tear-off-feed", 4, { "app", "short", "normal", "extra" } },
    { "m04s-roll-length", 2, { "auto", "paper-size" } },
    { "m04s-photo-orientation", 3, { "as-sent", "horizontal", "vertical" } }
};

static void setMedia(pappl_media_col_t *media, int rollMM)
{
    memset(media, 0, sizeof(*media));
    media->size_width = rollMM * 100;
    media->size_length = 10000;
    media->left_margin = media->right_margin = 300;
    snprintf(media->size_name, sizeof(media->size_name), "custom_m04s-%dx100_%dx100mm", rollMM, rollMM);
    snprintf(media->source, sizeof(media->source), "main-roll");
    snprintf(media->type, sizeof(media->type), "continuous");
    media->tracking = PAPPL_MEDIA_TRACKING_CONTINUOUS;
}

static bool setRollMedia(pappl_pr_driver_data_t *data, int rollMM)
{
    for (size_t i = 0; i < sizeof(rolls) / sizeof(rolls[0]); i++) {
        if (rolls[i].width != rollMM)
            continue;
        data->num_media = (int)(sizeof(rolls[i].media) / sizeof(rolls[i].media[0]));
        memcpy(data->media, rolls[i].media, sizeof(rolls[i].media));
        setMedia(&data->media_default, rollMM);
        data->media_ready[0] = data->media_default;
        return true;
    }
    return false;
}

static M04SIPPServer *serverForJob(pappl_job_t *job)
{
    pappl_pr_driver_data_t data;
    papplPrinterGetDriverData(papplJobGetPrinter(job), &data);
    return data.extension;
}

static bool reportResult(pappl_job_t *job, int result, const char *message)
{
    pappl_preason_t reason = PAPPL_PREASON_NONE;
    const pappl_preason_t relevant = PAPPL_PREASON_MEDIA_EMPTY | PAPPL_PREASON_COVER_OPEN | PAPPL_PREASON_OFFLINE;
    switch (result) {
        case M04SIPP_NO_PAPER: reason = PAPPL_PREASON_MEDIA_EMPTY; break;
        case M04SIPP_COVER_OPEN: reason = PAPPL_PREASON_COVER_OPEN; break;
        case M04SIPP_OFFLINE: reason = PAPPL_PREASON_OFFLINE; break;
        default: break;
    }
    papplPrinterSetReasons(papplJobGetPrinter(job), reason, relevant & ~reason);
    if (result != M04SIPP_OK) {
        papplJobSetMessage(job, "%s", message[0] ? message : "The print job could not be sent.");
        if (result == M04SIPP_INVALID)
            papplJobSetReasons(job, PAPPL_JREASON_DOCUMENT_UNPRINTABLE_ERROR, PAPPL_JREASON_NONE);
    }
    return result == M04SIPP_OK;
}

static bool validMedia(const pappl_media_col_t *media)
{
    return (media->size_width == 5300 || media->size_width == 8000 || media->size_width == 11000) &&
           media->size_length >= 1000 && media->size_length <= M04SIPP_MAX_LENGTH_MM * 100;
}

static bool startJob(pappl_job_t *job, pappl_pr_options_t *options, pappl_device_t *device)
{
    (void)device;
    M04SIPPServer *server = serverForJob(job);
    RasterJob *raster = calloc(1, sizeof(*raster));
    if (!raster)
        return reportResult(job, M04SIPP_INVALID, "There was not enough memory for the print job.");

    if (!validMedia(&options->media)) {
        free(raster);
        return reportResult(job, M04SIPP_INVALID, "Choose a paper size for the loaded roll.");
    }

    char message[512] = "";
    int result = server->begin(server->context, papplJobGetID(job), options->media.size_width / 100,
                               options->media.size_length, options->print_quality, options, message, sizeof(message));
    if (!reportResult(job, result, message)) {
        free(raster);
        return false;
    }
    papplJobSetData(job, raster);
    return true;
}

static bool startPage(pappl_job_t *job, pappl_pr_options_t *options, pappl_device_t *device, unsigned page)
{
    (void)device;
    (void)page;
    RasterJob *raster = papplJobGetData(job);
    const unsigned width = options->header.cupsWidth;
    const unsigned height = options->header.cupsHeight;
    const unsigned bits = options->header.cupsBitsPerPixel;
    if (!raster || width < 1 || width > 1600 || height < 1 || height > UINT16_MAX ||
        (bits != 1 && bits != 8) || options->header.cupsBytesPerLine != (width * bits + 7) / 8) {
        return reportResult(job, M04SIPP_INVALID, "The page dimensions or raster format are unsupported.");
    }

    raster->gray = malloc((size_t)width * height);
    if (!raster->gray)
        return reportResult(job, M04SIPP_INVALID, "There was not enough memory to render this page.");
    raster->width = width;
    raster->height = height;
    raster->nextRow = 0;
    return true;
}

static bool writeLine(pappl_job_t *job, pappl_pr_options_t *options, pappl_device_t *device,
                      unsigned row, const unsigned char *line)
{
    (void)device;
    RasterJob *raster = papplJobGetData(job);
    if (!raster || !raster->gray || row != raster->nextRow || row >= raster->height)
        return false;

    uint8_t *output = raster->gray + (size_t)row * raster->width;
    const bool blackIsHigh = options->header.cupsColorSpace == CUPS_CSPACE_K;
    if (options->header.cupsBitsPerPixel == 1) {
        for (unsigned column = 0; column < raster->width; column++) {
            bool bit = (line[column / 8] & (0x80u >> (column % 8))) != 0;
            output[column] = bit == blackIsHigh ? 0 : 255;
        }
    } else if (blackIsHigh) {
        for (unsigned column = 0; column < raster->width; column++)
            output[column] = 255 - line[column];
    } else {
        memcpy(output, line, raster->width);
    }
    raster->nextRow++;
    return true;
}

static bool endPage(pappl_job_t *job, pappl_pr_options_t *options, pappl_device_t *device, unsigned page)
{
    (void)options;
    (void)device;
    (void)page;
    RasterJob *raster = papplJobGetData(job);
    if (papplJobIsCanceled(job))
        return false;
    if (!raster || !raster->gray || raster->nextRow != raster->height)
        return reportResult(job, M04SIPP_INVALID, "The print service did not receive a complete page.");

    M04SIPPServer *server = serverForJob(job);
    char message[512] = "";
    int result = server->page(server->context, job, papplJobGetID(job), raster->gray,
                              (int)raster->width, (int)raster->height, message, sizeof(message));
    free(raster->gray);
    raster->gray = NULL;
    return reportResult(job, result, message);
}

static bool endJob(pappl_job_t *job, pappl_pr_options_t *options, pappl_device_t *device)
{
    (void)options;
    (void)device;
    RasterJob *raster = papplJobGetData(job);
    if (raster) {
        M04SIPPServer *server = serverForJob(job);
        server->end(server->context, papplJobGetID(job));
        free(raster->gray);
        free(raster);
        papplJobSetData(job, NULL);
    }
    return true;
}

static bool printPDF(pappl_job_t *job, pappl_device_t *device, void *context)
{
    (void)device;
    M04SIPPServer *server = context;
    pappl_pr_options_t *options = papplJobCreatePrintOptions(job, 0, false);
    if (!options)
        return reportResult(job, M04SIPP_INVALID, "The print options could not be read.");

    char message[512] = "";
    int result = M04SIPP_INVALID;
    if (validMedia(&options->media)) {
        const M04SIPPPDFInfo info = {
            .path = papplJobGetFilename(job),
            .jobOptions = options,
            .rollMM = options->media.size_width / 100,
            .lengthHundredthsMM = options->media.size_length,
            .quality = options->print_quality,
            .copies = options->copies,
            .firstPage = options->first_page,
            .lastPage = options->last_page
        };
        result = server->pdf(server->context, job, &info, message, sizeof(message));
    } else {
        snprintf(message, sizeof(message), "Choose a paper size for the loaded roll.");
    }
    papplJobDeletePrintOptions(options);
    return !papplJobIsCanceled(job) && reportResult(job, result, message);
}

static void addJobCapabilities(ipp_t *attributes)
{
    // The companion CUPS queue uses this extension to forward the full job ticket.
    char cupsVersion[32];
    snprintf(cupsVersion, sizeof(cupsVersion), "%d.%d.%d",
             CUPS_VERSION_MAJOR, CUPS_VERSION_MINOR, CUPS_VERSION_PATCH);
    ippAddString(attributes, IPP_TAG_PRINTER, IPP_TAG_TEXT, "cups-version", NULL, cupsVersion);
    for (size_t i = 0; i < sizeof(thermalOptions) / sizeof(thermalOptions[0]); i++) {
        char attribute[64];
        const char *name = thermalOptions[i].name;
        snprintf(attribute, sizeof(attribute), "%s-supported", name);
        ippAddStrings(attributes, IPP_TAG_PRINTER, IPP_TAG_KEYWORD, attribute,
                      thermalOptions[i].count, NULL, thermalOptions[i].values);
        snprintf(attribute, sizeof(attribute), "%s-default", name);
        ippAddString(attributes, IPP_TAG_PRINTER, IPP_TAG_KEYWORD, attribute, NULL, thermalOptions[i].values[0]);
    }
}

static bool describeDriver(pappl_system_t *system, const char *name, const char *uri, const char *id,
                           pappl_pr_driver_data_t *driver, ipp_t **attributes, void *context)
{
    (void)system;
    (void)name;
    (void)uri;
    (void)id;
    M04SIPPServer *server = context;

    if (!*attributes)
        *attributes = ippNew();
    if (!*attributes)
        return false;
    addJobCapabilities(*attributes);
    for (size_t i = 0; i < sizeof(thermalOptions) / sizeof(thermalOptions[0]); i++)
        driver->vendor[driver->num_vendor++] = thermalOptions[i].name;

    driver->extension = server;
    driver->rstartjob_cb = startJob;
    driver->rstartpage_cb = startPage;
    driver->rwriteline_cb = writeLine;
    driver->rendpage_cb = endPage;
    driver->rendjob_cb = endJob;
    snprintf(driver->make_and_model, sizeof(driver->make_and_model), "Phomemo M04S");
    driver->ppm = 4;
    driver->kind = PAPPL_KIND_ROLL;
    driver->color_supported = driver->color_default = PAPPL_COLOR_MODE_MONOCHROME;
    driver->raster_types = driver->force_raster_type = PAPPL_PWG_RASTER_TYPE_SGRAY_8;
    driver->sides_supported = driver->sides_default = PAPPL_SIDES_ONE_SIDED;
    driver->num_resolution = 1;
    driver->x_resolution[0] = driver->y_resolution[0] = driver->x_default = driver->y_default = 300;
    driver->quality_default = IPP_QUALITY_NORMAL;
    driver->scaling_default = PAPPL_SCALING_FIT;
    driver->left_right = 300;
    driver->num_source = 1;
    driver->source[0] = "main-roll";
    driver->num_type = 1;
    driver->type[0] = "continuous";
    driver->tracking_supported = PAPPL_MEDIA_TRACKING_CONTINUOUS;
    return setRollMedia(driver, server->rollMM);
}

static bool openDevice(pappl_device_t *device, const char *uri, const char *name)
{
    (void)device;
    (void)uri;
    (void)name;
    // The Swift session opens Bluetooth on the first job callback.
    return true;
}

static void closeDevice(pappl_device_t *device)
{
    (void)device;
}

static void registerDevice(void)
{
    papplDeviceAddScheme("m04s", PAPPL_DEVTYPE_CUSTOM_LOCAL,
                         NULL, openDevice, closeDevice, NULL, NULL, NULL, NULL);
}

M04SIPPServer *M04SIPPCreate(const char *spool, const char *log, int port, int rollMM,
                           void *context, M04SIPPBegin begin, M04SIPPPage page, M04SIPPEnd end, M04SIPPPDF pdf)
{
    static pthread_once_t deviceRegistered = PTHREAD_ONCE_INIT;
    static pappl_pr_driver_t drivers[] = { { "m04s", "Phomemo M04S", "MFG:Phomemo;MDL:M04S;", NULL } };
    pthread_once(&deviceRegistered, registerDevice);

    M04SIPPServer *server = calloc(1, sizeof(*server));
    if (!server)
        return NULL;
    server->rollMM = rollMM;
    server->context = context;
    server->begin = begin;
    server->page = page;
    server->end = end;
    server->pdf = pdf;
    server->system = papplSystemCreate(PAPPL_SOPTIONS_NO_TLS, "Phomemo M04S", port, NULL, spool,
                                       log, PAPPL_LOGLEVEL_WARN, NULL, false);
    if (!server->system) {
        free(server);
        return NULL;
    }

    if (pdf)
        papplSystemAddMIMEFilter(server->system, "application/pdf", "image/pwg-raster", printPDF, server);
    papplSystemSetHostName(server->system, "localhost");
    if (papplSystemAddListeners(server->system, "127.0.0.1")) {
        papplSystemSetPrinterDrivers(server->system, 1, drivers, NULL, NULL, describeDriver, server);
        server->printer = papplPrinterCreate(server->system, 1, "Phomemo M04S", "m04s",
                                            "MFG:Phomemo;MDL:M04S;", "m04s://bluetooth");
    }
    if (!server->printer) {
        papplSystemDelete(server->system);
        free(server);
        return NULL;
    }
    papplSystemSetDefaultPrinterID(server->system, 1);
    papplPrinterSetMaxPreservedJobs(server->printer, 0);
    return server;
}

void M04SIPPRun(M04SIPPServer *server) { papplSystemRun(server->system); }
void M04SIPPStop(M04SIPPServer *server) { papplSystemShutdown(server->system); }

bool M04SMacQueueIsIdle(const char *address)
{
    return printQueueState(address) == QueueIdle;
}

bool M04SIPPIsIdle(M04SIPPServer *server)
{
    return server && papplPrinterGetNumberOfActiveJobs(server->printer) == 0 &&
           papplPrinterGetState(server->printer) == IPP_PSTATE_IDLE;
}

bool M04SIPPSetRoll(M04SIPPServer *server, int rollMM)
{
    pappl_pr_driver_data_t driver;
    papplPrinterGetDriverData(server->printer, &driver);
    if (!setRollMedia(&driver, rollMM))
        return false;
    ipp_t *attributes = ippNew();
    if (!attributes)
        return false;
    addJobCapabilities(attributes);
    bool updated = papplPrinterSetDriverData(server->printer, &driver, attributes);
    ippDelete(attributes);
    return updated;
}

const char *M04SIPPJobOption(const void *jobOptions, const char *name)
{
    const pappl_pr_options_t *options = jobOptions;
    return options ? cupsGetOption(name, options->num_vendor, options->vendor) : NULL;
}

bool M04SIPPJobCanceled(void *printJob) { return papplJobIsCanceled(printJob); }

void M04SIPPSetPageCount(void *printJob, int pages) { papplJobSetImpressions(printJob, pages); }

void M04SIPPPageCompleted(void *printJob, bool completedCopy)
{
    papplJobSetImpressionsCompleted(printJob, 1);
    if (completedCopy)
        papplJobSetCopiesCompleted(printJob, 1);
}
