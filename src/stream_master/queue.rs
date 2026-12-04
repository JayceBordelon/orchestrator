//! The messages the person sent while Claude worked, as Claude Code keeps them:
//! queued until Claude takes them in, which it does after the running tool calls,
//! within the turn. Each message goes with a uuid, and Claude says what became of
//! it with `command_lifecycle` lines (queued, started, completed, cancelled).
//! Send now, taking the queue back and removing one message act on these.

use serde_json::{json, Value};

/// One message of the person that Claude has not answered yet.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Sent {
    pub(crate) uuid: String,
    /// What the person wrote, without the files.
    pub(crate) text: String,
    pub(crate) files: Vec<String>,
    /// Sent while a turn ran, so it waits for Claude to take it in.
    pub(crate) waits: bool,
    /// Claude said it is in its queue.
    pub(crate) queued: bool,
}

/// What a lifecycle line did.
#[derive(Debug, PartialEq, Eq)]
pub(crate) enum Change {
    Nothing,
    /// A message that waited went in now: the screen shows it as said.
    Started(String),
    /// A Send now waited for the message to reach the queue, and it has.
    SendNow,
}

#[derive(Debug, Default)]
pub(crate) struct Queue {
    sent: Vec<Sent>,
    /// Claude speaks the lifecycle, so the queue can be shown and acted on.
    pub(crate) knows_lifecycle: bool,
    /// Send now was pressed before the message was in Claude's queue.
    send_now: bool,
    /// What was last written for the app, to write only what changed.
    published: Option<Vec<Sent>>,
}

/// At most this many are followed. A message is forgotten once it is answered.
const MOST: usize = 64;

impl Queue {
    pub(crate) fn sent(&mut self, uuid: String, text: String, files: Vec<String>, waits: bool) {
        self.sent.push(Sent {
            uuid,
            text,
            files,
            waits,
            queued: false,
        });
        if self.sent.len() > MOST {
            self.sent.remove(0);
        }
    }

    /// The init line says whether this Claude tells what became of each message.
    pub(crate) fn init(&mut self, line: &Value) {
        if line["type"] == "system" && line["subtype"] == "init" {
            self.knows_lifecycle = line["capabilities"]
                .as_array()
                .is_some_and(|all| all.iter().any(|cap| cap == "msg_lifecycle_v1"));
        }
    }

    pub(crate) fn lifecycle(&mut self, line: &Value) -> Change {
        if line["type"] != "command_lifecycle" {
            return Change::Nothing;
        }
        let Some(uuid) = line["command_uuid"].as_str() else {
            return Change::Nothing;
        };
        let Some(at) = self.sent.iter().position(|sent| sent.uuid == uuid) else {
            return Change::Nothing;
        };
        match line["state"].as_str() {
            Some("queued") => {
                self.sent[at].queued = true;
                if self.send_now && self.sent[at].waits {
                    self.send_now = false;
                    return Change::SendNow;
                }
                Change::Nothing
            }
            Some("started") => {
                let sent = self.sent.remove(at);
                if sent.waits {
                    Change::Started(shown(&sent))
                } else {
                    Change::Nothing
                }
            }
            Some("completed" | "cancelled" | "discarded" | "refused") => {
                self.sent.remove(at);
                Change::Nothing
            }
            _ => Change::Nothing,
        }
    }

    /// The messages that wait, oldest first.
    pub(crate) fn waiting(&self) -> Vec<&Sent> {
        if !self.knows_lifecycle {
            return Vec::new();
        }
        self.sent.iter().filter(|sent| sent.waits).collect()
    }

    /// Send now: true when the request can go at once, false when it waits for
    /// the message to reach Claude's queue (or nothing waits).
    pub(crate) fn send_now(&mut self) -> bool {
        if !self.knows_lifecycle {
            return true;
        }
        let waiting = self.waiting();
        if waiting.iter().any(|sent| sent.queued) {
            self.send_now = false;
            return true;
        }
        self.send_now = !waiting.is_empty();
        false
    }

