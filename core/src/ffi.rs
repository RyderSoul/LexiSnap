use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::PathBuf;
use std::sync::Mutex;

use serde::{Deserialize, Serialize};

use crate::ai::SseParser;
use crate::engine::LexiSnapEngine;
use crate::models::{AIMode, AppSettings};

pub struct LexiSnapEngineHandle {
    inner: LexiSnapEngine,
}

pub struct LexiSnapSseParserHandle {
    inner: Mutex<SseParser>,
}

#[derive(Serialize)]
struct FfiEnvelope<T: Serialize> {
    ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    data: Option<T>,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<String>,
}

fn ok_json<T: Serialize>(data: T) -> *mut c_char {
    let payload = serde_json::to_string(&FfiEnvelope {
        ok: true,
        data: Some(data),
        error: None,
    })
    .unwrap_or_else(|_| "{\"ok\":false,\"error\":\"serialization failed\"}".to_string());
    to_c_string(payload)
}

fn err_json(msg: impl Into<String>) -> *mut c_char {
    let payload = serde_json::to_string(&FfiEnvelope::<()> {
        ok: false,
        data: None,
        error: Some(msg.into()),
    })
    .unwrap_or_else(|_| "{\"ok\":false,\"error\":\"serialization failed\"}".to_string());
    to_c_string(payload)
}

fn to_c_string(s: String) -> *mut c_char {
    CString::new(s)
        .unwrap_or_else(|_| CString::new("{\"ok\":false,\"error\":\"interior nul byte\"}").unwrap())
        .into_raw()
}

unsafe fn from_c_str<'a>(ptr: *const c_char) -> Option<&'a str> {
    if ptr.is_null() {
        return None;
    }
    CStr::from_ptr(ptr).to_str().ok()
}

