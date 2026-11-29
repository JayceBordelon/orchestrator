use crate::platform::ProcessRecord;

/// One record per live process of this user. Zombies are left out: they are
/// already dead and only wait for their parent.
pub(crate) fn process_table() -> std::io::Result<Vec<ProcessRecord>> {
    // SAFETY: getuid has no preconditions.
    let uid = unsafe { libc::getuid() };
    let mut records = Vec::new();
    for entry in std::fs::read_dir("/proc")? {
        let Ok(entry) = entry else { continue };
        let Some(pid) = entry
            .file_name()
            .to_str()
            .and_then(|name| name.parse().ok())
        else {
            continue;
        };
        records.extend(process_record(pid).filter(|record| record.uid == uid));
    }
    Ok(records)
}

pub(crate) fn process_record(pid: u32) -> Option<ProcessRecord> {
    use std::os::unix::fs::MetadataExt;

    let stat = std::fs::read_to_string(format!("/proc/{pid}/stat")).ok()?;
    // The effective uid owns /proc/<pid> for ordinary (dumpable) processes.
    let uid = std::fs::metadata(format!("/proc/{pid}")).ok()?.uid();
    record_from_stat(pid, uid, &stat)
}

fn record_from_stat(pid: u32, uid: u32, stat: &str) -> Option<ProcessRecord> {
    // "pid (comm) state ppid pgrp session ... starttime", and comm may contain
    // spaces and parentheses.
    let fields: Vec<&str> = stat
        .get(stat.rfind(')')? + 2..)?
        .split_whitespace()
        .collect();
    if matches!(*fields.first()?, "Z" | "X" | "x") {
        return None;
    }
    Some(ProcessRecord {
        pid,
        parent: fields.get(1)?.parse().ok()?,
        group: fields.get(2)?.parse().ok()?,
        session: fields.get(3)?.parse().ok()?,
        uid,
        start: fields.get(19)?.parse().ok()?,
    })
}

#[cfg(test)]
mod tests {
    use super::record_from_stat;

    #[test]
    fn stat_with_parentheses_in_the_name_is_parsed() {
        let stat = "42 (a) b) S 7 40 39 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 12345 0";
        let record = record_from_stat(42, 1000, stat).unwrap();
        assert_eq!(
            (record.parent, record.group, record.session, record.start),
            (7, 40, 39, 12345)
        );
    }

    #[test]
    fn zombies_are_left_out() {
        let stat = "42 (x) Z 7 40 39 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 12345 0";
        assert!(record_from_stat(42, 1000, stat).is_none());
    }
}
