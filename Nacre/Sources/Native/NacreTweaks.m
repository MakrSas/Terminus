//
//  NacreTweaks.m
//  Nacre
//
//  Clock, Island Glow and Gravity handlers. Everything here runs on the
//  work queue inside krw_duo_remote_session_run; every r_* helper targets
//  SpringBoard through the persistent session.
//

#import "NacreTweaks.h"
#import "CyanideHome/CHome.h"
#import "CyanideHome/CHRemote.h"

#import <ctype.h>
#import <math.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <time.h>

static const char *const kNACNativeShadowKey =
    "nacre.nativeShadow.original.v1";
static const char *const kNACClockFormatterKey =
    "nacre.clock.formatterOriginal.v1";
static const char *const kNACClockLabelKey =
    "nacre.clock.labelOriginal.v1";
static const char *const kNACGlowAnimationKey =
    "nacre.nativeGlow.presentation.v1";

#pragma mark - Small remote helpers

static BOOL NACContainsCaseInsensitive(const char *haystack, const char *needle)
{
    if (!haystack || !needle || !needle[0]) return NO;
    size_t needleLen = strlen(needle);
    for (const char *p = haystack; *p; ++p) {
        size_t i = 0;
        while (i < needleLen && p[i] &&
               tolower((unsigned char)p[i]) ==
                   tolower((unsigned char)needle[i])) {
            ++i;
        }
        if (i == needleLen) return YES;
    }
    return NO;
}

static BOOL NACClassNameContains(uint64_t object, const char *needle)
{
    if (!r_is_objc_ptr(object) || !needle) return NO;
    uint64_t cls = r_dlsym_call(R_TIMEOUT, "object_getClass", object,
                                0, 0, 0, 0, 0, 0, 0);
    if (!r_is_objc_ptr(cls)) return NO;
    uint64_t namePtr = r_dlsym_call(R_TIMEOUT, "class_getName", cls,
                                    0, 0, 0, 0, 0, 0, 0);
    if (namePtr < 0x1000) return NO;
    char name[256] = {0};
    if (!ch_remote_read(namePtr, name, sizeof(name) - 1)) return NO;
    name[sizeof(name) - 1] = '\0';
    return NACContainsCaseInsensitive(name, needle);
}

static uint64_t NACGetAssociated(uint64_t object, uint64_t key, BOOL *okOut)
{
    if (okOut) *okOut = NO;
    if (!r_is_objc_ptr(object) || !key) return 0;
    uint64_t value = r_dlsym_call(R_TIMEOUT, "objc_getAssociatedObject",
                                  object, key, 0, 0, 0, 0, 0, 0);
    if (okOut) *okOut = r_last_call_ok();
    return r_is_objc_ptr(value) ? value : 0;
}

static BOOL NACSetAssociated(uint64_t object, uint64_t key, uint64_t value)
{
    if (!r_is_objc_ptr(object) || !key) return NO;
    /* OBJC_ASSOCIATION_RETAIN_NONATOMIC = 1 */
    r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject",
                 object, key, value, 1, 0, 0, 0, 0);
    return r_last_call_ok();
}

static void NACRelease(uint64_t object)
{
    if (r_is_objc_ptr(object)) r_release(object);
}

static uint64_t NACRetainRemote(uint64_t object)
{
    if (!r_is_objc_ptr(object)) return 0;
    uint64_t sel = r_sel("retain");
    if (!sel) return 0;
    uint64_t retained = r_msg(object, sel, 0, 0, 0, 0);
    if (!r_last_call_ok() || !r_is_objc_ptr(retained)) return 0;
    return retained;
}

static uint64_t NACNewDictionary(void)
{
    uint64_t cls = r_class("NSMutableDictionary");
    if (!r_is_objc_ptr(cls)) return 0;
    uint64_t dict = r_msg2(cls, "dictionary", 0, 0, 0, 0);
    if (!r_last_call_ok() || !r_is_objc_ptr(dict)) return 0;
    return NACRetainRemote(dict);
}

static uint64_t NACNewArray(void)
{
    uint64_t cls = r_class("NSMutableArray");
    if (!r_is_objc_ptr(cls)) return 0;
    uint64_t array = r_msg2(cls, "array", 0, 0, 0, 0);
    if (!r_last_call_ok() || !r_is_objc_ptr(array)) return 0;
    return NACRetainRemote(array);
}

static BOOL NACArrayAddObject(uint64_t array, uint64_t object)
{
    if (!r_is_objc_ptr(array) || !r_is_objc_ptr(object)) return NO;
    r_msg2(array, "addObject:", object, 0, 0, 0);
    return r_last_call_ok();
}

static BOOL NACDictionarySetObject(uint64_t dict, uint64_t object, uint64_t key)
{
    if (!r_is_objc_ptr(dict) || !r_is_objc_ptr(object) ||
        !r_is_objc_ptr(key)) {
        return NO;
    }
    r_msg2(dict, "setObject:forKey:", object, key, 0, 0);
    return r_last_call_ok();
}

static uint64_t NACNewDecimalNumber(double value)
{
    if (!isfinite(value)) return 0;
    uint64_t cls = r_class("NSDecimalNumber");
    if (!r_is_objc_ptr(cls)) return 0;
    char buffer[64];
    snprintf(buffer, sizeof(buffer), "%.6f", value);
    uint64_t text = r_nsstr_retained(buffer);
    if (!r_is_objc_ptr(text)) return 0;
    uint64_t number = r_msg2(cls, "decimalNumberWithString:", text, 0, 0, 0);
    BOOL ok = r_last_call_ok() && r_is_objc_ptr(number);
    NACRelease(text);
    if (!ok) return 0;
    return NACRetainRemote(number);
}

static BOOL NACRemoteNumberDouble(uint64_t object, double *out)
{
    if (!r_is_objc_ptr(object) || !out) return NO;
    uint64_t description = r_msg2(object, "description", 0, 0, 0, 0);
    if (!r_last_call_ok() || !r_is_objc_ptr(description)) return NO;
    char buffer[160] = {0};
    if (!r_read_nsstring(description, buffer, sizeof(buffer))) return NO;
    char *end = NULL;
    double value = strtod(buffer, &end);
    if (end == buffer) return NO;
    while (*end == ' ' || *end == '\t' || *end == '\n' ||
           *end == '\r') {
        ++end;
    }
    if (*end != '\0' || !isfinite(value)) return NO;
    *out = value;
    return YES;
}

static BOOL NACCFEqual(uint64_t a, uint64_t b)
{
    if (!r_is_objc_ptr(a) || !r_is_objc_ptr(b)) return NO;
    uint64_t result = r_dlsym_call(R_TIMEOUT, "CFEqual",
                                   a, b, 0, 0, 0, 0, 0, 0);
    if (!r_last_call_ok()) return NO;
    return (result & 0xff) != 0;
}

static BOOL NACColorComponents(NSInteger color, double *r, double *g, double *b)
{
    switch (color) {
    case NacreGlowColorWhite:
        *r = 1.0; *g = 1.0; *b = 1.0; return YES;
    case NacreGlowColorViolet:
        *r = 0.64; *g = 0.44; *b = 1.0; return YES;
    case NacreGlowColorBlue:
        *r = 0.30; *g = 0.62; *b = 1.0; return YES;
    case NacreGlowColorMint:
        *r = 0.34; *g = 0.94; *b = 0.74; return YES;
    case NacreGlowColorAmber:
        *r = 1.0; *g = 0.72; *b = 0.24; return YES;
    default:
        return NO;
    }
}

static uint64_t NACSharedApplication(void)
{
    uint64_t cls = r_class("UIApplication");
    if (!r_is_objc_ptr(cls)) return 0;
    uint64_t app = r_msg2(cls, "sharedApplication", 0, 0, 0, 0);
    return r_is_objc_ptr(app) ? app : 0;
}

static BOOL NACMakeZeroOffsetValue(uint64_t *outValue)
{
    if (outValue) *outValue = 0;
    uint64_t nsValueClass = r_class("NSValue");
    if (!r_is_objc_ptr(nsValueClass)) return NO;
    /*
     * NSValue -valueWithBytes:objCType: copies `objCType` with strcmp and
     * the bytes with the size encoded in that type string. Both arguments
     * therefore have to live in SpringBoard: a 16-byte CGSize zero followed
     * by the C string "{CGSize=dd}" in a single 0x1c allocation.
     */
    uint64_t buffer = r_dlsym_call(R_TIMEOUT, "malloc", 0x1c,
                                   0, 0, 0, 0, 0, 0, 0);
    if (!buffer || !r_last_call_ok()) return NO;
    uint8_t zeros[16] = {0};
    static const char type[] = "{CGSize=dd}";
    BOOL prepared = ch_remote_write(buffer, zeros, sizeof(zeros));
    if (prepared) {
        prepared = ch_remote_write(buffer + 0x10, type, sizeof(type));
    }
    uint64_t value = 0;
    if (prepared) {
        uint64_t bufferAddr = buffer;
        uint64_t typeAddr = buffer + 0x10;
        uint64_t raw = r_msg2_main_raw(nsValueClass, "valueWithBytes:objCType:",
                                       &bufferAddr, sizeof(bufferAddr),
                                       &typeAddr, sizeof(typeAddr),
                                       NULL, 0, NULL, 0);
        if (r_last_main_ok() && r_is_objc_ptr(raw)) {
            value = NACRetainRemote(raw);
        }
    }
    r_free(buffer);
    if (!r_is_objc_ptr(value)) return NO;
    if (outValue) *outValue = value;
    return YES;
}

