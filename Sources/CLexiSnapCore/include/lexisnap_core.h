#ifndef LEXISNAP_CORE_H
#define LEXISNAP_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct LexiSnapEngineHandle LexiSnapEngineHandle;
typedef struct LexiSnapSseParserHandle LexiSnapSseParserHandle;

/* Engine lifecycle */
LexiSnapEngineHandle* lexisnap_engine_new(const char* data_dir, const char* bundled_sample_db);
void lexisnap_engine_free(LexiSnapEngineHandle* handle);

/* Memory management for all JSON strings returned by lexisnap_* functions */
void lexisnap_string_free(char* ptr);

/* Core lookup & learning loop (returns UTF-8 JSON envelope: {"ok":true,"data":...}) */
char* lexisnap_lookup_local(LexiSnapEngineHandle* handle, const char* query, const char* source_app);
char* lexisnap_add_to_vocab_inbox(LexiSnapEngineHandle* handle, const char* payload_json);
char* lexisnap_vocab_summary(LexiSnapEngineHandle* handle);
char* lexisnap_dictionary_status(LexiSnapEngineHandle* handle);
char* lexisnap_top_history(LexiSnapEngineHandle* handle, uint32_t limit);

/* Settings persistence */
char* lexisnap_get_settings(LexiSnapEngineHandle* handle);
char* lexisnap_save_settings(LexiSnapEngineHandle* handle, const char* settings_json);

/* AI protocol builder & incremental SSE parser */
char* lexisnap_build_ai_request(LexiSnapEngineHandle* handle, const char* payload_json);
LexiSnapSseParserHandle* lexisnap_sse_parser_new(void);
char* lexisnap_sse_parser_feed(LexiSnapSseParserHandle* handle, const char* chunk);
char* lexisnap_sse_parser_feed_bytes(LexiSnapSseParserHandle* handle, const uint8_t* data, size_t len);
char* lexisnap_sse_parser_finish(LexiSnapSseParserHandle* handle);
void lexisnap_sse_parser_free(LexiSnapSseParserHandle* handle);

#ifdef __cplusplus
}
#endif

#endif /* LEXISNAP_CORE_H */
