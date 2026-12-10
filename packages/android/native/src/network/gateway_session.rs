use std::cell::Cell;
use std::collections::HashSet;
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, Ordering};

use astral_core::app;
use astral_core::network::gateway_url;
use astral_core::network::gateway_zstd::GatewayTranscoder;
use jni::JNIEnv;
use jni::errors::Result;
use jni::objects::{GlobalRef, JClass, JObject};

use crate::network::byte_string;
use crate::phoenix::classes::{self, local};
use crate::runtime::bridge::log;
use crate::{runtime::java, runtime::reflection};

const INVALID_SESSION: &str = r#"{"op":9,"d":false}"#;
const GOING_AWAY: i32 = 1001;

struct Session {
    socket: GlobalRef,
    listener: GlobalRef,
    sender: Option<GlobalRef>,
    on_message: Option<GlobalRef>,
    on_binary: Option<GlobalRef>,
    uncompressed: bool,
}

#[derive(Clone)]
struct Snapshot {
    socket: GlobalRef,
    listener: GlobalRef,
    sender: Option<GlobalRef>,
    on_message: Option<GlobalRef>,
    on_binary: Option<GlobalRef>,
    uncompressed: bool,
}

static SESSION: Mutex<Option<Session>> = Mutex::new(None);
static INVALIDATE_AFTER_HELLO: AtomicBool = AtomicBool::new(false);
static HOOKED_LISTENERS: Mutex<Option<HashSet<String>>> = Mutex::new(None);
static HOOKED_SENDERS: Mutex<Option<HashSet<String>>> = Mutex::new(None);
static STREAMS: Mutex<Vec<(GlobalRef, GatewayTranscoder)>> = Mutex::new(Vec::new());
static QUEUED: Mutex<Vec<String>> = Mutex::new(Vec::new());
static DELIVERY: Mutex<()> = Mutex::new(());
const MAX_STREAMS: usize = 4;

thread_local! {
    static DELIVERING: Cell<bool> = const { Cell::new(false) };
}

fn first_time(set: &Mutex<Option<HashSet<String>>>, key: String) -> bool {
    set.lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
        .get_or_insert_with(HashSet::new)
        .insert(key)
}

fn session() -> std::sync::MutexGuard<'static, Option<Session>> {
    SESSION
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
}

fn snapshot() -> Option<Snapshot> {
    session().as_ref().map(|current| Snapshot {
        socket: current.socket.clone(),
        listener: current.listener.clone(),
        sender: current.sender.clone(),
        on_message: current.on_message.clone(),
        on_binary: current.on_binary.clone(),
        uncompressed: current.uncompressed,
    })
}

fn streams() -> std::sync::MutexGuard<'static, Vec<(GlobalRef, GatewayTranscoder)>> {
    STREAMS
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
}

fn with_stream<T>(
    env: &mut JNIEnv,
    listener: &JObject,
    work: impl FnOnce(&mut GatewayTranscoder) -> T,
) -> Result<Option<T>> {
    let mut streams = streams();
    for (owner, stream) in streams.iter_mut() {
        if env.is_same_object(owner.as_obj(), listener)? {
            return Ok(Some(work(stream)));
        }
    }
    Ok(None)
}

fn has_stream(env: &mut JNIEnv, listener: &JObject) -> Result<bool> {
    Ok(with_stream(env, listener, |_| ())?.is_some())
}

fn forget_stream(env: &mut JNIEnv, listener: &JObject) -> Result<()> {
    let mut streams = streams();
    let mut kept = Vec::with_capacity(streams.len());
    for (owner, stream) in streams.drain(..) {
        if !env.is_same_object(owner.as_obj(), listener)? {
            kept.push((owner, stream));
        }
    }
    *streams = kept;
    Ok(())
}

fn queued() -> std::sync::MutexGuard<'static, Vec<String>> {
    QUEUED
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
}

fn opened(
    env: &mut JNIEnv,
    socket: &JObject,
    listener: &JObject,
    uncompressed: bool,
    sender: Option<GlobalRef>,
) -> Result<()> {
    let opened = Session {
        socket: env.new_global_ref(socket)?,
        listener: env.new_global_ref(listener)?,
        sender,
        on_message: None,
        on_binary: None,
        uncompressed,
    };
    *session() = Some(opened);
    Ok(())
}

