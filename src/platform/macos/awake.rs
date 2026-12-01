//! Sleep assertions, the battery and heat. An assertion ends with its process, also
//! at a crash, so nothing here can stay on.

use std::ffi::{c_char, c_void, CStr};
use std::io;
use std::path::Path;

use crate::awake::guard::Guard;
use crate::awake::{Hold, PowerService, Source};

type CfRef = *const c_void;

const UTF8: u32 = 0x0800_0100;
const LEVEL_ON: u32 = 255;
/// kOSThermalPressureLevelHeavy, the first level that is more than moderate.
const HEAVY: u64 = 2;

#[link(name = "IOKit", kind = "framework")]
unsafe extern "C" {
    fn IOPMAssertionCreateWithName(kind: CfRef, level: u32, name: CfRef, id: *mut u32) -> i32;
    fn IOPMAssertionRelease(id: u32) -> i32;
    fn IOPSCopyPowerSourcesInfo() -> CfRef;
    fn IOPSCopyPowerSourcesList(blob: CfRef) -> CfRef;
    fn IOPSGetPowerSourceDescription(blob: CfRef, source: CfRef) -> CfRef;
    fn IOPSGetProvidingPowerSourceType(blob: CfRef) -> CfRef;
}

#[link(name = "CoreFoundation", kind = "framework")]
unsafe extern "C" {
    fn CFRelease(value: CfRef);
    fn CFStringCreateWithCString(allocator: CfRef, text: *const c_char, encoding: u32) -> CfRef;
    fn CFEqual(one: CfRef, other: CfRef) -> u8;
    fn CFArrayGetCount(array: CfRef) -> isize;
    fn CFArrayGetValueAtIndex(array: CfRef, index: isize) -> CfRef;
    fn CFDictionaryGetValue(dictionary: CfRef, key: CfRef) -> CfRef;
    fn CFNumberGetValue(number: CfRef, kind: isize, value: *mut c_void) -> u8;
    fn CFGetTypeID(value: CfRef) -> usize;
    fn CFNumberGetTypeID() -> usize;
}

unsafe extern "C" {
    fn notify_register_check(name: *const c_char, token: *mut i32) -> u32;
    fn notify_get_state(token: i32, state: *mut u64) -> u32;
    fn notify_cancel(token: i32) -> u32;
}

/// A value that was given to us to release.
struct Owned(CfRef);

impl Owned {
    fn new(value: CfRef) -> Option<Self> {
        (!value.is_null()).then_some(Self(value))
    }

    fn text(text: &CStr) -> Option<Self> {
        Self::new(unsafe { CFStringCreateWithCString(std::ptr::null(), text.as_ptr(), UTF8) })
    }
}

impl Drop for Owned {
    fn drop(&mut self) {
        unsafe { CFRelease(self.0) };
    }
}

struct Assertion(u32);

impl Assertion {
    fn new(kind: &CStr, name: &CStr) -> io::Result<Self> {
        let failed = || io::Error::other("no assertion");
        let kind = Owned::text(kind).ok_or_else(failed)?;
        let name = Owned::text(name).ok_or_else(failed)?;
        let mut id = 0;
        match unsafe { IOPMAssertionCreateWithName(kind.0, LEVEL_ON, name.0, &mut id) } {
            0 => Ok(Self(id)),
            code => Err(io::Error::other(format!("no assertion: {code:#x}"))),
        }
    }
}

impl Drop for Assertion {
    fn drop(&mut self) {
        let code = unsafe { IOPMAssertionRelease(self.0) };
        if code != 0 {
            tracing::warn!(code, "assertion not released");
        }
    }
}

pub(crate) struct MacPower {
    system: Option<Assertion>,
    display: Option<Assertion>,
    lid: Guard,
}

impl MacPower {
    pub(crate) fn new(dir: &Path) -> Self {
        Self {
            system: None,
            display: None,
            lid: Guard::open(dir),
        }
    }
}

impl PowerService for MacPower {
    fn hold(&mut self, hold: Hold) -> Hold {
        Hold {
            system: set(
                &mut self.system,
                hold.system,
                c"PreventUserIdleSystemSleep",
                c"Orchestrator: agents work",
            ),
            display: set(
                &mut self.display,
                hold.display,
                c"PreventUserIdleDisplaySleep",
                c"Orchestrator: display on",
            ),
            lid: self.lid.hold(hold.lid),
        }
    }

    fn source(&mut self) -> Source {
        // For tests on a real runtime, wherever the Mac gets its power from.
        #[cfg(debug_assertions)]
        if let Some(path) = std::env::var_os("ORCHESTRATOR_RT_TEST_SOURCE") {
            let text = std::fs::read_to_string(path).unwrap_or_default();
            return match text.trim().parse() {
                Ok(percent) => Source::Battery(Some(percent)),
                Err(_) => Source::Mains,
            };
        }
        unsafe { source() }
    }