    /// Takes one message out, unsent. True when it was there.
    pub(crate) fn remove(&mut self, uuid: &str) -> bool {
        let before = self.sent.len();
        self.sent.retain(|sent| !(sent.waits && sent.uuid == uuid));
        self.sent.len() != before
    }

    /// Takes every waiting message out, for the person to edit.
    pub(crate) fn take_back(&mut self) -> Vec<Sent> {
        if !self.knows_lifecycle {
            return Vec::new();
        }
        self.send_now = false;
        let (back, stay) = std::mem::take(&mut self.sent)
            .into_iter()
            .partition(|sent| sent.waits);
        self.sent = stay;
        back
    }

    /// The line for the app when the waiting messages changed, or `again` asks
    /// for it anyway (a new live file).
    pub(crate) fn publish(&mut self, again: bool) -> Option<Value> {
        let now: Vec<Sent> = self.waiting().into_iter().cloned().collect();
        if !again && self.published.as_ref() == Some(&now) {
            return None;
        }
        let line = json!({
            "type": "orchestrator_queue",
            "waiting": now.iter().map(|sent| json!({
                "uuid": sent.uuid,
                "text": sent.text,
                "files": sent.files,
            })).collect::<Vec<_>>(),
        });
        self.published = Some(now);
        Some(line)
    }
}

pub(crate) fn shown(sent: &Sent) -> String {
    let mut parts: Vec<String> = sent
        .files
        .iter()
        .enumerate()
        .map(|(at, _)| format!("[File #{}]", at + 1))
        .collect();
    if !sent.text.is_empty() {
        parts.push(sent.text.clone());
    }
    parts.join(" ")
}

/// A uuid of version 4 for a message, from the system's random source, or the
/// clock and a count where there is none.
pub(crate) fn new_uuid() -> String {
    use std::io::Read;
    use std::sync::atomic::{AtomicU64, Ordering};
    static COUNT: AtomicU64 = AtomicU64::new(0);
    let mut bytes = [0u8; 16];
    let random =
        std::fs::File::open("/dev/urandom").and_then(|mut file| file.read_exact(&mut bytes));
    if random.is_err() {
        use sha2::Digest;
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |elapsed| elapsed.as_nanos());
        let seed = format!(
            "{nanos} {} {}",
            std::process::id(),
            COUNT.fetch_add(1, Ordering::Relaxed)
        );
        bytes.copy_from_slice(&sha2::Sha256::digest(seed.as_bytes())[..16]);
    }
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    let hex: String = bytes.iter().map(|byte| format!("{byte:02x}")).collect();
    format!(
        "{}-{}-{}-{}-{}",
        &hex[0..8],
        &hex[8..12],
        &hex[12..16],
        &hex[16..20],
        &hex[20..32]
    )
}

pub(crate) fn cancel(request_id: String, uuid: &str) -> Value {
    json!({"type": "control_request", "request_id": request_id,
        "request": {"subtype": "cancel_async_message", "message_uuid": uuid}})
}

pub(crate) fn interrupt(request_id: String, send_now: bool) -> Value {
    let request = if send_now {
        json!({"subtype": "interrupt", "send_now": true})
    } else {
        json!({"subtype": "interrupt"})
    };
    json!({"type": "control_request", "request_id": request_id, "request": request})
}

#[cfg(test)]
mod tests {
    use super::*;

    fn knowing() -> Queue {
        let mut queue = Queue::default();
        queue.init(&json!({"type": "system", "subtype": "init",
            "capabilities": ["interrupt_send_now_v1", "msg_lifecycle_v1"]}));
        queue
    }

    fn state(uuid: &str, state: &str) -> Value {
        json!({"type": "command_lifecycle", "command_uuid": uuid, "state": state})
    }