fn prepare_stream(env: &mut JNIEnv, listener: &JObject, described: &str) -> Result<bool> {
    let wanted = app::staff_dev_tools_enabled() || app::needs_gateway_events();
    let zstd = gateway_url::is_zstd_stream(described);
    let stream = (wanted && zstd)
        .then(GatewayTranscoder::new)
        .and_then(std::result::Result::ok);
    let uncompressed = wanted && (!zstd || stream.is_some());
    forget_stream(env, listener)?;
    if let Some(stream) = stream {
        let owner = env.new_global_ref(listener)?;
        let mut streams = streams();
        if streams.len() >= MAX_STREAMS {
            streams.remove(0);
        }
        streams.push((owner, stream));
    }
    queued().clear();
    Ok(uncompressed)
}

fn is_gateway(env: &mut JNIEnv, candidate: &JObject) -> Result<bool> {
    let Some(current) = snapshot() else {
        return Ok(false);
    };
    Ok(!candidate.is_null() && env.is_same_object(current.socket.as_obj(), candidate)?)
}

fn deliver_invalid_session(env: &mut JNIEnv, target: &JObject, from: &JObject, method: &JObject) {
    let delivered = java::string(env, INVALID_SESSION)
        .and_then(|message| reflection::invoke(env, method, target, &[from, &message]).map(drop));
    match delivered {
        Ok(()) => log("Asked Discord for a new gateway session"),
        Err(error) => {
            let described = java::describe_failure(env, &error);
            log(&format!(
                "Failed to ask Discord for a new gateway session: {described}"
            ));
        }
    }
}

fn after_message(env: &mut JNIEnv, from: &JObject, method: &GlobalRef) -> Result<()> {
    if from.is_null() {
        return Ok(());
    }
    let target = {
        let mut guard = session();
        let Some(current) = guard.as_mut() else {
            return Ok(());
        };
        if !env.is_same_object(current.socket.as_obj(), from)? {
            return Ok(());
        }
        current.on_message = Some(method.clone());
        if !current.uncompressed || !INVALIDATE_AFTER_HELLO.swap(false, Ordering::AcqRel) {
            return Ok(());
        }
        current.listener.clone()
    };
    deliver_invalid_session(env, target.as_obj(), from, method.as_obj());
    Ok(())
}

fn deliver_binary(
    env: &mut JNIEnv,
    current: &Snapshot,
    method: &GlobalRef,
    text: &str,
) -> Result<()> {
    let encoded = with_stream(env, current.listener.as_obj(), |stream| {
        stream.encode(text.as_bytes())
    })?
    .ok_or_else(|| reflection::missing("the gateway zstd stream"))?
    .map_err(|error| reflection::missing(&format!("an encoded gateway frame: {error}")))?;
    let frame = byte_string::from_bytes(env, &encoded)?;
    reflection::invoke(
        env,
        method.as_obj(),
        current.listener.as_obj(),
        &[current.socket.as_obj(), &frame],
    )
    .map(drop)
}

fn drain_queued(env: &mut JNIEnv, current: &Snapshot, method: &GlobalRef) {
    loop {
        let next = {
            let mut waiting = queued();
            (!waiting.is_empty()).then(|| waiting.remove(0))
        };
        let Some(text) = next else { return };
        let delivered = deliver_binary(env, current, method, &text);
        java::log_failure(env, "deliver a queued local gateway event", delivered);
    }
}

fn with_delivery<T>(work: impl FnOnce() -> T) -> T {
    let _ordered = DELIVERY
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    DELIVERING.with(|delivering| delivering.set(true));
    let result = work();
    DELIVERING.with(|delivering| delivering.set(false));
    result
}

fn dispatch_binary(
    env: &mut JNIEnv,
    current: &Snapshot,
    method: &GlobalRef,
    message: &str,
) -> bool {
    if DELIVERING.with(Cell::get) {
        queued().push(message.to_owned());
        return true;
    }
    let delivered = with_delivery(|| {
        let delivered = deliver_binary(env, current, method, message);
        drain_queued(env, current, method);
        delivered
    });
    match delivered {
        Ok(()) => true,
        Err(error) => {
            let described = java::describe_failure(env, &error);
            log(&format!(
                "Failed to deliver a local gateway event: {described}"
            ));
            false
        }
    }
}

