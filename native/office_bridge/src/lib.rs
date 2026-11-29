use std::ffi::{CStr, CString, c_char};
use std::panic::{catch_unwind, AssertUnwindSafe};

#[unsafe(no_mangle)]
pub extern "C" fn docsy_office_abi_version() -> u32 { 1 }

/// Caller must supply a valid NUL-terminated UTF-8 path.
/// Returned string must be released with docsy_office_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn docsy_word_inspect(path: *const c_char) -> *mut c_char {
    let result = catch_unwind(AssertUnwindSafe(|| -> Result<serde_json::Value, String> {
        if path.is_null() { return Err("Missing path".into()); }
        let path = unsafe { CStr::from_ptr(path) }.to_str().map_err(|e| e.to_string())?;
        let meta = std::fs::metadata(path).map_err(|e| e.to_string())?;
        if !meta.is_file() || meta.len() > 32 * 1024 * 1024 {
            return Err("Expected a regular file of at most 32 MiB".into());
        }
        let doc = wordcraft_engine::io::open_path(std::path::Path::new(path))?;
        Ok(serde_json::json!({"words":doc.word_count(),"paragraphs":doc.paragraph_count()}))
    }));
    let value = match result {
        Ok(Ok(data)) => serde_json::json!({"ok":true,"data":data}),
        Ok(Err(error)) => serde_json::json!({"ok":false,"error":error}),
        Err(_) => serde_json::json!({"ok":false,"error":"Native engine failure"}),
    };
    CString::new(value.to_string()).map(CString::into_raw).unwrap_or(std::ptr::null_mut())
}

/// Only release a pointer returned by this library, exactly once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn docsy_office_free(ptr: *mut c_char) {
    if !ptr.is_null() { drop(unsafe { CString::from_raw(ptr) }); }
}

fn initialize_fonts() {
    static INIT: std::sync::Once = std::sync::Once::new();
    INIT.call_once(|| {
        for bytes in [include_bytes!("../../../assets/fonts/Vazirmatn-Regular.ttf").as_slice(),
                      include_bytes!("../../../assets/fonts/Vazirmatn-Bold.ttf").as_slice()] {
            wordcraft_fonts::FontDb::global().add_font(bytes.to_vec());
            deckcraft_fonts::FontDb::global().add_font(bytes.to_vec());
        }
    });
}

fn required<'a>(v: &'a serde_json::Value, key: &str) -> Result<&'a str, String> {
    v[key].as_str().filter(|s| !s.is_empty() && !s.contains('\0'))
        .ok_or_else(|| format!("Missing or invalid {key}"))
}

fn check_source(path: &str) -> Result<(), String> {
    let meta = std::fs::metadata(path).map_err(|e| e.to_string())?;
    if !meta.is_file() || meta.len() > 32 * 1024 * 1024 {
        return Err("Expected a regular file of at most 32 MiB".into());
    }
    Ok(())
}