    #[test]
    fn a_message_sent_while_working_waits_until_claude_takes_it_in() {
        let mut queue = knowing();
        queue.sent("a".into(), "first".into(), vec![], false);
        queue.sent("b".into(), "also this".into(), vec![], true);
        assert_eq!(queue.waiting().len(), 1);
        assert_eq!(queue.lifecycle(&state("b", "queued")), Change::Nothing);
        assert_eq!(queue.waiting()[0].text, "also this");
        assert_eq!(
            queue.lifecycle(&state("b", "started")),
            Change::Started("also this".into())
        );
        assert!(queue.waiting().is_empty());
        assert_eq!(queue.lifecycle(&state("a", "started")), Change::Nothing);
    }

    #[test]
    fn send_now_waits_for_the_message_to_be_in_the_queue() {
        let mut queue = knowing();
        queue.sent("b".into(), "now".into(), vec![], true);
        assert!(!queue.send_now(), "not in Claude's queue yet");
        assert_eq!(queue.lifecycle(&state("b", "queued")), Change::SendNow);
        queue.sent("c".into(), "more".into(), vec![], true);
        queue.lifecycle(&state("c", "queued"));
        assert!(queue.send_now(), "in the queue, it goes at once");
    }

    #[test]
    fn send_now_with_nothing_waiting_does_nothing_later() {
        let mut queue = knowing();
        assert!(!queue.send_now());
        queue.sent("b".into(), "x".into(), vec![], true);
        assert_eq!(queue.lifecycle(&state("b", "queued")), Change::Nothing);
    }

    #[test]
    fn without_the_lifecycle_nothing_is_shown_and_send_now_is_a_stop() {
        let mut queue = Queue::default();
        queue.sent("b".into(), "x".into(), vec![], true);
        assert!(queue.waiting().is_empty());
        assert!(queue.send_now());
        assert!(queue.take_back().is_empty());
    }

    #[test]
    fn take_back_and_remove() {
        let mut queue = knowing();
        queue.sent("a".into(), "answered".into(), vec![], false);
        queue.sent("b".into(), "one".into(), vec!["/tmp/x.png".into()], true);
        queue.sent("c".into(), "two".into(), vec![], true);
        assert!(queue.remove("c"));
        assert!(!queue.remove("a"), "only a waiting message is removed");
        let back = queue.take_back();
        assert_eq!(back.len(), 1);
        assert_eq!(back[0].files, vec!["/tmp/x.png".to_string()]);
        assert!(queue.waiting().is_empty());
        assert_eq!(queue.lifecycle(&state("b", "cancelled")), Change::Nothing);
    }

    #[test]
    fn the_app_gets_a_line_only_when_the_queue_changed() {
        let mut queue = knowing();
        let first = queue.publish(false).unwrap();
        assert_eq!(first["waiting"], json!([]));
        assert!(queue.publish(false).is_none());
        queue.sent("b".into(), "wait".into(), vec![], true);
        let line = queue.publish(false).unwrap();
        assert_eq!(line["type"], "orchestrator_queue");
        assert_eq!(line["waiting"][0]["uuid"], "b");
        assert_eq!(line["waiting"][0]["text"], "wait");
        assert!(queue.publish(false).is_none());
        assert!(queue.publish(true).is_some(), "a new file gets it again");
        queue.lifecycle(&state("b", "cancelled"));
        assert_eq!(queue.publish(false).unwrap()["waiting"], json!([]));
    }

    #[test]
    fn uuids_are_of_version_4_and_differ() {
        let one = new_uuid();
        assert_eq!(one.len(), 36);
        assert_eq!(&one[14..15], "4");
        assert_ne!(one, new_uuid());
    }

    #[test]
    fn requests_have_the_shape_claude_reads() {
        assert_eq!(
            interrupt("r1".into(), true),
            json!({"type": "control_request", "request_id": "r1",
                "request": {"subtype": "interrupt", "send_now": true}})
        );
        assert_eq!(
            interrupt("r2".into(), false)["request"],
            json!({"subtype": "interrupt"})
        );
        assert_eq!(
            cancel("r3".into(), "u")["request"],
            json!({"subtype": "cancel_async_message", "message_uuid": "u"})
        );
    }
}