/* =========================================================================
 * Clock
 * ========================================================================= */

static uint64_t NACStatusBarAggregator(void)
{
    uint64_t app = NACSharedApplication();
    if (!app) return 0;
    uint64_t aggregator = 0;
    if (r_responds(app, "statusBarStateAggregator")) {
        aggregator = r_msg2(app, "statusBarStateAggregator", 0, 0, 0, 0);
    }
    if (!r_is_objc_ptr(aggregator) && r_responds(app, "_statusBarStateAggregator")) {
        aggregator = r_msg2(app, "_statusBarStateAggregator", 0, 0, 0, 0);
    }
    if (!r_is_objc_ptr(aggregator)) {
        uint64_t key = r_nsstr_retained("_statusBarStateAggregator");
        if (r_is_objc_ptr(key)) {
            aggregator = r_msg2(app, "valueForKey:", key, 0, 0, 0);
            NACRelease(key);
        }
    }
    return r_is_objc_ptr(aggregator) ? aggregator : 0;
}

static BOOL NACTimeLabelText(const char *text)
{
    if (!text) return NO;
    while (*text == ' ' || *text == '\t') ++text;
    int digits = 0;
    while (digits < 2 && text[digits] >= '0' && text[digits] <= '9') ++digits;
    if (digits == 0) return NO;
    const char *p = text + digits;
    if (*p != ':' && *p != '.') return NO;
    if (p[1] < '0' || p[1] > '9' || p[2] < '0' || p[2] > '9') return NO;
    if (p[3] >= '0' && p[3] <= '9') return NO;
    return p[3] == '\0' || p[3] == ' ';
}

static int NACCollectClockLabels(uint64_t *out, int capacity)
{
    if (!out || capacity <= 0) return 0;
    uint64_t app = NACSharedApplication();
    uint64_t labelClass = r_class("UILabel");
    if (!app || !r_is_objc_ptr(labelClass)) return 0;
    uint64_t windows = r_msg2_main(app, "windows", 0, 0, 0, 0);
    if (!r_is_objc_ptr(windows)) return 0;
    uint64_t windowCount = r_msg2_main(windows, "count", 0, 0, 0, 0);
    if (windowCount > 64) windowCount = 64;

    enum { kMaxLabelsPerWindow = 16 };
    int found = 0;
    for (uint64_t i = 0; i < windowCount && found < capacity; ++i) {
        uint64_t window = r_msg2_main(windows, "objectAtIndex:", i, 0, 0, 0);
        if (!r_is_objc_ptr(window) ||
            !NACClassNameContains(window, "StatusBar")) {
            continue;
        }
        uint64_t labels[kMaxLabelsPerWindow] = {0};
        int count = ch_collect_views_main(window, labelClass,
                                          labels, kMaxLabelsPerWindow);
        for (int j = 0; j < count && found < capacity; ++j) {
            uint64_t label = labels[j];
            if (!r_is_objc_ptr(label)) continue;
            uint64_t text = r_msg2_main(label, "text", 0, 0, 0, 0);
            if (!r_is_objc_ptr(text)) continue;
            char buffer[64] = {0};
            if (!r_read_nsstring(text, buffer, sizeof(buffer)) ||
                !NACTimeLabelText(buffer)) {
                continue;
            }
            BOOL duplicate = NO;
            for (int k = 0; k < found; ++k) {
                if (out[k] == label) { duplicate = YES; break; }
            }
            if (!duplicate) out[found++] = label;
        }
    }
    return found;
}

static uint64_t NACSystemFont(double size, double weight)
{
    uint64_t fontClass = r_class("UIFont");
    if (!r_is_objc_ptr(fontClass)) return 0;
    uint64_t font = r_msg2_main_raw(fontClass,
                                    "systemFontOfSize:weight:",
                                    &size, sizeof(size),
                                    &weight, sizeof(weight),
                                    NULL, 0, NULL, 0);
    return r_is_objc_ptr(font) ? font : 0;
}

static uint64_t NACMakeClockFont(NSInteger style)
{
    uint64_t fontClass = r_class("UIFont");
    if (!r_is_objc_ptr(fontClass)) return 0;
    double size = 17.0;
    uint64_t font = 0;
    if (style == NacreClockStyleMonospaced) {
        double weight = 0.3;
        font = r_msg2_main_raw(fontClass,
                               "monospacedSystemFontOfSize:weight:",
                               &size, sizeof(size),
                               &weight, sizeof(weight),
                               NULL, 0, NULL, 0);
        if (!r_is_objc_ptr(font) || !r_last_main_ok()) {
            uint64_t name = r_nsstr_retained("Menlo-Bold");
            if (r_is_objc_ptr(name)) {
                font = r_msg2_main_raw(fontClass, "fontWithName:size:",
                                       &name, sizeof(name),
                                       &size, sizeof(size),
                                       NULL, 0, NULL, 0);
            }
            NACRelease(name);
        }
        if (!r_is_objc_ptr(font)) font = NACSystemFont(size, weight);
    } else if (style == NacreClockStyleRounded) {
        uint64_t base = NACSystemFont(size, 0.3);
        if (r_is_objc_ptr(base)) {
            uint64_t descriptor = r_msg2_main(base, "fontDescriptor", 0, 0, 0, 0);
            uint64_t design = r_nsstr_retained(
                "UIFontDescriptorSystemDesignRounded");
            uint64_t rounded = 0;
            if (r_is_objc_ptr(descriptor) && r_is_objc_ptr(design)) {
                rounded = r_msg2_main(descriptor, "fontDescriptorWithDesign:", design, 0, 0, 0);
            }
            NACRelease(design);
            if (r_is_objc_ptr(rounded)) {
                uint64_t candidate = r_msg2_main_raw(
                    fontClass, "fontWithDescriptor:size:",
                    &rounded, sizeof(rounded),
                    &size, sizeof(size), NULL, 0, NULL, 0);
                if (r_is_objc_ptr(candidate) && r_last_main_ok()) {
                    font = candidate;
                }
            }
        }
        if (!r_is_objc_ptr(font)) font = NACSystemFont(size, 0.3);
    } else if (style == NacreClockStyleOutline) {
        font = NACSystemFont(size, -0.4);
    } else {
        font = NACSystemFont(size, 0.3);
    }
    return r_is_objc_ptr(font) ? font : 0;
}

static BOOL NACClockApplyLabels(NSInteger style, NSInteger color,
                                int *appliedOut)
{
    if (appliedOut) *appliedOut = 0;
    uint64_t labels[8] = {0};
    int count = NACCollectClockLabels(labels, 8);
    if (count <= 0) return NO;

    uint64_t labelClass = r_class("UILabel");
    uint64_t fontClass = r_class("UIFont");
    uint64_t colorClass = r_class("UIColor");
    uint64_t arrayClass = r_class("NSMutableArray");
    uint64_t font = NACMakeClockFont(style);
    double r = 1.0, g = 1.0, b = 1.0;
    NACColorComponents(color, &r, &g, &b);
    uint64_t uiColor = 0;
    if (r_is_objc_ptr(colorClass)) {
        uint64_t ciClass = r_class("CIColor");
        if (r_is_objc_ptr(ciClass)) {
            char text[128];
            snprintf(text, sizeof(text), "%.6f %.6f %.6f 1", r, g, b);
            uint64_t ciText = r_nsstr_retained(text);
            uint64_t ciColor = r_is_objc_ptr(ciText) ?
                r_msg2(ciClass, "colorWithString:", ciText, 0, 0, 0) : 0;
            NACRelease(ciText);
            if (r_is_objc_ptr(ciColor)) {
                uiColor = r_msg2(colorClass, "colorWithCIColor:", ciColor, 0, 0, 0);
            }
        }
    }
    (void)labelClass;
    (void)fontClass;
    uint64_t key = r_sel(kNACClockLabelKey);
    int applied = 0;
    for (int i = 0; i < count; ++i) {
        uint64_t label = labels[i];
        if (!r_is_objc_ptr(key)) break;
        if (!r_is_objc_ptr(NACGetAssociated(label, key, NULL))) {
            uint64_t keys = r_is_objc_ptr(arrayClass) ?
                r_msg2_main(arrayClass, "array", 0, 0, 0, 0) : 0;
            uint64_t fontKey = r_nsstr_retained("font");
            uint64_t colorKey = r_nsstr_retained("textColor");
            uint64_t snapshot = 0;
            if (r_is_objc_ptr(keys) && r_is_objc_ptr(fontKey) &&
                r_is_objc_ptr(colorKey)) {
                r_msg2_main(keys, "addObject:", fontKey, 0, 0, 0);
                r_msg2_main(keys, "addObject:", colorKey, 0, 0, 0);
                snapshot = r_msg2_main(label,
                                       "dictionaryWithValuesForKeys:",
                                       keys, 0, 0, 0);
                if (!r_last_main_ok()) snapshot = 0;
                if (r_is_objc_ptr(snapshot)) {
                    NACSetAssociated(label, key, snapshot);
                }
            }
            NACRelease(fontKey);
            NACRelease(colorKey);
            if (!r_is_objc_ptr(snapshot)) {
                /* Without an original snapshot a later restore would be
                 * impossible, so leave this label untouched. */
                continue;
            }
        }
        if (!r_is_objc_ptr(font) && !r_is_objc_ptr(uiColor)) continue;
        BOOL ok = YES;
        if (r_is_objc_ptr(font)) {
            r_msg2_main(label, "setFont:", font, 0, 0, 0);
            ok = ok && r_last_main_ok();
        }
        if (r_is_objc_ptr(uiColor)) {
            r_msg2_main(label, "setTextColor:", uiColor, 0, 0, 0);
            ok = ok && r_last_main_ok();
        }
        if (ok) ++applied;
    }
    if (appliedOut) *appliedOut = applied;
    return applied > 0;
}