pub fn dispatch_local(env: &mut JNIEnv, message: &str) -> bool {
    let Some(current) = snapshot() else {
        return false;
    };
    if let Some(method) = current.on_binary.clone().filter(|_| {
        current.uncompressed && has_stream(env, current.listener.as_obj()).unwrap_or(false)
    }) {
        return dispatch_binary(env, &current, &method, message);
    }
    let Some(method) = current.on_message.filter(|_| current.uncompressed) else {
        return false;
    };
    let delivered = java::string(env, message).and_then(|message| {
        reflection::invoke(
            env,
            method.as_obj(),
            current.listener.as_obj(),
            &[current.socket.as_obj(), &message],
        )
        .map(drop)
    });
    match delivered {
        Ok(()) => true,
        Err(error) => {
            let described = java::describe_failure(env, &error);
            log(&format!(
                "Failed to deliver a local gateway event: {described}"
            ));
            false
        }
    }
}

pub fn send(env: &mut JNIEnv, message: &str) -> bool {
    let Some(current) = snapshot() else {
        return false;
    };
    let Some(sender) = current.sender else {
        return false;
    };
    let sent = java::string(env, message)
        .and_then(|message| {
            reflection::invoke(env, sender.as_obj(), current.socket.as_obj(), &[&message])
        })
        .and_then(|result| {
            if result.is_null() {
                return Ok(false);
            }
            env.call_method(&result, "booleanValue", "()Z", &[])?.z()
        });
    match sent {
        Ok(sent) => sent,
        Err(error) => {
            let described = java::describe_failure(env, &error);
            log(&format!("Failed to send a gateway frame: {described}"));
            false
        }
    }
}

fn close_method<'local>(env: &mut JNIEnv<'local>, socket: &JObject) -> Result<JObject<'local>> {
    let class = reflection::class_of(env, socket)?;
    let int = reflection::primitive(env, "java/lang/Integer")?;
    let boolean = reflection::primitive(env, "java/lang/Boolean")?;
    let string = env.find_class("java/lang/String")?;
    let mut found = Vec::new();
    for method in reflection::public_methods(env, &class)? {
        let parameters = reflection::parameter_types(env, &method)?;
        let returned = reflection::return_type(env, &method)?;
        if parameters.len() == 2
            && reflection::same(env, &parameters[0], &int)?
            && reflection::same(env, &parameters[1], &string)?
            && reflection::same(env, &returned, &boolean)?
        {
            found.push(method);
        }
    }
    if found.len() != 1 {
        return Err(reflection::missing("a single WebSocket close method"));
    }
    Ok(found.remove(0))
}

fn close(env: &mut JNIEnv, socket: &JObject) -> Result<()> {
    let method = close_method(env, socket)?;
    let code = java::boxed_int(env, GOING_AWAY)?;
    reflection::invoke(env, &method, socket, &[&code, &JObject::null()])?;
    Ok(())
}

pub fn restart(env: &mut JNIEnv) {
    let staff_tools = app::staff_dev_tools_enabled();
    let Some(current) = snapshot() else {
        return;
    };
    if current.uncompressed
        && !staff_tools
        && current.on_binary.is_some()
        && has_stream(env, current.listener.as_obj()).unwrap_or(false)
    {
        if dispatch_local(env, INVALID_SESSION) {
            log("Asked Discord for a new gateway session");
        }
        return;
    }
    if let Some(method) = current
        .on_message
        .as_ref()
        .filter(|_| current.uncompressed && !staff_tools)
    {
        deliver_invalid_session(
            env,
            current.listener.as_obj(),
            current.socket.as_obj(),
            method.as_obj(),
        );
        return;
    }
    reconnect(env, &current);
}

pub fn reconnect_unreadable(env: &mut JNIEnv) -> bool {
    let Some(current) = snapshot().filter(|current| !current.uncompressed) else {
        return false;
    };
    reconnect(env, &current)
}

fn reconnect(env: &mut JNIEnv, current: &Snapshot) -> bool {
    INVALIDATE_AFTER_HELLO.store(true, Ordering::Release);
    match close(env, current.socket.as_obj()) {
        Ok(()) => {
            log("Closed the gateway so it reconnects with the new settings");
            true
        }
        Err(error) => {
            let described = java::describe_failure(env, &error);
            log(&format!("Failed to close the gateway: {described}"));
            false
        }
    }
}

