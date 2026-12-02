use super::*;

/// Run the headless server. This is the entry point called from main.rs.
/// For tests on a real runtime. One that is killed, or whose run was, ends nothing.
#[cfg(all(unix, debug_assertions))]
fn end_with_the_test() {
    let owner = std::env::var("ORCHESTRATOR_RT_TEST_OWNER").map(|text| text.parse::<libc::pid_t>());
    let Ok(Ok(owner)) = owner else { return };
    let watch = crate::thread_spawn::spawn_named("test-owner", move || loop {
        std::thread::sleep(std::time::Duration::from_secs(1));
        // SAFETY: signal 0 only asks, and the other goes to this process itself.
        unsafe {
            if libc::kill(owner, 0) != 0 {
                libc::kill(libc::getpid(), libc::SIGTERM);
                return;
            }
        }
    });
    if let Err(err) = watch {
        tracing::warn!(%err, "the test is not watched");
    }
}

/// A start as slow as one whose new binary macOS looks through first: nothing is served
/// before this file is there.
#[cfg(all(unix, debug_assertions))]
fn be_slow_for_the_test() {
    let Some(file) = std::env::var_os("ORCHESTRATOR_RT_TEST_START_WHEN") else {
        return;
    };
    while !std::path::Path::new(&file).exists() {
        std::thread::sleep(std::time::Duration::from_millis(1));
    }
}

pub fn run_server() -> io::Result<()> {
    let launcher_warning = crate::platform::leave_launcher_job();
    crate::server::autodetect::tell_started_pid();
    #[cfg(all(unix, debug_assertions))]
    {
        end_with_the_test();
        be_slow_for_the_test();
    }
    crate::platform::ignore_server_hangup();
    let args: Vec<String> = std::env::args().collect();
    let handoff_import = args.get(2).map(String::as_str) == Some("--handoff-import");
    let process_context = crate::platform::prepare_server_process(handoff_import);
    init_logging();
    if let Some(warning) = launcher_warning {
        warn!("{warning}");
    }
    match process_context {
        Ok(true) => info!("server using persistent user service context"),
        Ok(false) => {}
        Err(err) => {
            warn!(%err, "could not select persistent user service context; retaining inherited context")
        }
    }
    crate::platform::raise_server_nofile_limit();

    if handoff_import {
        let socket_path = args
            .get(3)
            .map(PathBuf::from)
            .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "missing handoff socket"))?;
        let token = args
            .get(4)
            .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "missing handoff token"))?;
        return run_handoff_import_server(&socket_path, token);
    }

    let loaded_config = config::Config::load();
    #[cfg(windows)]
    if loaded_config.config.server.allow_unelevated_clients {
        crate::platform::allow_unelevated_clients();
    }
    let (api_tx, api_rx) = tokio::sync::mpsc::unbounded_channel();
    let event_hub = api::EventHub::default();
    let server_stop = crate::server::shutdown::ServerStop::default();

    // Start the JSON API socket server.
    let _api_server = match api::start_server_with_stop_control(
        api_tx.clone(),
        event_hub.clone(),
        server_stop.clone(),
    ) {
        Ok(server) => server,
        Err(err) if err.kind() == io::ErrorKind::AddrInUse => {
            tracing::error!(api_socket = %api::socket_path().display(), "Orchestrator server is already running");
            eprintln!("error: Orchestrator server is already running ({err})");
            eprintln!("api socket: {}", api::socket_path().display());
            crate::server::autodetect::let_the_starter_see();
            std::process::exit(1);
        }
        Err(err) => {
            tracing::error!(%err, api_socket = %api::socket_path().display(), "the server could not start");
            crate::server::autodetect::let_the_starter_see();
            return Err(err);
        }
    };

    let rt = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .map_err(io::Error::other)?;

    let result = rt.block_on(async {
        // Create the App (with AppState, event channels, etc.).
        let mut app = app::App::try_new(
            &loaded_config.config,
            app::AppPolicy::PRODUCTION,
            config::config_diagnostic_summary(&loaded_config.diagnostics),
            api_rx,
            event_hub,
        )?;
        seed_startup_workspace_if_empty(&mut app);

        // Create the headless server.
        let mut server = match HeadlessServer::new(
            app,
            &loaded_config.diagnostics,
            Some(api_tx.clone()),
            Some(_api_server),
            server_stop,
        ) {
            Ok(server) => server,
            Err(err) if err.kind() == io::ErrorKind::AddrInUse => {
                tracing::error!(client_socket = %client_socket_path().display(), "Orchestrator server is already running");
                eprintln!("error: Orchestrator server is already running ({err})");
                eprintln!("client socket: {}", client_socket_path().display());
                crate::server::autodetect::let_the_starter_see();
            std::process::exit(1);
            }
            Err(err) => {
                tracing::error!(%err, client_socket = %client_socket_path().display(), "the server could not start");
            crate::server::autodetect::let_the_starter_see();
                return Err(err);
            }
        };

        info!(
            api_socket = %api::socket_path().display(),
            client_socket = %client_socket_path().display(),
            "orchestrator server started"
        );
        print_ready_message(&api::socket_path(), &client_socket_path());
        server.app.run_plugin_startup_hooks();

        server.run().await
    });

    rt.shutdown_timeout(Duration::from_millis(100));
    crate::logging::shutdown("server");
    result
}