static uint64_t NACClockFormatterForKey(uint64_t aggregator, const char *name)
{
    if (!r_is_objc_ptr(aggregator) || !name) return 0;
    uint64_t key = r_nsstr_retained(name);
    uint64_t formatter = r_is_objc_ptr(key) ?
        r_msg2(aggregator, "valueForKey:", key, 0, 0, 0) : 0;
    NACRelease(key);
    return r_is_objc_ptr(formatter) ? formatter : 0;
}

static BOOL NACClockApplyFormat(BOOL use24Hour, BOOL *appliedOut)
{
    if (appliedOut) *appliedOut = NO;
    uint64_t aggregator = NACStatusBarAggregator();
    if (!aggregator) return NO;
    uint64_t regular = NACClockFormatterForKey(aggregator,
                                               "_timeItemDateFormatter");
    uint64_t shortTime = NACClockFormatterForKey(aggregator,
                                                 "_shortTimeItemDateFormatter");
    if (!r_is_objc_ptr(regular) && !r_is_objc_ptr(shortTime)) return NO;

    uint64_t key = r_sel(kNACClockFormatterKey);
    if (r_is_objc_ptr(key) && !r_is_objc_ptr(NACGetAssociated(aggregator, key, NULL))) {
        uint64_t dictClass = r_class("NSMutableDictionary");
        uint64_t dictionary = r_is_objc_ptr(dictClass) ?
            r_msg2_main(dictClass, "dictionary", 0, 0, 0, 0) : 0;
        if (r_is_objc_ptr(dictionary)) {
            const char *names[2] = {
                "_timeItemDateFormatter", "_shortTimeItemDateFormatter"
            };
            uint64_t formatters[2] = {regular, shortTime};
            for (int i = 0; i < 2; ++i) {
                if (!r_is_objc_ptr(formatters[i])) continue;
                uint64_t current = r_msg2(formatters[i], "dateFormat", 0, 0, 0, 0);
                char buffer[128] = {0};
                if (!r_is_objc_ptr(current) ||
                    !r_read_nsstring(current, buffer, sizeof(buffer))) {
                    continue;
                }
                uint64_t value = r_nsstr_retained(buffer);
                uint64_t name = r_nsstr_retained(names[i]);
                if (r_is_objc_ptr(value) && r_is_objc_ptr(name)) {
                    r_msg2_main(dictionary, "setObject:forKey:", value, name, 0, 0);
                }
                NACRelease(value);
                NACRelease(name);
            }
            NACSetAssociated(aggregator, key, dictionary);
        }
    }

    uint64_t formatString = r_nsstr_retained(use24Hour ? "HH:mm" : "h:mm");
    if (!r_is_objc_ptr(formatString)) return NO;
    BOOL ok = NO;
    if (r_is_objc_ptr(regular)) {
        r_msg2(regular, "setDateFormat:", formatString, 0, 0, 0);
        ok = r_last_call_ok() || ok;
    }
    if (r_is_objc_ptr(shortTime)) {
        r_msg2(shortTime, "setDateFormat:", formatString, 0, 0, 0);
        ok = r_last_call_ok() || ok;
    }
    NACRelease(formatString);
    if (ok) {
        r_msg2_main(aggregator, "_updateTimeItems", 0, 0, 0, 0);
    }
    if (appliedOut) *appliedOut = ok;
    return ok;
}

BOOL NacreApplyClock(BOOL enabled, NSInteger style, BOOL use24Hour,
                     NSInteger color, NSString **message)
{
    if (!enabled) return NacreRestoreClock(message);
    ch_logf("[NACRE] Clock apply style=%ld 24h=%d color=%ld\n",
            (long)style, use24Hour ? 1 : 0, (long)color);

    int labelsApplied = 0;
    BOOL labelsOK = NACClockApplyLabels(style, color, &labelsApplied);
    BOOL formatOK = NACClockApplyFormat(use24Hour, NULL);
    if (!formatOK && !labelsOK) {
        if (message) *message =
            @"Часы: не удалось найти статус-бар SpringBoard.";
        return NO;
    }
    if (message) {
        if (formatOK && labelsApplied > 0) {
            *message = [NSString stringWithFormat:
                @"Часы применены: формат %@, стиль и цвет (%d метка).",
                use24Hour ? @"24 ч" : @"12 ч", labelsApplied];
        } else if (formatOK) {
            *message = [NSString stringWithFormat:
                @"Часы: формат %@ применён, но метка времени статус-бара не найдена (стиль и цвет не применены).",
                use24Hour ? @"24 ч" : @"12 ч"];
        } else {
            *message = @"Часы: стиль и цвет применены, но агрегатор статус-бара недоступен (формат не изменён).";
        }
    }
    return YES;
}

BOOL NacreRestoreClock(NSString **message)
{
    ch_logf("[NACRE] Clock restore\n");
    int restored = 0;
    int failed = 0;

    uint64_t aggregator = NACStatusBarAggregator();
    uint64_t formatterKey = r_sel(kNACClockFormatterKey);
    if (aggregator && r_is_objc_ptr(formatterKey)) {
        uint64_t snapshot = NACGetAssociated(aggregator, formatterKey, NULL);
        if (r_is_objc_ptr(snapshot)) {
            const char *names[2] = {
                "_timeItemDateFormatter", "_shortTimeItemDateFormatter"
            };
            BOOL any = NO;
            for (int i = 0; i < 2; ++i) {
                uint64_t name = r_nsstr_retained(names[i]);
                uint64_t saved = r_is_objc_ptr(name) ?
                    r_msg2(snapshot, "objectForKey:", name, 0, 0, 0) : 0;
                if (!r_is_objc_ptr(saved)) {
                    NACRelease(name);
                    continue;
                }
                uint64_t formatter = r_is_objc_ptr(name) ?
                    r_msg2(aggregator, "valueForKey:", name, 0, 0, 0) : 0;
                if (!r_last_call_ok() || !r_is_objc_ptr(formatter)) {
                    ++failed;
                    NACRelease(name);
                    continue;
                }
                char buffer[128] = {0};
                if (r_read_nsstring(saved, buffer, sizeof(buffer))) {
                    uint64_t format = r_nsstr_retained(buffer);
                    if (r_is_objc_ptr(format)) {
                        r_msg2(formatter, "setDateFormat:",
                               format, 0, 0, 0);
                        if (r_last_call_ok()) any = YES;
                        else ++failed;
                    } else {
                        ++failed;
                    }
                    NACRelease(format);
                } else {
                    ++failed;
                }
                NACRelease(name);
            }
            if (any) {
                r_msg2_main(aggregator, "_updateTimeItems", 0, 0, 0, 0);
            }
            if (!failed) {
                NACSetAssociated(aggregator, formatterKey, 0);
                if (any) ++restored;
            }
        }
    }

    uint64_t labels[8] = {0};
    int labelCount = NACCollectClockLabels(labels, 8);
    uint64_t labelKey = r_sel(kNACClockLabelKey);
    if (labelCount > 0 && r_is_objc_ptr(labelKey)) {
        for (int i = 0; i < labelCount; ++i) {
            uint64_t snapshot = NACGetAssociated(labels[i], labelKey, NULL);
            if (!r_is_objc_ptr(snapshot)) continue;
            r_msg2_main(labels[i], "setValuesForKeysWithDictionary:", snapshot, 0, 0, 0);
            if (r_last_main_ok()) {
                NACSetAssociated(labels[i], labelKey, 0);
                ++restored;
            } else {
                ++failed;
            }
        }
    }

    if (failed > 0 && restored == 0) {
        if (message) *message =
            @"Часы: не удалось восстановить исходные параметры.";
        return NO;
    }
    if (message) {
        *message = restored > 0 ?
            [NSString stringWithFormat:
                @"Часы восстановлены (элементов: %d).", restored] :
            @"Часы: сохранённых изменений не найдено.";
    }
    return failed == 0;
}

