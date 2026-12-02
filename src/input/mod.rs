mod keybindings;
mod model;
pub(crate) mod mouse;
mod parse;

pub use model::WindowsKeyRecord;
pub use model::{KeyboardProtocol, TerminalKey, TextCommit};
#[cfg(any(unix, test))]
pub use model::{MouseProtocolEncoding, MouseProtocolMode};
#[cfg(test)]
pub use parse::parse_terminal_key_sequence;
