use super::{all_pids, bsdinfo_start_token, process_bsdinfo};
use crate::platform::ProcessRecord;

/// One record per live process of this user. Zombies are left out: they are
/// already dead and only wait for their parent.
pub(crate) fn process_table() -> std::io::Result<Vec<ProcessRecord>> {
    // SAFETY: getuid has no preconditions.
    let uid = unsafe { libc::getuid() };
    let records: Vec<_> = all_pids()
        .into_iter()
        .filter_map(process_record)
        .filter(|record| record.uid == uid)
        .collect();
    if records.is_empty() {
        return Err(std::io::Error::other("could not read the process list"));
    }
    Ok(records)
}

pub(crate) fn process_record(pid: u32) -> Option<ProcessRecord> {
    let info = process_bsdinfo(pid)?;
    if info.pbi_status == libc::SZOMB {
        return None;
    }
    // SAFETY: getsid only reads kernel state.
    let sid = unsafe { libc::getsid(pid as libc::pid_t) };
    Some(ProcessRecord {
        pid,
        parent: info.pbi_ppid,
        group: info.pbi_pgid,
        session: u32::try_from(sid).unwrap_or(0),
        uid: info.pbi_uid,
        start: bsdinfo_start_token(&info),
    })
}