/* =========================================================================
 * Island Glow
 *
 * Port of the 24A446 native shadow implementation audited from Larp:
 * discovery via SpringBoard's SBSystemApertureWindow hierarchy, original
 * shadow snapshots stored as associated objects, frozen CAAnimationGroup
 * presentation for pulsing glow, and read-back verification with rollback.
 * ========================================================================= */

typedef struct {
    uint64_t subviews;
    uint64_t hidden;
    uint64_t alpha;
    uint64_t shadowView;
    uint64_t shadowStyle;
    uint64_t frame;
    uint64_t shadowColor;
    uint64_t shadowOpacity;
    uint64_t shadowRadius;
    uint64_t shadowOffset;
    uint64_t animKey;
    uint64_t fromValue;
    uint64_t toValue;
    uint64_t duration;
    uint64_t additive;
    uint64_t animations;
    uint64_t speed;
    uint64_t timeOffset;
    uint64_t removedOnCompletion;
    uint64_t fillMode;
    uint64_t both;
    uint64_t viewKeys;
    uint64_t containerKeys;
    uint64_t shadowKeys;
    uint64_t timingKeys;
} NACGlowKeySet;

typedef struct {
    uint64_t layer;
    uint64_t before;
    uint64_t baseline;
    uint64_t animation;
    BOOL createdBaseline;
    BOOL baselineOwned;
} NACGlowEntry;

static uint64_t NACGlowKey(const char *name)
{
    if (!name) return 0;
    uint64_t value = r_nsstr_retained(name);
    return r_is_objc_ptr(value) ? value : 0;
}

static  BOOL NACGlowAddKey(NACGlowKeySet *keys, uint64_t *slot,
                           uint64_t array, const char *name)
{
    uint64_t value = NACGlowKey(name);
    if (!r_is_objc_ptr(value)) return NO;
    if (slot) *slot = value;
    if (array && !NACArrayAddObject(array, value)) return NO;
    return YES;
}

static void NACGlowKeySetRelease(NACGlowKeySet *keys)
{
    if (!keys) return;
    uint64_t strings[] = {
        keys->subviews, keys->hidden, keys->alpha, keys->shadowView,
        keys->shadowStyle, keys->frame, keys->shadowColor,
        keys->shadowOpacity, keys->shadowRadius, keys->shadowOffset,
        keys->animKey, keys->fromValue, keys->toValue, keys->duration,
        keys->additive, keys->animations, keys->speed, keys->timeOffset,
        keys->removedOnCompletion, keys->fillMode, keys->both
    };
    if (r_is_objc_ptr(keys->viewKeys)) NACRelease(keys->viewKeys);
    if (r_is_objc_ptr(keys->containerKeys)) NACRelease(keys->containerKeys);
    if (r_is_objc_ptr(keys->shadowKeys)) NACRelease(keys->shadowKeys);
    if (r_is_objc_ptr(keys->timingKeys)) NACRelease(keys->timingKeys);
    for (size_t i = 0; i < sizeof(strings) / sizeof(strings[0]); ++i) {
        if (r_is_objc_ptr(strings[i])) NACRelease(strings[i]);
    }
    memset(keys, 0, sizeof(*keys));
}

static BOOL NACGlowKeySetInit(NACGlowKeySet *keys)
{
    if (!keys) return NO;
    memset(keys, 0, sizeof(*keys));

    keys->viewKeys = NACNewArray();
    keys->containerKeys = NACNewArray();
    keys->shadowKeys = NACNewArray();
    keys->timingKeys = NACNewArray();
    if (!r_is_objc_ptr(keys->viewKeys) ||
        !r_is_objc_ptr(keys->containerKeys) ||
        !r_is_objc_ptr(keys->shadowKeys) ||
        !r_is_objc_ptr(keys->timingKeys)) {
        goto fail;
    }

    if (!NACGlowAddKey(keys, &keys->subviews, keys->viewKeys, "subviews") ||
        !NACGlowAddKey(keys, &keys->hidden, keys->viewKeys, "hidden") ||
        !NACGlowAddKey(keys, &keys->alpha, keys->viewKeys, "alpha")) {
        goto fail;
    }

    if (!NACGlowAddKey(keys, &keys->shadowView, keys->containerKeys,
                      "shadowView") ||
        !NACGlowAddKey(keys, &keys->shadowStyle, keys->containerKeys,
                       "shadowStyle") ||
        !NACGlowAddKey(keys, &keys->frame, keys->containerKeys, "frame")) {
        goto fail;
    }
    if (!NACArrayAddObject(keys->containerKeys, keys->hidden) ||
        !NACArrayAddObject(keys->containerKeys, keys->alpha)) {
        goto fail;
    }

    if (!NACGlowAddKey(keys, &keys->shadowColor, keys->shadowKeys,
                      "shadowColor") ||
        !NACGlowAddKey(keys, &keys->shadowOpacity, keys->shadowKeys,
                       "shadowOpacity") ||
        !NACGlowAddKey(keys, &keys->shadowRadius, keys->shadowKeys,
                       "shadowRadius") ||
        !NACGlowAddKey(keys, &keys->shadowOffset, keys->shadowKeys,
                       "shadowOffset")) {
        goto fail;
    }

    if (!NACGlowAddKey(keys, &keys->animKey, 0, kNACGlowAnimationKey) ||
        !NACGlowAddKey(keys, &keys->fromValue, 0, "fromValue") ||
        !NACGlowAddKey(keys, &keys->toValue, 0, "toValue") ||
        !NACGlowAddKey(keys, &keys->duration, 0, "duration") ||
        !NACGlowAddKey(keys, &keys->additive, 0, "additive") ||
        !NACGlowAddKey(keys, &keys->animations, 0, "animations") ||
        !NACGlowAddKey(keys, &keys->speed, 0, "speed") ||
        !NACGlowAddKey(keys, &keys->timeOffset, 0, "timeOffset") ||
        !NACGlowAddKey(keys, &keys->removedOnCompletion, 0,
                       "removedOnCompletion") ||
        !NACGlowAddKey(keys, &keys->fillMode, 0, "fillMode") ||
        !NACGlowAddKey(keys, &keys->both, 0, "both")) {
        goto fail;
    }
    if (!NACArrayAddObject(keys->timingKeys, keys->speed) ||
        !NACArrayAddObject(keys->timingKeys, keys->timeOffset) ||
        !NACArrayAddObject(keys->timingKeys, keys->duration) ||
        !NACArrayAddObject(keys->timingKeys, keys->removedOnCompletion)) {
        goto fail;
    }
    return YES;

fail:
    NACGlowKeySetRelease(keys);
    return NO;
}

static uint64_t NACGlowDictValue(uint64_t dict, uint64_t key,
                                 uint64_t nullObject, BOOL *okOut)
{
    if (okOut) *okOut = NO;
    if (!r_is_objc_ptr(dict) || !r_is_objc_ptr(key)) return 0;
    uint64_t value = r_msg2(dict, "objectForKey:", key, 0, 0, 0);
    if (!r_last_call_ok()) return 0;
    if (okOut) *okOut = YES;
    if (!r_is_objc_ptr(value)) return 0;
    if (r_is_objc_ptr(nullObject) && value == nullObject) return 0;
    return value;
}

static uint64_t NACGlowMainDictionary(uint64_t object, uint64_t keys,
                                      BOOL *okOut)
{
    if (okOut) *okOut = NO;
    if (!r_is_objc_ptr(object) || !r_is_objc_ptr(keys)) return 0;
    uint64_t dict = r_msg2_main(object, "dictionaryWithValuesForKeys:",
                                keys, 0, 0, 0);
    BOOL ok = r_last_main_ok() && r_is_objc_ptr(dict);
    if (okOut) *okOut = ok;
    return ok ? dict : 0;
}

static BOOL NACGlowNativeEqual(uint64_t left, uint64_t right,
                               BOOL checkOffsets,
                               const NACGlowKeySet *keys,
                               uint64_t nullObject)
{
    if (!r_is_objc_ptr(left) || !r_is_objc_ptr(right) || !keys) return NO;

    BOOL okL = NO, okR = NO;
    uint64_t lc = NACGlowDictValue(left, keys->shadowColor,
                                   nullObject, &okL);
    uint64_t rc = NACGlowDictValue(right, keys->shadowColor,
                                   nullObject, &okR);
    if (!okL || !okR) return NO;
    if (lc || rc) {
        if (!lc || !rc) return NO;
        if (!NACCFEqual(lc, rc)) return NO;
    }

    if (!checkOffsets) {
        return NACCFEqual(left, right);
    }

    uint64_t lo = NACGlowDictValue(left, keys->shadowOffset,
                                   nullObject, &okL);
    uint64_t ro = NACGlowDictValue(right, keys->shadowOffset,
                                   nullObject, &okR);
    if (!okL || !okR || !lo || !ro) return NO;
    uint64_t equal = r_msg2(lo, "isEqual:", ro, 0, 0, 0);
    if (!r_last_call_ok() || !(equal & 0xff)) return NO;

    const uint64_t numericKeys[2] = {
        keys->shadowOpacity, keys->shadowRadius
    };
    for (int i = 0; i < 2; ++i) {
        uint64_t lv = NACGlowDictValue(left, numericKeys[i],
                                       nullObject, &okL);
        uint64_t rv = NACGlowDictValue(right, numericKeys[i],
                                       nullObject, &okR);
        if (!okL || !okR || !lv || !rv) return NO;
        double a = 0.0, b = 0.0;
        if (!NACRemoteNumberDouble(lv, &a) ||
            !NACRemoteNumberDouble(rv, &b)) {
            return NO;
        }
        if (!isfinite(a) || !isfinite(b)) return NO;
        if (fabs(a - b) > 1e-5) return NO;
    }
    return YES;
}