/// A stateless transaction: load an app-private working copy, apply one bounded operation,
/// then write a separate output. The original file is never modified by this API.
fn transact(v: &serde_json::Value) -> Result<serde_json::Value, String> {
    use serde_json::json;
    initialize_fonts();
    let kind = required(v, "kind")?;
    let action = required(v, "action")?;
    let params = v.get("params").cloned().unwrap_or(json!({}));
    let source = v["source"].as_str();
    if let Some(path) = source { check_source(path)?; }
    let output = v["output"].as_str();
    if source.is_some() && source == output { return Err("Output must be a separate file".into()); }
    match kind {
        "word" => {
            use wordcraft_engine::{doc::{Document, StoryRef}, Session};
            let doc = match source {
                Some(path) => wordcraft_engine::io::open_path(std::path::Path::new(path))?,
                None => Document::from_text(params["text"].as_str().unwrap_or("")),
            };
            let mut s = Session::new(doc);
            match action {
                "inspect" => return Ok(json!({"text":if params["includeText"].as_bool() == Some(false) {None} else {Some(s.doc.plain_text(StoryRef::Body))},"words":s.doc.word_count(),"paragraphs":s.doc.paragraph_count()})),
                "append" => {
                    s.run("caret.docEnd", &json!({})).map_err(|e| e.to_string())?;
                    s.run("edit.pasteText", &params).map_err(|e| e.to_string())?;
                },
                "replace" => { s.run("edit.replaceAll", &params).map_err(|e| e.to_string())?; },
                "create" | "export" => {},
                _ => return Err("Unsupported Word operation".into()),
            }
            let target = required(v, "output")?;
            wordcraft_engine::io::save_path(std::path::Path::new(target), &s.doc)?;
            Ok(json!({"path":target}))
        }
        "sheet" => {
            let mut s = gridcraft_engine::Session::new();
            match source {
                Some(path) => { s.execute_headless("file.open", json!({"path":path})).map_err(|e| e.to_string())?; },
                None => { s.execute_headless("file.new", json!({})).map_err(|e| e.to_string())?; },
            }
            match action {
                "inspect" => s.execute_headless("document.inspect", json!({})).map_err(|e| e.to_string()),
                "cellInfo" => s.execute_headless("cell.get", params).map_err(|e| e.to_string()),
                "read" => {
                    // Never let a viewer request an unbounded used range.
                    let mut p = params;
                    let range = v["params"]["range"].as_str().unwrap_or("A1:H40");
                    let parsed = gridcraft_engine::core::RangeRef::parse(range).ok_or("Invalid range")?;
                    if parsed.count() > 320 { return Err("Read at most 320 cells per page".into()); }
                    p["range"] = json!(range);
                    s.execute_headless("sheet.read", p).map_err(|e| e.to_string())
                },
                "cell" | "create" | "export" => {
                    if action == "cell" { s.execute_headless("cell.set", params.clone()).map_err(|e| e.to_string())?; }
                    let target = required(v, "output")?;
                    if target.ends_with(".csv") {
                        s.execute_headless("file.exportCsv", json!({"path":target,"sheet":params["sheet"].as_u64().unwrap_or(0)})).map_err(|e| e.to_string())?;
                    } else {
                        s.execute_headless("file.saveAs", json!({"path":target})).map_err(|e| e.to_string())?;
                    }
                    Ok(json!({"path":target}))
                },
                _ => Err("Unsupported spreadsheet operation".into()),
            }
        }
        "slides" => {
            let mut s = deckcraft_engine::Session::new();
            match source {
                Some(path) => { s.execute("file.open", &json!({"path":path})).map_err(|e| e.to_string())?; },
                None => { s.execute("file.new", &json!({"blank":true})).map_err(|e| e.to_string())?; },
            }
            match action {
                "inspect" => s.execute("document.inspect", &json!({})).map_err(|e| e.to_string()),
                "shapes" => s.execute("slide.inspect", &params).map_err(|e| e.to_string()),
                "render" => {
                    let size = &s.doc().map_err(|e| e.to_string())?.doc.slide_size;
                    let (w,h) = (size.width,size.height);
                    if !w.is_finite() || !h.is_finite() || w <= 0.0 || h <= 0.0 || w > 32768.0 || h > 32768.0 {
                        return Err("Invalid or oversized slide dimensions".into());
                    }
                    let scale = (1600.0 / w).min(1200.0 / h).min(1.0);
                    s.execute("file.render", &json!({"slide":params["slide"].as_u64().unwrap_or(0),"scale":scale})).map_err(|e| e.to_string())
                },
                "text" | "setText" | "slide" | "create" | "export" => {
                    if action == "text" {
                        s.execute("slide.go", &json!({"index":params["slide"].as_u64().unwrap_or(0)})).map_err(|e| e.to_string())?;
                        s.execute("insert.textBox", &json!({"text":params["text"].as_str().unwrap_or(""),"rect":[48,48,600,100]})).map_err(|e| e.to_string())?;
                    }
                    if action == "setText" {
                        s.execute("slide.go", &json!({"index":params["slide"].as_u64().unwrap_or(0)})).map_err(|e| e.to_string())?;
                        s.execute("text.set", &params).map_err(|e| e.to_string())?;
                    }
                    if action == "slide" { s.execute("slide.new", &params).map_err(|e| e.to_string())?; }
                    let target = required(v, "output")?;
                    s.execute("file.saveAs", &json!({"path":target,"format":if target.ends_with(".pdf") {"pdf"} else {"pptx"}})).map_err(|e| e.to_string())?;
                    Ok(json!({"path":target}))
                },
                _ => Err("Unsupported presentation operation".into()),
            }
        }
        _ => Err("Unsupported Office document type".into()),
    }
}

