#pragma once
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef void (*InkwellCodexCallback)(const char *json);
bool inkwell_codex_start(const char *home, InkwellCodexCallback callback);
bool inkwell_codex_request(const char *request_json);
void inkwell_codex_stop(void);
#ifdef __cplusplus
}
#endif