static uint64_t NACGlowColor(double r, double g, double b)
{
    uint64_t ciClass = r_class("CIColor");
    if (!r_is_objc_ptr(ciClass)) return 0;
    char buffer[128];
    snprintf(buffer, sizeof(buffer), "%.6f %.6f %.6f 1", r, g, b);
    uint64_t text = r_nsstr_retained(buffer);
    if (!r_is_objc_ptr(text)) return 0;
    uint64_t ciColor = r_msg2(ciClass, "colorWithString:", text, 0, 0, 0);
    BOOL ciOK = r_last_call_ok() && r_is_objc_ptr(ciColor);
    NACRelease(text);
    if (!ciOK) return 0;

    uint64_t uiClass = r_class("UIColor");
    if (!r_is_objc_ptr(uiClass)) return 0;
    uint64_t uiColor = r_msg2(uiClass, "colorWithCIColor:", ciColor,
                              0, 0, 0);
    if (!r_last_call_ok() || !r_is_objc_ptr(uiColor)) return 0;
    uint64_t cgColor = r_msg2(uiColor, "CGColor", 0, 0, 0, 0);
    if (!r_last_call_ok() || !r_is_objc_ptr(cgColor)) return 0;
    return cgColor;
}

static uint64_t NACGlowFrozenGroup(const NACGlowKeySet *keys,
                                   double radius, double opacity,
                                   uint64_t zeroOffset)
{
    if (!keys || !r_is_objc_ptr(zeroOffset)) return 0;

    uint64_t animations = 0;
    uint64_t zeroNumber = 0, opacityNumber = 0, radiusNumber = 0;
    uint64_t oneNumber = 0, additiveNumber = 0, halfNumber = 0;
    uint64_t group = 0, groupDict = 0;

    animations = NACNewArray();
    zeroNumber = NACNewDecimalNumber(0.0);
    opacityNumber = NACNewDecimalNumber(opacity);
    radiusNumber = NACNewDecimalNumber(radius);
    oneNumber = NACNewDecimalNumber(1.0);
    additiveNumber = NACNewDecimalNumber(0.0);
    halfNumber = NACNewDecimalNumber(0.5);
    if (!r_is_objc_ptr(animations) || !r_is_objc_ptr(zeroNumber) ||
        !r_is_objc_ptr(opacityNumber) || !r_is_objc_ptr(radiusNumber) ||
        !r_is_objc_ptr(oneNumber) || !r_is_objc_ptr(additiveNumber) ||
        !r_is_objc_ptr(halfNumber)) {
        goto fail;
    }

    const uint64_t animationValues[4] = {
        zeroNumber, opacityNumber, radiusNumber, zeroOffset
    };
    const uint64_t keyPaths[4] = {
        keys->hidden, keys->shadowOpacity,
        keys->shadowRadius, keys->shadowOffset
    };
    uint64_t animationClass = r_class("CABasicAnimation");
    if (!r_is_objc_ptr(animationClass)) goto fail;

    for (int i = 0; i < 4; ++i) {
        uint64_t rawAnimation = r_msg2(animationClass,
                                       "animationWithKeyPath:",
                                       keyPaths[i], 0, 0, 0);
        if (!r_last_call_ok() || !r_is_objc_ptr(rawAnimation)) goto fail;
        uint64_t animation = NACRetainRemote(rawAnimation);
        if (!r_is_objc_ptr(animation)) goto fail;

        uint64_t values = NACNewDictionary();
        if (!r_is_objc_ptr(values)) {
            NACRelease(animation);
            goto fail;
        }
        BOOL putOK =
            NACDictionarySetObject(values, animationValues[i],
                                   keys->fromValue) &&
            NACDictionarySetObject(values, animationValues[i],
                                   keys->toValue) &&
            NACDictionarySetObject(values, oneNumber, keys->duration) &&
            NACDictionarySetObject(values, additiveNumber, keys->additive);
        if (!putOK) {
            NACRelease(values);
            NACRelease(animation);
            goto fail;
        }
        r_msg2_main(animation, "setValuesForKeysWithDictionary:",
                    values, 0, 0, 0);
        BOOL configureOK = r_last_main_ok();
        NACRelease(values);
        if (!configureOK) {
            NACRelease(animation);
            goto fail;
        }
        if (!NACArrayAddObject(animations, animation)) {
            NACRelease(animation);
            goto fail;
        }
        NACRelease(animation);
    }

    uint64_t groupClass = r_class("CAAnimationGroup");
    if (!r_is_objc_ptr(groupClass)) goto fail;
    uint64_t rawGroup = r_msg2(groupClass, "animation", 0, 0, 0, 0);
    if (!r_last_call_ok() || !r_is_objc_ptr(rawGroup)) goto fail;
    group = NACRetainRemote(rawGroup);
    if (!r_is_objc_ptr(group)) {
        group = 0;
        goto fail;
    }

    groupDict = NACNewDictionary();
    if (!r_is_objc_ptr(groupDict)) goto fail;
    BOOL groupPutOK =
        NACDictionarySetObject(groupDict, animations, keys->animations) &&
        NACDictionarySetObject(groupDict, oneNumber, keys->duration) &&
        NACDictionarySetObject(groupDict, zeroNumber, keys->speed) &&
        NACDictionarySetObject(groupDict, halfNumber, keys->timeOffset) &&
        NACDictionarySetObject(groupDict, zeroNumber,
                               keys->removedOnCompletion) &&
        NACDictionarySetObject(groupDict, keys->both, keys->fillMode);
    if (!groupPutOK) goto fail;

    r_msg2_main(group, "setValuesForKeysWithDictionary:",
                groupDict, 0, 0, 0);
    if (!r_last_main_ok()) goto fail;

    NACRelease(groupDict);
    NACRelease(halfNumber);
    NACRelease(additiveNumber);
    NACRelease(oneNumber);
    NACRelease(radiusNumber);
    NACRelease(opacityNumber);
    NACRelease(zeroNumber);
    NACRelease(animations);
    return group;

fail:
    if (r_is_objc_ptr(groupDict)) NACRelease(groupDict);
    if (r_is_objc_ptr(group)) NACRelease(group);
    if (r_is_objc_ptr(halfNumber)) NACRelease(halfNumber);
    if (r_is_objc_ptr(additiveNumber)) NACRelease(additiveNumber);
    if (r_is_objc_ptr(oneNumber)) NACRelease(oneNumber);
    if (r_is_objc_ptr(radiusNumber)) NACRelease(radiusNumber);
    if (r_is_objc_ptr(opacityNumber)) NACRelease(opacityNumber);
    if (r_is_objc_ptr(zeroNumber)) NACRelease(zeroNumber);
    if (r_is_objc_ptr(animations)) NACRelease(animations);
    return 0;
}