    fn lid_state(&self) -> crate::awake::guard::State {
        self.lid.state()
    }

    fn is_unsettled(&self) -> bool {
        self.lid.is_unsettled()
    }

    fn steps(&mut self) -> Vec<&'static str> {
        self.lid.steps()
    }

    fn has_lid(&self) -> bool {
        crate::awake::guard::is_available()
    }

    fn is_hot(&mut self) -> bool {
        // Not known is not cool.
        thermal_level().is_none_or(|level| level >= HEAVY)
    }
}

fn set(slot: &mut Option<Assertion>, on: bool, kind: &CStr, name: &CStr) -> bool {
    if !on {
        *slot = None;
    } else if slot.is_none() {
        match Assertion::new(kind, name) {
            Ok(assertion) => *slot = Some(assertion),
            Err(err) => tracing::debug!(%err, "sleep not held"),
        }
    }
    slot.is_some()
}

fn thermal_level() -> Option<u64> {
    let mut token = 0;
    let mut state = 0;
    unsafe {
        let name = c"com.apple.system.thermalpressurelevel";
        if notify_register_check(name.as_ptr(), &mut token) != 0 {
            return None;
        }
        let read = notify_get_state(token, &mut state);
        notify_cancel(token);
        (read == 0).then_some(state)
    }
}

unsafe fn source() -> Source {
    let Some(blob) = Owned::new(IOPSCopyPowerSourcesInfo()) else {
        return Source::Battery(None);
    };
    let Some(mains) = Owned::text(c"AC Power") else {
        return Source::Battery(None);
    };
    let providing = IOPSGetProvidingPowerSourceType(blob.0);
    if !providing.is_null() && CFEqual(providing, mains.0) != 0 {
        return Source::Mains;
    }
    Source::Battery(percent(&blob))
}

unsafe fn percent(blob: &Owned) -> Option<u8> {
    let list = Owned::new(IOPSCopyPowerSourcesList(blob.0))?;
    let kind = Owned::text(c"Type")?;
    let battery = Owned::text(c"InternalBattery")?;
    for index in 0..CFArrayGetCount(list.0) {
        let each = IOPSGetPowerSourceDescription(blob.0, CFArrayGetValueAtIndex(list.0, index));
        if each.is_null() {
            continue;
        }
        let found = CFDictionaryGetValue(each, kind.0);
        if found.is_null() || CFEqual(found, battery.0) == 0 {
            continue;
        }
        let now = number(each, c"Current Capacity")?;
        let max = number(each, c"Max Capacity")?;
        if max <= 0 {
            return None;
        }
        return Some((now.max(0) * 100 / max).min(100) as u8);
    }
    None
}

unsafe fn number(dictionary: CfRef, key: &CStr) -> Option<i64> {
    const SINT64: isize = 4;
    let key = Owned::text(key)?;
    let value = CFDictionaryGetValue(dictionary, key.0);
    if value.is_null() || CFGetTypeID(value) != CFNumberGetTypeID() {
        return None;
    }
    let mut number = 0_i64;
    let read = CFNumberGetValue(value, SINT64, std::ptr::from_mut(&mut number).cast());
    (read != 0).then_some(number)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn listed(name: &str) -> bool {
        let output = std::process::Command::new("/usr/bin/pmset")
            .args(["-g", "assertions"])
            .output()
            .unwrap();
        let pid = format!("pid {}(", std::process::id());
        String::from_utf8_lossy(&output.stdout)
            .lines()
            .any(|line| line.contains(&pid) && line.contains(name))
    }

    #[test]
    fn the_mac_lists_what_is_held_and_no_longer_what_was_released() {
        let mut power = MacPower::new(Path::new("/nonexistent"));
        power.hold(Hold {
            system: true,
            ..Hold::default()
        });
        assert!(listed("PreventUserIdleSystemSleep"));
        assert!(!listed("PreventUserIdleDisplaySleep"));
        power.hold(Hold::default());
        assert!(!listed("PreventUserIdleSystemSleep"));
    }

    #[test]
    fn dropping_the_service_releases() {
        let mut power = MacPower::new(Path::new("/nonexistent"));
        power.hold(Hold {
            system: true,
            ..Hold::default()
        });
        drop(power);
        assert!(!listed("PreventUserIdleSystemSleep"));
    }

    #[test]
    fn the_lid_is_refused_and_the_rest_is_held() {
        let mut power = MacPower::new(Path::new("/nonexistent"));
        let held = power.hold(Hold {
            system: true,
            display: false,
            lid: true,
        });
        assert!(held.system && !held.lid);
        assert!(listed("PreventUserIdleSystemSleep"));
    }

    #[test]
    fn the_battery_and_heat_can_be_read() {
        let mut power = MacPower::new(Path::new("/nonexistent"));
        if let Source::Battery(Some(percent)) = power.source() {
            assert!(percent <= 100);
        }
        assert!(thermal_level().is_some());
    }
}