fn seed_startup_workspace_if_empty(app: &mut app::App) {
    let argv = take_startup_command();
    let Some(cwd) = take_startup_cwd() else {
        return;
    };

    if !app.state.workspaces.is_empty() {
        info!(
            cwd = %cwd.display(),
            "restored session already has workspaces; ignoring startup cwd"
        );
        return;
    }

    let created = match argv {
        Some(argv) => app.create_workspace_with_argv(cwd.clone(), &argv),
        None => app.create_workspace_with_options(cwd.clone(), true),
    };
    match created {
        Ok(_) => {
            info!(cwd = %cwd.display(), "created startup workspace");
        }
        Err(err) => {
            warn!(cwd = %cwd.display(), err = %err, "failed to create startup workspace");
            app.state.mode = app::Mode::Navigate;
        }
    }
}

#[cfg(unix)]
fn take_startup_command() -> Option<Vec<String>> {
    let argv = std::env::var(crate::launcher::STARTUP_COMMAND_ENV_VAR).ok()?;
    std::env::remove_var(crate::launcher::STARTUP_COMMAND_ENV_VAR);
    serde_json::from_str::<Vec<String>>(&argv)
        .ok()
        .filter(|argv| !argv.is_empty())
}

#[cfg(not(unix))]
fn take_startup_command() -> Option<Vec<String>> {
    None
}

fn take_startup_cwd() -> Option<PathBuf> {
    let cwd = std::env::var_os(crate::server::autodetect::STARTUP_CWD_ENV_VAR)?;
    std::env::remove_var(crate::server::autodetect::STARTUP_CWD_ENV_VAR);
    (!cwd.is_empty()).then(|| PathBuf::from(cwd))
}

#[cfg(unix)]
fn run_handoff_import_server(socket_path: &Path, token: &str) -> io::Result<()> {
    let loaded_config = config::Config::load();
    let mut received = crate::server::handoff::receive(socket_path, token)?;
    crate::server::handoff::log_import_result(received.manifest.panes.len());

    let (api_tx, api_rx) = tokio::sync::mpsc::unbounded_channel();
    let event_hub = api::EventHub::default();
    let server_stop = crate::server::shutdown::ServerStop::default();

    let mut imports = HashMap::new();
    for (pane, fd) in received.manifest.panes.into_iter().zip(received.fds) {
        let pane_id = pane.pane_id;
        imports.insert(
            pane_id,
            crate::handoff_runtime::ImportedHandoffRuntime {
                master_fd: fd,
                state: pane,
            },
        );
    }

    let rt = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .map_err(io::Error::other)?;

    let result = rt.block_on(async {
        let app = app::App::new_from_handoff(
            &loaded_config.config,
            config::config_diagnostic_summary(&loaded_config.diagnostics),
            api_rx,
            event_hub.clone(),
            &received.manifest.snapshot,
            &mut imports,
        )?;
        crate::server::handoff::report_restored(&mut received.stream)?;
        if std::env::var("ORCHESTRATOR_RT_TEST_HANDOFF_IMPORT_FAIL").as_deref()
            == Ok("after_restored")
        {
            return Err(io::Error::other(
                "test handoff import failure after restored",
            ));
        }
        wait_for_old_public_sockets_to_close(Duration::from_secs(5))?;

        let api_server = api::start_server_with_stop_control(
            api_tx.clone(),
            event_hub.clone(),
            server_stop.clone(),
        )?;
        let mut server = HeadlessServer::new(
            app,
            &loaded_config.diagnostics,
            Some(api_tx.clone()),
            Some(api_server),
            server_stop,
        )?;
        // Carried across before any client attaches, so the first title sent is
        // the override rather than the configured one it replaced.
        if let Some((lid, on_battery)) = received.manifest.awake_lid {
            server.app.awake.take_over(lid, on_battery);
        }
        server.api_window_title = received.manifest.api_window_title.take();
        // A restart announced before the handoff still commits after it.
        server
            .host_shutdown_intent
            .set(received.manifest.host_shutdown_intent);
        crate::server::handoff::report_ready(&mut received.stream)?;
        crate::server::handoff::wait_committed(&mut received.stream)?;
        server.app.assume_handoff_ownership();
        server.app.unpause_handoff_readers();
        server.pending_handoff_repaint_nudge = true;
        if let Err(err) = crate::server::handoff::report_owned(&mut received.stream) {
            warn!(err = %err, "failed to report handoff ownership; continuing as owner");
        }
        info!("handoff import server started");
        print_ready_message(&api::socket_path(), &client_socket_path());
        server.app.run_plugin_startup_hooks();
        server.run().await
    });

    rt.shutdown_timeout(Duration::from_millis(100));
    crate::logging::shutdown("server");
    result
}

#[cfg(not(unix))]
fn run_handoff_import_server(_socket_path: &Path, _token: &str) -> io::Result<()> {
    Err(io::Error::other("live handoff is only supported on Unix"))
}

fn print_ready_message(api_socket: &Path, client_socket: &Path) {
    let message = format!(
        "orchestrator server running. You can use any Orchestrator CLI command in another terminal.\n\
         api socket: {}\n\
         client socket: {}\n\
         logs: {}\n\
         did you mean to open the Orchestrator TUI? run `orchestrator attach`. You do not need `orchestrator server`.\n",
        api_socket.display(),
        client_socket.display(),
        crate::session::data_dir()
            .join("orchestrator-server.log")
            .display()
    );
    // The launching terminal may already be gone; the server keeps running.
    let _ = io::Write::write_all(&mut io::stderr(), message.as_bytes());
}

/// Initialize logging for the server process.
fn init_logging() {
    crate::logging::init_file_logging("orchestrator-server.log");
}