static BOOL NACGlowAttachPresentation(uint64_t layer, uint64_t group,
                                      const NACGlowKeySet *keys)
{
    if (!r_is_objc_ptr(layer) || !r_is_objc_ptr(group) || !keys ||
        !r_is_objc_ptr(keys->animKey)) {
        return NO;
    }
    r_msg2_main(layer, "addAnimation:forKey:",
                group, keys->animKey, 0, 0);
    if (!r_last_main_ok()) return NO;
    uint64_t actual = r_msg2_main(layer, "animationForKey:",
                                  keys->animKey, 0, 0, 0);
    if (!r_last_main_ok() || !r_is_objc_ptr(actual)) return NO;

    uint64_t actualArray = r_msg2(actual, "animations", 0, 0, 0, 0);
    if (!r_last_call_ok() || !r_is_objc_ptr(actualArray)) return NO;
    uint64_t actualCount = r_msg2(actualArray, "count", 0, 0, 0, 0);
    if (!r_last_call_ok() || actualCount != 4) return NO;

    uint64_t expectedArray = r_msg2(group, "animations", 0, 0, 0, 0);
    if (!r_last_call_ok() || !r_is_objc_ptr(expectedArray)) return NO;
    uint64_t expectedCount = r_msg2(expectedArray, "count", 0, 0, 0, 0);
    if (!r_last_call_ok() || expectedCount != 4) return NO;

    static const char *const valueSelectors[4] = {
        "fromValue", "toValue", "speed", "timeOffset"
    };
    for (int i = 0; i < 4; ++i) {
        uint64_t actualAnimation = r_msg2(actualArray, "objectAtIndex:",
                                          (uint64_t)i, 0, 0, 0);
        if (!r_last_call_ok() || !r_is_objc_ptr(actualAnimation)) return NO;
        uint64_t expectedAnimation = r_msg2(expectedArray, "objectAtIndex:",
                                            (uint64_t)i, 0, 0, 0);
        if (!r_last_call_ok() || !r_is_objc_ptr(expectedAnimation)) return NO;

        uint64_t actualKeyPath = r_msg2(actualAnimation, "keyPath",
                                        0, 0, 0, 0);
        if (!r_last_call_ok() || !r_is_objc_ptr(actualKeyPath)) return NO;
        uint64_t expectedKeyPath = r_msg2(expectedAnimation, "keyPath",
                                          0, 0, 0, 0);
        if (!r_last_call_ok() || !r_is_objc_ptr(expectedKeyPath)) return NO;
        uint64_t keyPathEqual = r_msg2(actualKeyPath, "isEqualToString:",
                                       expectedKeyPath, 0, 0, 0);
        if (!r_last_call_ok() || !(keyPathEqual & 0xff)) return NO;

        uint64_t actualAdditive = r_msg2(actualAnimation, "isAdditive",
                                         0, 0, 0, 0);
        if (!r_last_call_ok()) return NO;
        uint64_t expectedAdditive = r_msg2(expectedAnimation, "isAdditive",
                                           0, 0, 0, 0);
        if (!r_last_call_ok()) return NO;
        if ((actualAdditive != 0) != (expectedAdditive != 0)) return NO;

        for (int j = 0; j < 4; ++j) {
            uint64_t av = r_msg2(actualAnimation, valueSelectors[j],
                                 0, 0, 0, 0);
            if (!r_last_call_ok() || !r_is_objc_ptr(av)) return NO;
            uint64_t bv = r_msg2(expectedAnimation, valueSelectors[j],
                                 0, 0, 0, 0);
            if (!r_last_call_ok() || !r_is_objc_ptr(bv)) return NO;
            uint64_t equal = r_msg2(av, "isEqual:", bv, 0, 0, 0);
            if (!r_last_call_ok() || !(equal & 0xff)) return NO;
        }
    }

    uint64_t timing = NACGlowMainDictionary(actual, keys->timingKeys, NULL);
    if (!r_is_objc_ptr(timing)) return NO;
    const uint64_t timingKeys[4] = {
        keys->speed, keys->timeOffset, keys->duration,
        keys->removedOnCompletion
    };
    const double expectedTiming[4] = {0.0, 0.5, 1.0, 0.0};
    for (int i = 0; i < 4; ++i) {
        BOOL getOK = NO;
        uint64_t actualValue = NACGlowDictValue(timing, timingKeys[i],
                                                0, &getOK);
        if (!getOK || !r_is_objc_ptr(actualValue)) return NO;
        uint64_t expectedValue = NACNewDecimalNumber(expectedTiming[i]);
        if (!r_is_objc_ptr(expectedValue)) return NO;
        uint64_t comparison = r_msg2(actualValue, "compare:",
                                     expectedValue, 0, 0, 0);
        BOOL compareOK = r_last_call_ok() && comparison == 0;
        NACRelease(expectedValue);
        if (!compareOK) return NO;
    }
    return YES;
}

static BOOL NACGlowRestorePresentation(uint64_t layer,
                                       uint64_t savedAnimation,
                                       const NACGlowKeySet *keys)
{
    if (!r_is_objc_ptr(layer) || !keys ||
        !r_is_objc_ptr(keys->animKey)) {
        return NO;
    }
    if (r_is_objc_ptr(savedAnimation)) {
        r_msg2_main(layer, "addAnimation:forKey:",
                    savedAnimation, keys->animKey, 0, 0);
    } else {
        r_msg2_main(layer, "removeAnimationForKey:",
                    keys->animKey, 0, 0, 0);
    }
    if (!r_last_main_ok()) return NO;
    uint64_t present = r_msg2_main(layer, "animationForKey:",
                                   keys->animKey, 0, 0, 0);
    if (!r_last_main_ok()) return NO;
    BOOL oldPresent = r_is_objc_ptr(savedAnimation);
    BOOL newPresent = r_is_objc_ptr(present);
    return oldPresent == newPresent;
}

static void NACGlowReleaseEntries(NACGlowEntry *entries, int count)
{
    if (!entries) return;
    for (int i = 0; i < count; ++i) {
        if (entries[i].baselineOwned &&
            r_is_objc_ptr(entries[i].baseline)) {
            NACRelease(entries[i].baseline);
            entries[i].baselineOwned = NO;
        }
    }
}

