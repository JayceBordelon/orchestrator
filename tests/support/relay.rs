//! Passes a request on from inside a pane, because the runtime asks the kernel
//! who speaks.

use std::io::{BufRead, BufReader, Write};
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

pub const RELAY: &str = r#"
use IO::Socket::UNIX;
my ($at, $server) = @ARGV;
my $in = IO::Socket::UNIX->new(Local => $at, Listen => 8) or die;
my $gone = 0;
# A live handoff takes the socket away for a moment.
while ($gone < 10) {
    if (-S $server) { $gone = 0 } else { $gone++ }
    local $SIG{ALRM} = sub { die };
    my $from = eval { alarm 2; my $got = $in->accept; alarm 0; $got } or next;
    while (defined(my $line = <$from>)) {
        my $to = IO::Socket::UNIX->new(Peer => $server) or last;
        print $to $line; $to->flush;
        my $said = <$to>;
        print $from $said; $from->flush;
    }
}
unlink $at;
"#;

fn ask(socket: &Path, request: &str) -> serde_json::Value {
    let mut stream = UnixStream::connect(socket).unwrap();
    writeln!(stream, "{request}").unwrap();
    let mut line = String::new();
    BufReader::new(stream).read_line(&mut line).unwrap();
    serde_json::from_str(&line).unwrap()
}

/// Starts the relay in the pane's shell, in its session but without a parent, so
/// it is in no one's way. The shell must be at its prompt.
pub fn start(server: &Path, pane_id: &str) {
    let script = server.with_file_name("relay.pl");
    std::fs::write(&script, RELAY).unwrap();
    let at = at(server, pane_id);
    let _ = std::fs::remove_file(&at);
    let line = format!(
        "(perl {} {} {} >/dev/null 2>&1 </dev/null &)",
        script.display(),
        at.display(),
        server.display()
    );
    let typed = ask(
        server,
        &serde_json::json!({
            "id": "relay", "method": "pane.send_input",
            "params": { "pane_id": pane_id, "text": line, "keys": ["Enter"] }
        })
        .to_string(),
    );
    assert!(typed.get("error").is_none(), "{typed}");
    let deadline = Instant::now() + Duration::from_secs(30);
    while UnixStream::connect(&at).is_err() {
        assert!(Instant::now() < deadline, "no relay in {pane_id}");
        std::thread::sleep(Duration::from_millis(50));
    }
}

/// The answer to a request that a process in the pane makes. Starts the relay
/// when it is not there yet.
pub fn as_pane(server: &Path, pane_id: &str, request: &str) -> serde_json::Value {
    ask(&socket(server, pane_id), request)
}

/// A socket behind which the pane speaks to the runtime.
pub fn socket(server: &Path, pane_id: &str) -> PathBuf {
    let at = at(server, pane_id);
    if UnixStream::connect(&at).is_err() {
        start(server, pane_id);
    }
    at
}

fn at(server: &Path, pane_id: &str) -> PathBuf {
    server.with_file_name(format!("{}.relay", pane_id.replace([':', '/'], "-")))
}
