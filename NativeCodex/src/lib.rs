//! Minimal C boundary around the Apache-licensed Codex in-process runtime.
//! No terminal subprocess, Linux guest, local model or API-key authentication.
use std::ffi::{CStr, CString, c_char};
use std::path::PathBuf;
use std::sync::{Arc, Mutex, OnceLock};
use codex_app_server::in_process::{InProcessServerEvent, InProcessStartArgs};
use codex_app_server_protocol::{ClientInfo, ClientRequest, InitializeCapabilities, InitializeParams, JSONRPCErrorError, RequestId};
use codex_arg0::Arg0DispatchPaths;
use codex_cloud_config::cloud_config_bundle_loader;
use codex_config::LoaderOverrides;
use codex_core::config::ConfigBuilder;
use codex_feedback::CodexFeedback;
use codex_login::AuthManager;
use codex_protocol::protocol::SessionSource;
use serde_json::{Value, json};
use tokio::runtime::Runtime;
use tokio::sync::mpsc;

type Callback = extern "C" fn(*const c_char);
static RUNTIME: OnceLock<Runtime> = OnceLock::new();
static COMMANDS: Mutex<Option<mpsc::Sender<Option<String>>>> = Mutex::new(None);

fn emit(callback: Callback, value: Value) {
    if let Ok(text) = CString::new(value.to_string()) { callback(text.as_ptr()); }
}

async fn run(home: PathBuf, callback: Callback, mut commands: mpsc::Receiver<Option<String>>) -> Result<(), String> {
    let inbox = home.join("Inbox");
    std::fs::create_dir_all(&inbox).map_err(|e| e.to_string())?;
    let mut overrides: Vec<(String, toml::Value)> = [
        "shell_tool", "multi_agent", "apps", "plugins", "hooks", "browser_use", "computer_use", "code_mode_host", "memories",
    ].iter().map(|key| (format!("features.{key}"), false.into())).collect();
    overrides.extend([
        ("forced_login_method".into(), "chatgpt".into()),
        ("cli_auth_credentials_store".into(), "file".into()),
        ("web_search".into(), "disabled".into()),
        ("analytics.enabled".into(), false.into()),
    ]);
    let base = ConfigBuilder::default().codex_home(home.clone()).fallback_cwd(Some(inbox.clone()))
        .cli_overrides(overrides.clone()).build().await.map_err(|e| e.to_string())?;
    let auth = AuthManager::shared_from_config(&base, false).await.map_err(|e| e.to_string())?;
    let cloud = cloud_config_bundle_loader(auth, base.chatgpt_base_url.clone(), home.clone(), base.http_client_factory());
    let config = ConfigBuilder::default().codex_home(home).fallback_cwd(Some(inbox))
        .cli_overrides(overrides.clone()).cloud_config_bundle(cloud.clone()).build().await.unwrap_or(base);
    let mut handle = codex_app_server::in_process::start(InProcessStartArgs {
        arg0_paths: Arg0DispatchPaths::default(), config: Arc::new(config), cli_overrides: overrides,
        loader_overrides: LoaderOverrides::default(), strict_config: false, cloud_config_bundle: cloud,
        feedback: CodexFeedback::new(), log_db: None, state_db: None,
        thread_config_loader: Arc::new(codex_config::NoopThreadConfigLoader),
        environment_manager: Arc::new(codex_exec_server::EnvironmentManager::default_for_tests()),
        config_warnings: Vec::new(), session_source: SessionSource::VSCode,
        enable_codex_api_key_env: false,
        initialize: InitializeParams {
            client_info: ClientInfo { name: "Inkwell".into(), version: "1.0".into(), title: Some("Inkwell question index".into()) },
            capabilities: Some(InitializeCapabilities { experimental_api: true, request_attestation: false, ..Default::default() }),
        }, channel_capacity: 32,
    }).await.map_err(|e| e.to_string())?;
    let sender = handle.sender();
    emit(callback, json!({"nativeReady": true}));
    loop {
        tokio::select! {
            message = commands.recv() => {
                let Some(Some(text)) = message else { break };
                let value: Value = match serde_json::from_str(&text) {
                    Ok(value) => value,
                    Err(_) => { emit(callback, json!({"nativeError": "Invalid native request"})); continue; }
                };
                let id = value.get("id").cloned().unwrap_or(Value::Null);
                let request: ClientRequest = match serde_json::from_value(value) {
                    Ok(request) => request,
                    Err(error) => { emit(callback, json!({"id": id, "error": {"message": error.to_string()}})); continue; }
                };
                let sender = sender.clone();
                tokio::spawn(async move {
                    match sender.request(request).await {
                        Ok(Ok(result)) => emit(callback, json!({"id": id, "result": result})),
                        Ok(Err(error)) => emit(callback, json!({"id": id, "error": error})),
                        Err(error) => emit(callback, json!({"id": id, "error": {"message": error.to_string()}})),
                    }
                });
            }
            event = handle.next_event() => {
                match event {
                    Some(InProcessServerEvent::ServerNotification(notification)) => {
                        if let Ok(value) = serde_json::to_value(notification) { emit(callback, json!({"event": value})); }
                    }
                    Some(InProcessServerEvent::ServerRequest(request)) => {
                        if let Ok(value) = serde_json::to_value(request) {
                            if let Ok(id) = serde_json::from_value::<RequestId>(value["id"].clone()) {
                                let _ = sender.fail_server_request(id, JSONRPCErrorError {
                                    code: -32601, message: "Interactive tools are disabled in Inkwell's classifier".into(), data: None,
                                });
                            }
                        }
                    }
                    Some(InProcessServerEvent::Lagged { .. }) => emit(callback, json!({"nativeError": "The native event stream fell behind. Retry this paper."})),
                    None => break,
                }
            }
        }
    }
    handle.shutdown().await.map_err(|e| e.to_string())
}

/// The callback must remain valid until `nativeStopped`; strings live for the call only.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn inkwell_codex_start(home: *const c_char, callback: Callback) -> bool {
    if home.is_null() { return false; }
    let Ok(home) = unsafe { CStr::from_ptr(home) }.to_str() else { return false; };
    let path = PathBuf::from(home);
    if !path.is_absolute() { return false; }
    let Ok(mut current) = COMMANDS.lock() else { return false; };
    if current.is_some() { return false; }
    let runtime = RUNTIME.get_or_init(|| tokio::runtime::Builder::new_multi_thread().worker_threads(2)
        .max_blocking_threads(4).enable_all().build().expect("native runtime"));
    let (tx, rx) = mpsc::channel(16);
    *current = Some(tx);
    runtime.spawn(async move {
        if let Err(error) = run(path, callback, rx).await { emit(callback, json!({"nativeError": error})); }
        if let Ok(mut current) = COMMANDS.lock() { *current = None; }
        emit(callback, json!({"nativeStopped": true}));
    });
    true
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn inkwell_codex_request(request: *const c_char) -> bool {
    if request.is_null() { return false; }
    let Ok(text) = unsafe { CStr::from_ptr(request) }.to_str() else { return false; };
    if text.len() > 10_000_000 { return false; }
    COMMANDS.lock().ok().and_then(|current| current.as_ref().map(|sender| sender.try_send(Some(text.to_owned())).is_ok())).unwrap_or(false)
}

#[unsafe(no_mangle)]
pub extern "C" fn inkwell_codex_stop() {
    if let Ok(current) = COMMANDS.lock() { if let Some(sender) = current.as_ref() { let _ = sender.try_send(None); } }
}