static BOOL NACIslandGlowApplyNative(BOOL applyMode,
                                     BOOL keepVisible,
                                     double red, double green, double blue,
                                     double radius, double opacity,
                                     NSString **message)
{
    if (!isfinite(red) || !isfinite(green) || !isfinite(blue) ||
        !isfinite(radius) || !isfinite(opacity) ||
        red < 0.0 || red > 1.0 || green < 0.0 || green > 1.0 ||
        blue < 0.0 || blue > 1.0 || radius < 0.0 || radius > 50.0 ||
        opacity < 0.0 || opacity > 1.0) {
        if (message) *message =
            @"Свечение острова -> ошибка [INVALID_PARAMETERS]";
        return NO;
    }

    NACGlowKeySet keys;
    NACGlowEntry entries[8];
    memset(entries, 0, sizeof(entries));
    int entryCount = 0;

    const char *failure = NULL;
    BOOL rollbackVerified = YES;
    BOOL attemptedAny = NO;
    int attempted = 0;

    uint64_t originalKey = 0;
    uint64_t nullObject = 0;
    uint64_t targetDict = 0;
    uint64_t zeroOffset = 0;
    uint64_t frozenGroup = 0;
    uint64_t radiusNumber = 0;
    uint64_t opacityNumber = 0;

    if (!NACGlowKeySetInit(&keys)) {
        if (message) *message =
            @"Свечение острова -> ошибка [NO_REMOTECALL]";
        return NO;
    }

    originalKey = r_sel(kNACNativeShadowKey);
    uint64_t nullClass = r_class("NSNull");
    if (!r_is_objc_ptr(originalKey) || !r_is_objc_ptr(nullClass)) {
        failure = "NO_REMOTECALL";
        goto finished;
    }
    nullObject = r_msg2(nullClass, "null", 0, 0, 0, 0);
    if (!r_last_call_ok() || !r_is_objc_ptr(nullObject)) {
        failure = "NO_REMOTECALL";
        goto finished;
    }

    uint64_t containerClass = r_class("SBSystemApertureContainerView");
    uint64_t windowClass = r_class("SBSystemApertureWindow");
    uint64_t ivarName = r_alloc_str("_shadowView");
    uint64_t ivar = 0;
    BOOL ivarOK = NO;
    if (r_is_objc_ptr(containerClass) && ivarName) {
        ivar = r_dlsym_call(R_TIMEOUT, "class_getInstanceVariable",
                            containerClass, ivarName,
                            0, 0, 0, 0, 0, 0);
        ivarOK = r_last_call_ok();
    }
    if (ivarName) r_free(ivarName);
    if (!r_is_objc_ptr(containerClass) || !r_is_objc_ptr(windowClass) ||
        !ivar || !ivarOK) {
        failure = "NO_NATIVE_SHADOW_IVAR";
        goto finished;
    }

    uint64_t nsThreadClass = r_class("NSThread");
    if (!r_is_objc_ptr(nsThreadClass)) {
        failure = "MAIN_BRIDGE";
        goto finished;
    }
    uint64_t currentThread = r_msg2_main(nsThreadClass, "currentThread",
                                         0, 0, 0, 0);
    BOOL currentThreadOK = r_last_main_ok();
    uint64_t mainThread = r_msg2_main(nsThreadClass, "mainThread",
                                      0, 0, 0, 0);
    BOOL mainThreadOK = r_last_main_ok();
    if (!currentThreadOK || !mainThreadOK ||
        !r_is_objc_ptr(currentThread) || currentThread != mainThread) {
        failure = "MAIN_BRIDGE";
        goto finished;
    }

    uint64_t appClass = r_class("UIApplication");
    if (!r_is_objc_ptr(appClass)) {
        failure = "WINDOW_LIST";
        goto finished;
    }
    uint64_t app = r_msg2_main(appClass, "sharedApplication", 0, 0, 0, 0);
    if (!r_last_main_ok() || !r_is_objc_ptr(app)) {
        failure = "WINDOW_LIST";
        goto finished;
    }
    uint64_t windows = r_msg2_main(app, "windows", 0, 0, 0, 0);
    if (!r_last_main_ok() || !r_is_objc_ptr(windows)) {
        failure = "WINDOW_LIST";
        goto finished;
    }
    uint64_t windowCount = r_msg2_main(windows, "count", 0, 0, 0, 0);
    if (!r_last_main_ok() || windowCount > 64) {
        failure = "WINDOW_LIST";
        goto finished;
    }

    uint64_t queue[256];
    memset(queue, 0, sizeof(queue));
    int tail = 0;
    for (uint64_t i = 0; i < windowCount; ++i) {
        uint64_t window = r_msg2(windows, "objectAtIndex:", i, 0, 0, 0);
        if (!r_last_call_ok()) {
            failure = "WINDOW_LIST";
            goto finished;
        }
        if (!r_is_objc_ptr(window)) continue;
        uint64_t isWindow = r_msg2(window, "isKindOfClass:",
                                   windowClass, 0, 0, 0);
        if (!r_last_call_ok()) {
            failure = "WINDOW_LIST";
            goto finished;
        }
        if ((isWindow & 0xff) && tail < 256) queue[tail++] = window;
    }
    if (tail == 0) {
        if (applyMode) {
            failure = "NO_VISIBLE_NATIVE_SHADOW";
        } else if (message) {
            *message =
                @"Свечение острова: сохранённых изменений не найдено.";
        }
        goto finished;
    }

    double timeout = 20.0;
    uint64_t dateClass = r_class("NSDate");
    if (!r_is_objc_ptr(dateClass)) {
        failure = "TREE_TIME_LIMIT";
        goto finished;
    }
    uint64_t deadline = r_msg2_main_raw(dateClass,
                                        "dateWithTimeIntervalSinceNow:",
                                        &timeout, sizeof(timeout),
                                        NULL, 0, NULL, 0, NULL, 0);
    if (!r_last_main_ok() || !r_is_objc_ptr(deadline)) {
        failure = "TREE_TIME_LIMIT";
        goto finished;
    }

    int head = 0;
    while (head < tail) {
        uint64_t remainingBits = r_msg2_main_raw(deadline,
                                                 "timeIntervalSinceNow",
                                                 NULL, 0, NULL, 0,
                                                 NULL, 0, NULL, 0);
        if (!r_last_main_ok()) {
            failure = "TREE_TIME_LIMIT";
            goto finished;
        }
        double remaining = 0.0;
        memcpy(&remaining, &remainingBits, sizeof(remaining));
        if (!(remaining > 0.0)) {
            failure = "TREE_TIME_LIMIT";
            goto finished;
        }

        uint64_t view = queue[head++];
        if (!r_is_objc_ptr(view)) continue;

        BOOL viewSnapshotOK = NO;
        uint64_t viewSnapshot = NACGlowMainDictionary(view, keys.viewKeys,
                                                      &viewSnapshotOK);
        if (!viewSnapshotOK || !r_is_objc_ptr(viewSnapshot)) {
            failure = "VIEW_SNAPSHOT";
            goto finished;
        }

        uint64_t isContainer = r_msg2(view, "isKindOfClass:",
                                      containerClass, 0, 0, 0);
        if (!r_last_call_ok()) {
            failure = "NO_REMOTECALL";
            goto finished;
        }
        if (isContainer & 0xff) {
            uint64_t containerSnapshot = 0;
            BOOL containerOK = NO;
            containerSnapshot = NACGlowMainDictionary(view,
                                                      keys.containerKeys,
                                                      &containerOK);
            (void)containerOK;

            BOOL shadowViewOK = NO;
            uint64_t shadowView = NACGlowDictValue(containerSnapshot,
                                                   keys.shadowView,
                                                   nullObject,
                                                   &shadowViewOK);
            (void)shadowViewOK;
            uint64_t layer = 0;
            if (r_is_objc_ptr(shadowView)) {
                layer = r_msg2_main(shadowView, "layer", 0, 0, 0, 0);
                if (!r_last_main_ok()) layer = 0;
            }
            if (!r_is_objc_ptr(layer)) {
                failure = "NATIVE_SHADOW_UNAVAILABLE";
                goto finished;
            }

            BOOL duplicate = NO;
            for (int i = 0; i < entryCount; ++i) {
                if (entries[i].layer == layer) {
                    duplicate = YES;
                    break;
                }
            }
            if (!duplicate) {
                if (entryCount > 7) {
                    failure = "TARGET_LIMIT";
                    goto finished;
                }

                BOOL associatedOK = NO;
                uint64_t original = NACGetAssociated(layer, originalKey,
                                                     &associatedOK);
                if (!associatedOK) {
                    failure = "NO_REMOTECALL";
                    goto finished;
                }

                if (applyMode || r_is_objc_ptr(original)) {
                    BOOL beforeOK = NO;
                    uint64_t before = NACGlowMainDictionary(layer,
                                                            keys.shadowKeys,
                                                            &beforeOK);
                    if (!beforeOK || !r_is_objc_ptr(before)) {
                        failure = "SHADOW_SNAPSHOT";
                        goto finished;
                    }

                    BOOL baselineOwned = NO;
                    if (applyMode && r_is_objc_ptr(original)) {
                        BOOL offsetOK = NO;
                        uint64_t originalOffset =
                            NACGlowDictValue(original, keys.shadowOffset,
                                             nullObject, &offsetOK);
                        if (!offsetOK) {
                            failure = "NO_REMOTECALL";
                            goto finished;
                        }
                        if (!originalOffset) {
                            uint64_t dictClass =
                                r_class("NSMutableDictionary");
                            if (!r_is_objc_ptr(dictClass)) {
                                failure = "SHADOW_BASELINE";
                                goto finished;
                            }
                            uint64_t copyRaw = r_msg2(
                                dictClass, "dictionaryWithDictionary:",
                                original, 0, 0, 0);
                            if (!r_last_call_ok() ||
                                !r_is_objc_ptr(copyRaw)) {
                                failure = "SHADOW_BASELINE";
                                goto finished;
                            }
                            uint64_t copy = NACRetainRemote(copyRaw);
                            if (!r_is_objc_ptr(copy)) {
                                failure = "SHADOW_BASELINE";
                                goto finished;
                            }
                            BOOL currentOffsetOK = NO;
                            uint64_t currentOffset =
                                NACGlowDictValue(before, keys.shadowOffset,
                                                 nullObject,
                                                 &currentOffsetOK);
                            if (!currentOffsetOK ||
                                !r_is_objc_ptr(currentOffset)) {
                                NACRelease(copy);
                                failure = "SHADOW_BASELINE";
                                goto finished;
                            }
                            if (!NACDictionarySetObject(copy,
                                                        currentOffset,
                                                        keys.shadowOffset)) {
                                NACRelease(copy);
                                failure = "SHADOW_BASELINE";
                                goto finished;
                            }
                            original = copy;
                            baselineOwned = YES;
                        }
                    }

                    uint64_t oldAnimation = r_msg2_main(layer,
                                                        "animationForKey:",
                                                        keys.animKey,
                                                        0, 0, 0);
                    if (!r_last_main_ok()) {
                        if (baselineOwned) NACRelease(original);
                        failure = "NO_REMOTECALL";
                        goto finished;
                    }

                    NACGlowEntry *entry = &entries[entryCount++];
                    entry->layer = layer;
                    entry->before = before;
                    entry->animation = oldAnimation;
                    if (applyMode) {
                        if (r_is_objc_ptr(original)) {
                            entry->baseline = original;
                            entry->createdBaseline = NO;
                            entry->baselineOwned = baselineOwned;
                        } else {
                            entry->baseline = before;
                            entry->createdBaseline = YES;
                            entry->baselineOwned = NO;
                        }
                    } else {
                        entry->baseline = original;
                        entry->createdBaseline = NO;
                        entry->baselineOwned = NO;
                    }
                }
            }
        }

        BOOL subviewsOK = NO;
        uint64_t subviews = NACGlowDictValue(viewSnapshot, keys.subviews,
                                             nullObject, &subviewsOK);
        if (!subviewsOK) {
            failure = "NO_REMOTECALL";
            goto finished;
        }
        uint64_t childCount = 0;
        if (r_is_objc_ptr(subviews)) {
            childCount = r_msg2(subviews, "count", 0, 0, 0, 0);
            if (!r_last_call_ok()) {
                failure = "NO_REMOTECALL";
                goto finished;
            }
        }
        if (childCount > 256 || (uint64_t)tail + childCount > 256) {
            failure = "TREE_LIMIT";
            goto finished;
        }
        for (uint64_t i = 0; i < childCount; ++i) {
            uint64_t child = r_msg2(subviews, "objectAtIndex:",
                                    i, 0, 0, 0);
            if (!r_last_call_ok()) {
                failure = "NO_REMOTECALL";
                goto finished;
            }
            if (r_is_objc_ptr(child) && tail < 256) {
                queue[tail++] = child;
            }
        }
    }

    if (entryCount == 0) {
        if (applyMode) {
            failure = "NO_VISIBLE_NATIVE_SHADOW";
        } else if (message) {
            *message =
                @"Свечение острова: сохранённых изменений не найдено.";
        }
        goto finished;
    }

    if (applyMode) {
        if (!NACMakeZeroOffsetValue(&zeroOffset) ||
            !r_is_objc_ptr(zeroOffset)) {
            failure = "OFFSET_PARAMETERS";
            goto finished;
        }
        uint64_t cgColor = NACGlowColor(red, green, blue);
        if (!r_is_objc_ptr(cgColor)) {
            failure = "COLOR_PARAMETERS";
            goto finished;
        }
        targetDict = NACNewDictionary();
        radiusNumber = NACNewDecimalNumber(radius);
        opacityNumber = NACNewDecimalNumber(keepVisible ? 0.0 : opacity);
        if (!r_is_objc_ptr(targetDict) ||
            !r_is_objc_ptr(radiusNumber) ||
            !r_is_objc_ptr(opacityNumber)) {
            failure = "COLOR_PARAMETERS";
            goto finished;
        }
        if (!NACDictionarySetObject(targetDict, cgColor,
                                    keys.shadowColor) ||
            !NACDictionarySetObject(targetDict, zeroOffset,
                                    keys.shadowOffset) ||
            !NACDictionarySetObject(targetDict, radiusNumber,
                                    keys.shadowRadius) ||
            !NACDictionarySetObject(targetDict, opacityNumber,
                                    keys.shadowOpacity)) {
            failure = "COLOR_PARAMETERS";
            goto finished;
        }
        if (keepVisible) {
            frozenGroup = NACGlowFrozenGroup(&keys, radius, opacity,
                                             zeroOffset);
            if (!r_is_objc_ptr(frozenGroup)) {
                failure = "PRESENTATION_CONFIG";
                goto finished;
            }
        }
    }

    for (int i = 0; i < entryCount; ++i) {
        NACGlowEntry *entry = &entries[i];
        attempted = i + 1;
        attemptedAny = YES;

        if (applyMode) {
            if (!NACSetAssociated(entry->layer, originalKey,
                                  entry->baseline)) {
                failure = "PARAMETER_VERIFICATION";
                break;
            }
            r_msg2_main(entry->layer,
                        "setValuesForKeysWithDictionary:",
                        targetDict, 0, 0, 0);
            if (!r_last_main_ok()) {
                failure = "PARAMETER_VERIFICATION";
                break;
            }
            BOOL presentationOK = keepVisible ?
                NACGlowAttachPresentation(entry->layer, frozenGroup, &keys) :
                NACGlowRestorePresentation(entry->layer, 0, &keys);
            if (!presentationOK) {
                failure = "PARAMETER_VERIFICATION";
                break;
            }
            BOOL readbackOK = NO;
            uint64_t readback = NACGlowMainDictionary(entry->layer,
                                                      keys.shadowKeys,
                                                      &readbackOK);
            if (!readbackOK ||
                !NACGlowNativeEqual(readback, targetDict, YES,
                                    &keys, nullObject)) {
                failure = "PARAMETER_VERIFICATION";
                break;
            }
        } else {
            r_msg2_main(entry->layer,
                        "setValuesForKeysWithDictionary:",
                        entry->baseline, 0, 0, 0);
            if (!r_last_main_ok()) {
                failure = "PARAMETER_VERIFICATION";
                break;
            }
            if (!NACGlowRestorePresentation(entry->layer,
                                            entry->animation, &keys)) {
                failure = "PARAMETER_VERIFICATION";
                break;
            }
            BOOL readbackOK = NO;
            uint64_t readback = NACGlowMainDictionary(entry->layer,
                                                      keys.shadowKeys,
                                                      &readbackOK);
            if (!readbackOK ||
                !NACGlowNativeEqual(readback, entry->baseline, NO,
                                    &keys, nullObject)) {
                failure = "PARAMETER_VERIFICATION";
                break;
            }
        }
    }

    if (failure && attemptedAny) {
        rollbackVerified = YES;
        for (int i = 0; i < attempted; ++i) {
            NACGlowEntry *entry = &entries[i];
            BOOL entryOK = YES;
            r_msg2_main(entry->layer,
                        "setValuesForKeysWithDictionary:",
                        entry->before, 0, 0, 0);
            if (!r_last_main_ok()) entryOK = NO;
            BOOL readbackOK = NO;
            uint64_t readback = NACGlowMainDictionary(entry->layer,
                                                      keys.shadowKeys,
                                                      &readbackOK);
            if (!readbackOK ||
                !NACGlowNativeEqual(readback, entry->before, NO,
                                    &keys, nullObject)) {
                entryOK = NO;
            }
            if (!NACGlowRestorePresentation(entry->layer,
                                            entry->animation, &keys)) {
                entryOK = NO;
            }
            if (applyMode && entryOK && entry->createdBaseline) {
                NACSetAssociated(entry->layer, originalKey, 0);
            }
            rollbackVerified = rollbackVerified && entryOK;
        }
        goto finished;
    }

    if (applyMode) {
        if (message) {
            *message = [NSString stringWithFormat:
                @"Свечение острова: настроено (слоёв: %d); параметры проверены. %@",
                entryCount,
                keepVisible ?
                    @"Пульсация закреплена в презентации, смещение тени центрировано." :
                    @"Удержание презентации отключено; видимостью и интенсивностью управляет iOS."];
        }
    } else {
        for (int i = 0; i < entryCount; ++i) {
            NACSetAssociated(entries[i].layer, originalKey, 0);
        }
        if (message) {
            *message = [NSString stringWithFormat:
                @"Свечение острова восстановлено (слоёв: %d); исходные параметры проверены.",
                entryCount];
        }
    }
    goto finished;

finished:
    if (failure && message) {
        if (attemptedAny) {
            *message = [NSString stringWithFormat:
                @"Свечение острова -> ошибка [%@] rollbackVerified=%d",
                [NSString stringWithUTF8String:failure],
                rollbackVerified ? 1 : 0];
        } else if (strcmp(failure, "NO_VISIBLE_NATIVE_SHADOW") == 0) {
            *message =
                @"Свечение острова -> ошибка [NO_VISIBLE_NATIVE_SHADOW]: запустите музыку или таймер, откройте Dynamic Island и повторите.";
        } else {
            *message = [NSString stringWithFormat:
                @"Свечение острова -> ошибка [%@]",
                [NSString stringWithUTF8String:failure]];
        }
    }

    if (r_is_objc_ptr(frozenGroup)) NACRelease(frozenGroup);
    if (r_is_objc_ptr(targetDict)) NACRelease(targetDict);
    if (r_is_objc_ptr(opacityNumber)) NACRelease(opacityNumber);
    if (r_is_objc_ptr(radiusNumber)) NACRelease(radiusNumber);
    if (r_is_objc_ptr(zeroOffset)) NACRelease(zeroOffset);
    NACGlowReleaseEntries(entries, entryCount);
    NACGlowKeySetRelease(&keys);
    return failure == NULL;
}