#[no_mangle]
pub unsafe extern "C" fn lexisnap_engine_new(
    data_dir: *const c_char,
    bundled_sample_db: *const c_char,
) -> *mut LexiSnapEngineHandle {
    let result = catch_unwind(|| {
        let Some(data_dir_str) = from_c_str(data_dir).filter(|s| !s.trim().is_empty()) else {
            return std::ptr::null_mut();
        };
        let sample = from_c_str(bundled_sample_db)
            .filter(|s| !s.trim().is_empty())
            .map(PathBuf::from);
        Box::into_raw(Box::new(LexiSnapEngineHandle {
            inner: LexiSnapEngine::new(data_dir_str, sample),
        }))
    });
    result.unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub unsafe extern "C" fn lexisnap_engine_free(handle: *mut LexiSnapEngineHandle) {
    if !handle.is_null() {
        let _ = catch_unwind(AssertUnwindSafe(|| {
            drop(Box::from_raw(handle));
        }));
    }
}

#[no_mangle]
pub unsafe extern "C" fn lexisnap_string_free(ptr: *mut c_char) {
    if !ptr.is_null() {
        let _ = catch_unwind(AssertUnwindSafe(|| {
            drop(CString::from_raw(ptr));
        }));
    }
}

#[no_mangle]
pub unsafe extern "C" fn lexisnap_lookup_local(
    handle: *mut LexiSnapEngineHandle,
    query: *const c_char,
    source_app: *const c_char,
) -> *mut c_char {
    catch_unwind(AssertUnwindSafe(|| {
        let Some(engine) = handle.as_ref().map(|h| &h.inner) else {
            return err_json("Engine handle is null");
        };
        let query_str = from_c_str(query).unwrap_or("");
        let source = from_c_str(source_app)
            .filter(|s| !s.trim().is_empty())
            .map(|s| s.to_string());
        let resp = engine.lookup_local(query_str, source);
        ok_json(resp)
    }))
    .unwrap_or_else(|_| err_json("Panic in lexisnap_lookup_local"))
}

#[no_mangle]
pub unsafe extern "C" fn lexisnap_get_settings(handle: *mut LexiSnapEngineHandle) -> *mut c_char {
    catch_unwind(AssertUnwindSafe(|| {
        let Some(engine) = handle.as_ref().map(|h| &h.inner) else {
            return err_json("Engine handle is null");
        };
        ok_json(engine.get_settings())
    }))
    .unwrap_or_else(|_| err_json("Panic in lexisnap_get_settings"))
}

#[no_mangle]
pub unsafe extern "C" fn lexisnap_save_settings(
    handle: *mut LexiSnapEngineHandle,
    settings_json: *const c_char,
) -> *mut c_char {
    catch_unwind(AssertUnwindSafe(|| {
        let Some(engine) = handle.as_ref().map(|h| &h.inner) else {
            return err_json("Engine handle is null");
        };
        let Some(json_str) = from_c_str(settings_json) else {
            return err_json("Settings JSON is null or invalid UTF-8");
        };
        match serde_json::from_str::<AppSettings>(json_str) {
            Ok(parsed) => match engine.save_settings(parsed) {
                Ok(()) => ok_json(true),
                Err(e) => err_json(e),
            },
            Err(e) => err_json(format!("Invalid settings JSON: {}", e)),
        }
    }))
    .unwrap_or_else(|_| err_json("Panic in lexisnap_save_settings"))
}

#[no_mangle]
pub unsafe extern "C" fn lexisnap_dictionary_status(
    handle: *mut LexiSnapEngineHandle,
) -> *mut c_char {
    catch_unwind(AssertUnwindSafe(|| {
        let Some(engine) = handle.as_ref().map(|h| &h.inner) else {
            return err_json("Engine handle is null");
        };
        ok_json(engine.dictionary_status())
    }))
    .unwrap_or_else(|_| err_json("Panic in lexisnap_dictionary_status"))
}

#[no_mangle]
pub unsafe extern "C" fn lexisnap_vocab_summary(handle: *mut LexiSnapEngineHandle) -> *mut c_char {
    catch_unwind(AssertUnwindSafe(|| {
        let Some(engine) = handle.as_ref().map(|h| &h.inner) else {
            return err_json("Engine handle is null");
        };
        ok_json(engine.vocab_summary())
    }))
    .unwrap_or_else(|_| err_json("Panic in lexisnap_vocab_summary"))
}

#[no_mangle]
pub unsafe extern "C" fn lexisnap_top_history(
    handle: *mut LexiSnapEngineHandle,
    limit: u32,
) -> *mut c_char {
    catch_unwind(AssertUnwindSafe(|| {
        let Some(engine) = handle.as_ref().map(|h| &h.inner) else {
            return err_json("Engine handle is null");
        };
        ok_json(engine.top_history(limit as usize))
    }))
    .unwrap_or_else(|_| err_json("Panic in lexisnap_top_history"))
}

#[derive(Deserialize)]
struct AddInboxPayload {
    date: Option<String>,
    source: String,
    term: String,
    meaning: String,
}

#[no_mangle]
pub unsafe extern "C" fn lexisnap_add_to_vocab_inbox(
    handle: *mut LexiSnapEngineHandle,
    payload_json: *const c_char,
) -> *mut c_char {
    catch_unwind(AssertUnwindSafe(|| {
        let Some(engine) = handle.as_ref().map(|h| &h.inner) else {
            return err_json("Engine handle is null");
        };
        let Some(json_str) = from_c_str(payload_json) else {
            return err_json("Payload JSON is null");
        };
        match serde_json::from_str::<AddInboxPayload>(json_str) {
            Ok(p) => ok_json(engine.add_to_vocab_inbox(
                p.date.as_deref(),
                &p.source,
                &p.term,
                &p.meaning,
            )),
            Err(e) => err_json(format!("Invalid add_to_vocab payload: {}", e)),
        }
    }))
    .unwrap_or_else(|_| err_json("Panic in lexisnap_add_to_vocab_inbox"))
}

#[derive(Deserialize)]
struct BuildAIRequestPayload {
    query: String,
    mode: AIMode,
    context_hint: Option<String>,
    #[serde(default)]
    settings_override: Option<AppSettings>,
}

#[no_mangle]
pub unsafe extern "C" fn lexisnap_build_ai_request(
    handle: *mut LexiSnapEngineHandle,
    payload_json: *const c_char,
) -> *mut c_char {
    catch_unwind(AssertUnwindSafe(|| {
        let Some(engine) = handle.as_ref().map(|h| &h.inner) else {
            return err_json("Engine handle is null");
        };
        let Some(json_str) = from_c_str(payload_json) else {
            return err_json("Payload JSON is null");
        };
        match serde_json::from_str::<BuildAIRequestPayload>(json_str) {
            Ok(p) => {
                let result = match p.settings_override.as_ref() {
                    Some(override_settings) => engine.build_ai_request_with_settings(
                        override_settings,
                        &p.query,
                        p.mode,
                        p.context_hint.as_deref(),
                    ),
                    None => engine.build_ai_request(&p.query, p.mode, p.context_hint.as_deref()),
                };
                match result {
                    Ok(spec) => ok_json(spec),
                    Err(e) => err_json(e),
                }
            }
            Err(e) => err_json(format!("Invalid AI request payload: {}", e)),
        }
    }))
    .unwrap_or_else(|_| err_json("Panic in lexisnap_build_ai_request"))
}

#[no_mangle]
pub extern "C" fn lexisnap_sse_parser_new() -> *mut LexiSnapSseParserHandle {
    let result = catch_unwind(|| {
        Box::into_raw(Box::new(LexiSnapSseParserHandle {
            inner: Mutex::new(SseParser::new()),
        }))
    });
    result.unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub unsafe extern "C" fn lexisnap_sse_parser_feed(
    handle: *mut LexiSnapSseParserHandle,
    chunk: *const c_char,
) -> *mut c_char {
    catch_unwind(AssertUnwindSafe(|| {
        let Some(handle_ref) = handle.as_ref() else {
            return err_json("SSE parser handle is null");
        };
        let bytes = if chunk.is_null() {
            &[][..]
        } else {
            CStr::from_ptr(chunk).to_bytes()
        };
        let Ok(mut parser) = handle_ref.inner.lock() else {
            return err_json("SSE parser lock poisoned");
        };
        ok_json(parser.feed_bytes(bytes))
    }))
    .unwrap_or_else(|_| err_json("Panic in lexisnap_sse_parser_feed"))
}

#[no_mangle]
pub unsafe extern "C" fn lexisnap_sse_parser_feed_bytes(
    handle: *mut LexiSnapSseParserHandle,
    data: *const u8,
    len: usize,
) -> *mut c_char {
    catch_unwind(AssertUnwindSafe(|| {
        let Some(handle_ref) = handle.as_ref() else {
            return err_json("SSE parser handle is null");
        };
        let bytes = if len == 0 {
            &[][..]
        } else if data.is_null() {
            return err_json("SSE byte buffer pointer is null with non-zero length");
        } else {
            std::slice::from_raw_parts(data, len)
        };
        let Ok(mut parser) = handle_ref.inner.lock() else {
            return err_json("SSE parser lock poisoned");
        };
        ok_json(parser.feed_bytes(bytes))
    }))
    .unwrap_or_else(|_| err_json("Panic in lexisnap_sse_parser_feed_bytes"))
}

#[no_mangle]
pub unsafe extern "C" fn lexisnap_sse_parser_finish(
    handle: *mut LexiSnapSseParserHandle,
) -> *mut c_char {
    catch_unwind(AssertUnwindSafe(|| {
        let Some(handle_ref) = handle.as_ref() else {
            return err_json("SSE parser handle is null");
        };
        let Ok(mut parser) = handle_ref.inner.lock() else {
            return err_json("SSE parser lock poisoned");
        };
        ok_json(parser.finish())
    }))
    .unwrap_or_else(|_| err_json("Panic in lexisnap_sse_parser_finish"))
}

#[no_mangle]
pub unsafe extern "C" fn lexisnap_sse_parser_free(handle: *mut LexiSnapSseParserHandle) {
    if !handle.is_null() {
        let _ = catch_unwind(AssertUnwindSafe(|| {
            drop(Box::from_raw(handle));
        }));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::Path;

    #[test]
    fn header_copies_are_byte_identical() {
        let manifest_dir = Path::new(env!("CARGO_MANIFEST_DIR"));
        let core_header = manifest_dir.join("include/lexisnap_core.h");
        let swift_header = manifest_dir
            .parent()
            .unwrap()
            .join("Sources/CLexiSnapCore/include/lexisnap_core.h");

        let core_bytes = std::fs::read(&core_header).expect("core/include/lexisnap_core.h missing");
        let swift_bytes = std::fs::read(&swift_header)
            .expect("Sources/CLexiSnapCore/include/lexisnap_core.h missing");
        assert_eq!(
            core_bytes, swift_bytes,
            "core/include/lexisnap_core.h and Sources/CLexiSnapCore/include/lexisnap_core.h must stay byte-identical"
        );
    }

    #[test]
    fn engine_new_returns_null_on_null_or_invalid_utf8_data_dir() {
        unsafe {
            assert!(lexisnap_engine_new(std::ptr::null(), std::ptr::null()).is_null());
            let invalid_utf8: [u8; 3] = [0xFF, 0xFE, 0x00];
            assert!(lexisnap_engine_new(
                invalid_utf8.as_ptr() as *const c_char,
                std::ptr::null()
            )
            .is_null());
        }
    }

    #[test]
    fn sse_parser_ffi_feed_bytes_handles_utf8_split_and_concurrency() {
        unsafe {
            let handle = lexisnap_sse_parser_new();
            assert!(!handle.is_null());

            let full = "data: {\"choices\":[{\"delta\":{\"content\":\"采纳\"}}]}\n".as_bytes();
            let split_at = full.iter().position(|&b| b == 0xE9).unwrap() + 2;

            let p1 = lexisnap_sse_parser_feed_bytes(handle, full.as_ptr(), split_at);
            let s1 = CStr::from_ptr(p1).to_str().unwrap().to_string();
            lexisnap_string_free(p1);
            assert!(s1.contains("\"data\":[]"));

            let p2 = lexisnap_sse_parser_feed_bytes(
                handle,
                full[split_at..].as_ptr(),
                full.len() - split_at,
            );
            let s2 = CStr::from_ptr(p2).to_str().unwrap().to_string();
            lexisnap_string_free(p2);
            assert!(s2.contains("采纳"));

            // Concurrent calls on the same handle must not race (Mutex-protected)
            let addr = handle as usize;
            let mut threads = Vec::new();
            for i in 0..4 {
                threads.push(std::thread::spawn(move || {
                    let h = addr as *mut LexiSnapSseParserHandle;
                    let line = format!(
                        "data: {{\"choices\":[{{\"delta\":{{\"content\":\"t{}\"}}}}]}}\n",
                        i
                    );
                    let ptr = lexisnap_sse_parser_feed_bytes(h, line.as_ptr(), line.len());
                    let s = CStr::from_ptr(ptr).to_str().unwrap().to_string();
                    lexisnap_string_free(ptr);
                    assert!(s.contains("\"ok\":true"));
                }));
            }
            for t in threads {
                t.join().unwrap();
            }

            lexisnap_sse_parser_free(handle);
        }
    }
}