fn outgoing_frame<'local>(
    env: &mut JNIEnv<'local>,
    chain: &JObject<'local>,
) -> Result<JObject<'local>> {
    let message = java::argument(env, chain, 0)?;
    if message.is_null() || !env.is_instance_of(&message, "java/lang/String")? {
        return java::proceed(env, chain);
    }
    let socket = java::this_object(env, chain)?;
    if !is_gateway(env, &socket)? {
        return java::proceed(env, chain);
    }
    let frame = java::text(env, &message)?;
    let Some(outgoing) = app::process_outgoing_gateway(&frame) else {
        return java::proceed(env, chain);
    };
    if outgoing.is_empty() {
        return java::boxed_bool(env, true);
    }
    let outgoing = java::string(env, &outgoing)?;
    reflection::proceed_replacing(env, chain, 0, &outgoing)
}

fn text_sender<'local>(
    env: &mut JNIEnv<'local>,
    socket_class: &JClass,
) -> Result<Option<JObject<'local>>> {
    let string = env.find_class("java/lang/String")?;
    let boolean = reflection::primitive(env, "java/lang/Boolean")?;
    let mut found = Vec::new();
    let mut current = Some(JClass::from(env.new_local_ref(socket_class)?));
    while let Some(class) = current {
        for method in reflection::declared_methods(env, &class)? {
            if reflection::is_static(env, &method)? || reflection::is_abstract(env, &method)? {
                continue;
            }
            let parameters = reflection::parameter_types(env, &method)?;
            let returned = reflection::return_type(env, &method)?;
            if parameters.len() == 1
                && reflection::same(env, &parameters[0], &string)?
                && reflection::same(env, &returned, &boolean)?
            {
                found.push(method);
            }
        }
        current = reflection::superclass(env, &class)?;
    }
    Ok((found.len() == 1).then(|| found.remove(0)))
}

fn hook_sender(env: &mut JNIEnv, socket_class: &JClass) -> Result<Option<GlobalRef>> {
    let Some(sender) = text_sender(env, socket_class)? else {
        let name = reflection::class_name(env, socket_class)?;
        log(&format!(
            "{name} has no single text send method; outgoing gateway frames are not processed"
        ));
        return Ok(None);
    };
    let key = reflection::to_text(env, &sender)?;
    if first_time(&HOOKED_SENDERS, key.clone()) {
        java::hook(env, &sender, outgoing_frame)?;
        log(&format!("Hooked outgoing gateway frames through {key}"));
    }
    Ok(Some(env.new_global_ref(sender)?))
}

fn incoming_frame<'local>(
    env: &mut JNIEnv<'local>,
    chain: &JObject<'local>,
    method: &GlobalRef,
) -> Result<JObject<'local>> {
    let message = java::argument(env, chain, 1)?;
    if message.is_null() {
        return java::proceed(env, chain);
    }
    let frame = java::text(env, &message)?;
    let outgoing = processed_text(&frame);
    let result = if outgoing == frame {
        java::proceed(env, chain)?
    } else {
        let outgoing = java::string(env, &outgoing)?;
        reflection::proceed_replacing(env, chain, 1, &outgoing)?
    };
    let socket = java::argument(env, chain, 0)?;
    let followed = after_message(env, &socket, method);
    java::log_failure(env, "follow a gateway message", followed);
    Ok(result)
}

fn processed_text(frame: &str) -> String {
    let outgoing = app::process_gateway_message(frame).unwrap_or_else(|| frame.to_owned());
    if !app::staff_dev_tools_enabled() {
        return outgoing;
    }
    app::with_staff_ready(&outgoing).unwrap_or(outgoing)
}

fn drop_stream(env: &mut JNIEnv, listener: &JObject, socket: &JObject, error: &str) {
    log(&format!(
        "Failed to decode a compressed gateway frame, reconnecting: {error}"
    ));
    let forgotten = forget_stream(env, listener);
    java::log_failure(env, "forget the gateway zstd stream", forgotten);
    let closed = close(env, socket);
    java::log_failure(env, "close the gateway", closed);
}