BOOL NacreApplyIslandGlow(BOOL enabled, NSInteger color, double strength,
                          BOOL animated, NSString **message)
{
    if (!enabled) return NacreRestoreIslandGlow(message);
    if (!isfinite(strength)) strength = 0.5;
    if (strength < 0.0) strength = 0.0;
    if (strength > 1.0) strength = 1.0;
    double r = 1.0, g = 1.0, b = 1.0;
    if (!NACColorComponents(color, &r, &g, &b)) {
        if (message) *message =
            @"Свечение острова -> ошибка [INVALID_PARAMETERS]: неизвестный цвет.";
        return NO;
    }
    ch_logf("[NACRE] IslandGlow apply color=%ld strength=%.2f animated=%d\n",
            (long)color, strength, animated ? 1 : 0);
    double radius = 4.0 + 24.0 * strength;
    double opacity = 0.20 + 0.75 * strength;
    return NACIslandGlowApplyNative(YES, animated ? YES : NO,
                                    r, g, b, radius, opacity, message);
}

BOOL NacreRestoreIslandGlow(NSString **message)
{
    ch_logf("[NACRE] IslandGlow restore\n");
    return NACIslandGlowApplyNative(NO, NO, 1.0, 1.0, 1.0,
                                    0.0, 0.0, message);
}


/* =========================================================================
 * Gravity (Cyanide Home port, AGPL-3.0, see CyanideHome/NOTICE)
 * ========================================================================= */

BOOL NacreApplyGravity(BOOL enabled, double strength, double bounce,
                       BOOL tilt, NSString **message)
{
    if (!enabled) return NacreRestoreGravity(message);
    if (!isfinite(strength)) strength = 0.5;
    if (!isfinite(bounce)) bounce = 0.35;
    if (strength < 0.0) strength = 0.0;
    if (strength > 1.0) strength = 1.0;
    if (bounce < 0.0) bounce = 0.0;
    if (bounce > 1.0) bounce = 1.0;

    double magnitude = 0.2 + 1.6 * strength;
    double elasticity = 0.1 + 0.6 * bounce;
    ch_logf("[NACRE] Gravity apply strength=%.2f bounce=%.2f tilt=%d "
            "(magnitude=%.2f elasticity=%.2f)\n",
            strength, bounce, tilt ? 1 : 0, magnitude, elasticity);
    bool ok = ch_gravity_apply_ex(false, tilt, magnitude, elasticity,
                                  0.55, 0.5, 0.5, 1.0);
    if (message) {
        *message = ok ?
            @"Gravity запущена: физика значков активна." :
            @"Gravity: не удалось запустить физику (SpringBoard недоступен).";
    }
    return ok ? YES : NO;
}

BOOL NacreRestoreGravity(NSString **message)
{
    ch_logf("[NACRE] Gravity restore\n");
    bool ok = ch_gravity_stop();
    if (message) {
        *message = ok ?
            @"Gravity остановлена, значки восстановлены." :
            @"Gravity не активна (SBIconController отсутствует).";
    }
    /* ch_gravity_stop_inner returns false when SBIconController is absent;
     * in that case Gravity cannot be running, so restoration is a no-op. */
    return YES;
}