/// `request` is a valid NUL-terminated UTF-8 JSON string. Free the result once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn docsy_office_request(request: *const c_char) -> *mut c_char {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if request.is_null() { return Err("Missing request".to_string()); }
        let bytes = unsafe { CStr::from_ptr(request) }.to_bytes();
        if bytes.len() > 4 * 1024 * 1024 { return Err("Request exceeds 4 MiB".into()); }
        let v = serde_json::from_slice(bytes).map_err(|e| e.to_string())?;
        transact(&v)
    }));
    let response = match result {
        Ok(Ok(data)) => serde_json::json!({"ok":true,"data":data}),
        Ok(Err(error)) => serde_json::json!({"ok":false,"error":error}),
        Err(_) => serde_json::json!({"ok":false,"error":"Native engine failure"}),
    };
    CString::new(response.to_string()).map(CString::into_raw).unwrap_or(std::ptr::null_mut())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    #[test]
    fn office_files_round_trip_without_touching_sources() {
        let root = std::env::temp_dir().join(format!("docsy-office-{}",std::process::id()));
        std::fs::create_dir_all(&root).unwrap();
        for (kind,ext) in [("word","docx"),("sheet","xlsx"),("slides","pptx")] {
            let file = root.join(format!("created.{ext}"));
            transact(&json!({"kind":kind,"action":"create","output":file,"params":{"text":"سلام Hello"}})).unwrap();
            assert!(std::fs::metadata(&file).unwrap().len() > 0);
            transact(&json!({"kind":kind,"action":"inspect","source":file})).unwrap();
            assert!(transact(&json!({"kind":kind,"action":"export","source":file,"output":file})).is_err());
        }
        let source = root.join("created.docx");
        let output = root.join("edited.docx");
        transact(&json!({"kind":"word","action":"replace","source":source,"output":output,"params":{"text":"Hello","with":"World"}})).unwrap();
        let edited = transact(&json!({"kind":"word","action":"inspect","source":output})).unwrap();
        assert!(edited["text"].as_str().unwrap().contains("World"));
        let original = transact(&json!({"kind":"word","action":"inspect","source":source})).unwrap();
        assert!(original["text"].as_str().unwrap().contains("Hello"));
        let pdf = root.join("preview.pdf");
        transact(&json!({"kind":"word","action":"export","source":output,"output":pdf})).unwrap();
        assert!(std::fs::read(pdf).unwrap().starts_with(b"%PDF"));
        let workbook = root.join("created.xlsx");
        let edited_book = root.join("edited.xlsx");
        transact(&json!({"kind":"sheet","action":"cell","source":workbook,"output":edited_book,"params":{"cell":"A1","input":"=21*2"}})).unwrap();
        let cells = transact(&json!({"kind":"sheet","action":"read","source":edited_book,"params":{"range":"A1:H40","formatted":true}})).unwrap();
        assert_eq!(cells["values"][0][0], "42");
        let deck = root.join("created.pptx");
        let edited_deck = root.join("edited.pptx");
        transact(&json!({"kind":"slides","action":"slide","source":deck,"output":edited_deck,"params":{"title":"سلام","body":"Real offline slide"}})).unwrap();
        let rendered = transact(&json!({"kind":"slides","action":"render","source":edited_deck,"params":{"slide":0}})).unwrap();
        assert!(rendered["png"].as_str().unwrap().starts_with("iVBOR"));
        std::fs::remove_dir_all(root).unwrap();
    }
}