fn decoded_frame(
    env: &mut JNIEnv,
    listener: &JObject,
    message: &JObject,
) -> Result<std::result::Result<String, String>> {
    let frame = byte_string::bytes_of(env, message)?;
    let decoded = with_stream(env, listener, |stream| stream.decode(&frame))?.map(|decoded| {
        decoded
            .map_err(|error| error.to_string())
            .and_then(|bytes| String::from_utf8(bytes).map_err(|error| error.to_string()))
    });
    Ok(decoded.unwrap_or_else(|| Err("no zstd stream".to_owned())))
}

fn incoming_binary<'local>(
    env: &mut JNIEnv<'local>,
    chain: &JObject<'local>,
    method: &GlobalRef,
) -> Result<JObject<'local>> {
    let socket = java::argument(env, chain, 0)?;
    let message = java::argument(env, chain, 1)?;
    let listener = java::this_object(env, chain)?;
    if message.is_null() || DELIVERING.with(Cell::get) || !has_stream(env, &listener)? {
        return java::proceed(env, chain);
    }
    let text = match decoded_frame(env, &listener, &message)? {
        Ok(text) => text,
        Err(error) => {
            drop_stream(env, &listener, &socket, &error);
            return Ok(JObject::null());
        }
    };
    let outgoing = processed_text(&text);
    let result = with_delivery(|| -> Result<JObject<'local>> {
        let encoded = with_stream(env, &listener, |stream| stream.encode(outgoing.as_bytes()))?
            .ok_or_else(|| reflection::missing("the gateway zstd stream"))?
            .map_err(|error| reflection::missing(&format!("an encoded gateway frame: {error}")))?;
        let frame = byte_string::from_bytes(env, &encoded)?;
        let result = reflection::proceed_replacing(env, chain, 1, &frame)?;
        if let Some(current) = snapshot() {
            drain_queued(env, &current, method);
        }
        Ok(result)
    })?;
    let followed = after_binary(env, &socket, method);
    java::log_failure(env, "follow a compressed gateway message", followed);
    Ok(result)
}

fn after_binary(env: &mut JNIEnv, from: &JObject, method: &GlobalRef) -> Result<()> {
    {
        let mut guard = session();
        let Some(current) = guard.as_mut() else {
            return Ok(());
        };
        if !env.is_same_object(current.socket.as_obj(), from)? {
            return Ok(());
        }
        current.on_binary = Some(method.clone());
        if !current.uncompressed || !INVALIDATE_AFTER_HELLO.swap(false, Ordering::AcqRel) {
            return Ok(());
        }
    }
    if dispatch_local(env, INVALID_SESSION) {
        log("Asked Discord for a new gateway session");
    }
    Ok(())
}

fn hook_binary_listener(env: &mut JNIEnv, listener: &JClass, socket_type: &JClass) -> Result<()> {
    let name = reflection::class_name(env, listener)?;
    let okio = classes::classes()?.okio_package.clone();
    let void = reflection::primitive(env, "java/lang/Void")?;
    let mut binaries = Vec::new();
    for method in reflection::declared_methods(env, listener)? {
        let parameters = reflection::parameter_types(env, &method)?;
        let returned = reflection::return_type(env, &method)?;
        if parameters.len() == 2
            && reflection::same(env, &returned, &void)?
            && reflection::assignable(env, &parameters[0], socket_type)?
            && reflection::package_of(&reflection::class_name(env, &parameters[1])?) == okio
        {
            binaries.push((method, JClass::from(env.new_local_ref(&parameters[1])?)));
        }
    }
    if binaries.len() != 1 {
        log(&format!(
            "{name} has {} binary message callbacks; compressed gateway frames are not processed",
            binaries.len()
        ));
        return Ok(());
    }
    let (method, byte_string_class) = binaries.remove(0);
    byte_string::learn(env, &byte_string_class)?;
    let method_name = reflection::member_name(env, &method)?;
    let global = env.new_global_ref(&method)?;
    java::hook(env, &method, move |env, chain| {
        incoming_binary(env, chain, &global)
    })?;
    log(&format!(
        "Hooked compressed Phoenix WebSocket messages through {name}.{method_name}"
    ));
    Ok(())
}

fn hook_listener(env: &mut JNIEnv, listener: &JClass, socket_type: &JClass) -> Result<()> {
    let name = reflection::class_name(env, listener)?;
    if !first_time(&HOOKED_LISTENERS, name.clone()) {
        return Ok(());
    }
    let binary = hook_binary_listener(env, listener, socket_type);
    java::log_failure(env, "hook compressed WebSocket messages", binary);
    let void = reflection::primitive(env, "java/lang/Void")?;
    let string = env.find_class("java/lang/String")?;
    let mut messages = Vec::new();
    for method in reflection::declared_methods(env, listener)? {
        let parameters = reflection::parameter_types(env, &method)?;
        let returned = reflection::return_type(env, &method)?;
        if parameters.len() == 2
            && reflection::same(env, &returned, &void)?
            && reflection::assignable(env, &parameters[0], socket_type)?
            && reflection::same(env, &parameters[1], &string)?
        {
            messages.push(method);
        }
    }
    if messages.len() != 1 {
        log(&format!(
            "{name} has {} text message callbacks; its WebSocket messages are not processed",
            messages.len()
        ));
        return Ok(());
    }
    let method = messages.remove(0);
    let method_name = reflection::member_name(env, &method)?;
    let global = env.new_global_ref(&method)?;
    java::hook(env, &method, move |env, chain| {
        incoming_frame(env, chain, &global)
    })?;
    log(&format!(
        "Hooked Phoenix WebSocket messages through {name}.{method_name}"
    ));
    Ok(())
}

fn opened_socket<'local>(
    env: &mut JNIEnv<'local>,
    chain: &JObject<'local>,
    socket_type: &GlobalRef,
) -> Result<JObject<'local>> {
    let listener = java::argument(env, chain, 1)?;
    if !listener.is_null() {
        let listener_class = reflection::class_of(env, &listener)?;
        let socket_type = local(env, socket_type)?;
        let hooked = hook_listener(env, &listener_class, &socket_type);
        java::log_failure(env, "hook a WebSocket listener", hooked);
    }
    let request = java::argument(env, chain, 0)?;
    let described = reflection::to_text(env, &request)?;
    let gateway = !listener.is_null() && described.contains("://gateway");
    let uncompressed = if gateway {
        prepare_stream(env, &listener, &described)?
    } else {
        false
    };
    let socket = java::proceed(env, chain)?;
    if socket.is_null() || !gateway {
        return Ok(socket);
    }
    let followed = (|| {
        let socket_class = reflection::class_of(env, &socket)?;
        let sender = hook_sender(env, &socket_class)?;
        opened(env, &socket, &listener, uncompressed, sender)
    })();
    java::log_failure(env, "follow the gateway socket", followed);
    Ok(socket)
}

fn opener<'local>(
    env: &mut JNIEnv<'local>,
    client: &JClass,
    request: &JClass,
) -> Result<JObject<'local>> {
    let void = reflection::primitive(env, "java/lang/Void")?;
    let mut openers = Vec::new();
    for method in reflection::declared_methods(env, client)? {
        if reflection::is_static(env, &method)? {
            continue;
        }
        let parameters = reflection::parameter_types(env, &method)?;
        let returned = reflection::return_type(env, &method)?;
        if parameters.len() == 2
            && reflection::same(env, &parameters[0], request)?
            && !reflection::is_primitive(env, &parameters[1])?
            && !reflection::same(env, &returned, &void)?
        {
            openers.push(method);
        }
    }
    if openers.len() != 1 {
        let name = reflection::class_name(env, client)?;
        return Err(reflection::missing(&format!(
            "{name} has {} WebSocket openers; expected one",
            openers.len()
        )));
    }
    Ok(openers.remove(0))
}

pub fn install(env: &mut JNIEnv) -> Result<()> {
    let classes = classes::classes()?;
    let client = local(env, &classes.client)?;
    let request = local(env, &classes.request)?;
    let method = opener(env, &client, &request)?;
    let socket_type = reflection::return_type(env, &method)?;
    let socket_type = env.new_global_ref(socket_type)?;
    java::hook(env, &method, move |env, chain| {
        opened_socket(env, chain, &socket_type)
    })?;
    let client_name = reflection::class_name(env, &client)?;
    let method_name = reflection::member_name(env, &method)?;
    log(&format!(
        "Hooked Phoenix WebSocket creation through {client_name}.{method_name}"
    ));
    Ok(())
}
