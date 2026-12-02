//! `awake`, see `crate::awake`.

use clap::{Arg, ArgAction, Command};

use crate::api::schema::{AwakeInfo, AwakeMode, AwakeSetParams, EmptyParams, Method, Request};

fn switch(name: &'static str, help: &'static str) -> Arg {
    Arg::new(name)
        .long(name)
        .value_name("on|off")
        .value_parser(["on", "off"])
        .num_args(0..=1)
        .require_equals(true)
        .default_missing_value("on")
        .help(help)
}

pub(super) fn command() -> Command {
    Command::new("awake")
        .about("Whether the Mac stays awake")
        .override_usage(
            "orchestrator awake [off|while-working|always|for <TIME>|until <HH:MM>] [--display[=off]] [--lid[=off]] [--lid-on-battery[=off]]",
        )
        .arg(
            Arg::new("mode")
                .value_name("MODE")
                .value_parser(["off", "while-working", "always", "for", "until"]),
        )
        .arg(Arg::new("time").value_name("TIME").requires("mode"))
        .arg(switch("display", "Keep the display on too"))
        .arg(switch("lid", "Also with the lid closed"))
        .arg(switch("lid-on-battery", "Also with the lid closed on battery"))
        .arg(
            Arg::new("json")
                .long("json")
                .action(ArgAction::SetTrue)
                .help("Print JSON"),
        )
}

pub(super) fn run_command(args: &[String]) -> std::io::Result<i32> {
    let found = match super::tasks::matches(command(), args) {
        Ok(found) => found,
        Err(error) => return super::print_clap_error(&error),
    };
    let on = |name: &str| found.get_one::<String>(name).map(|value| value == "on");
    let time = found.get_one::<String>("time").map(String::as_str);
    let mode = found.get_one::<String>("mode").map(String::as_str);
    let (mode, until_ms) = match parsed(mode, time, now_ms()) {
        Ok(parsed) => parsed,
        Err(text) => {
            eprintln!("{text}");
            return Ok(2);
        }
    };
    let params = AwakeSetParams {
        mode,
        until_ms,
        display: on("display"),
        lid: on("lid"),
        lid_on_battery: on("lid-on-battery"),
        caller_pid: None,
    };
    let method = if params == AwakeSetParams::default() {
        Method::AwakeGet(EmptyParams::default())
    } else {
        Method::AwakeSet(params)
    };
    let response = super::send_request(&Request {
        id: "cli:awake".into(),
        method,
    })?;
    if found.get_flag("json") || response.get("error").is_some() {
        return super::print_response(&response);
    }
    let info: AwakeInfo = serde_json::from_value(response["result"]["awake"].clone())
        .map_err(std::io::Error::other)?;
    println!("{}", shown(&info));
    Ok(0)
}

fn parsed(
    mode: Option<&str>,
    time: Option<&str>,
    now: u64,
) -> Result<(Option<AwakeMode>, Option<u64>), String> {
    let plain = |mode| match time {
        None => Ok((Some(mode), None)),
        Some(_) => Err("a time goes only with for and until".to_owned()),
    };
    match (mode, time) {
        (None, _) => Ok((None, None)),
        (Some("off"), _) => plain(AwakeMode::Off),
        (Some("while-working"), _) => plain(AwakeMode::WhileWorking),
        (Some("always"), _) => plain(AwakeMode::Always),
        (Some("for"), Some(time)) => {
            let length = length_ms(time).ok_or("a time is like 90m or 2h")?;
            Ok((Some(AwakeMode::Until), now.checked_add(length)))
        }
        (Some("until"), Some(time)) => {
            let end = next_time(time, now).ok_or("a time of day is like 18:30")?;
            Ok((Some(AwakeMode::Until), Some(end)))
        }
        _ => Err("for needs a time like 2h, until one like 18:30".into()),
    }
}

fn length_ms(text: &str) -> Option<u64> {
    let (number, minute) = match text.strip_suffix('h') {
        Some(hours) => (hours, 60),
        None => (text.strip_suffix('m')?, 1),
    };
    if number.is_empty() || !number.bytes().all(|byte| byte.is_ascii_digit()) {
        return None;
    }
    let length = number.parse::<u64>().ok()?.checked_mul(minute * 60_000)?;
    (length > 0 && length <= crate::awake::MAX_TIME_MS).then_some(length)
}

fn hour_and_minute(text: &str) -> Option<(i32, i32)> {
    let (hour, minute) = text.split_once(':')?;
    let digits = |part: &str, longest| {
        ((1..=longest).contains(&part.len()) && part.bytes().all(|byte| byte.is_ascii_digit()))
            .then(|| part.parse::<i32>().ok())
            .flatten()
    };
    let (hour, minute) = (digits(hour, 2)?, digits(minute, 2)?);
    (hour < 24 && minute < 60).then_some((hour, minute))
}

/// The next time the clock on the wall shows it.
#[cfg(unix)]
fn next_time(text: &str, now: u64) -> Option<u64> {
    let (hour, minute) = hour_and_minute(text)?;
    let seconds = libc::time_t::try_from(now / 1000).ok()?;
    for day in 0..=1 {
        let mut local: libc::tm = unsafe { std::mem::zeroed() };
        if unsafe { libc::localtime_r(&seconds, &mut local) }.is_null() {
            return None;
        }
        local.tm_mday += day;
        local.tm_hour = hour;
        local.tm_min = minute;
        local.tm_sec = 0;
        local.tm_isdst = -1;
        let end = u64::try_from(unsafe { libc::mktime(&mut local) }).ok()? * 1000;
        if end > now {
            return Some(end);
        }
    }
    None
}

#[cfg(not(unix))]
fn next_time(_text: &str, _now: u64) -> Option<u64> {
    None
}

fn shown(info: &AwakeInfo) -> String {
    let mode = match info.mode {
        AwakeMode::Off => "off".into(),
        AwakeMode::WhileWorking => "while agents work".into(),
        AwakeMode::Always => "always".into(),
        AwakeMode::Until => {
            let left = info.until_ms.unwrap_or_default().saturating_sub(now_ms());
            format!("{} minutes more", left.div_ceil(60_000))
        }
    };
    let mut text = mode;
    if info.display {
        text.push_str(", display on");
    }
    if info.lid {
        text.push_str(if info.lid_on_battery {
            ", lid closed too, also on battery"
        } else {
            ", lid closed too"
        });
    }
    text.push_str(&if info.awake_now && !info.holders.is_empty() {
        let names: Vec<_> = info.holders.iter().map(|name| plain(name)).collect();
        format!(" (awake now: {})", names.join(", "))
    } else if info.awake_now {
        " (awake now)".into()
    } else {
        format!(" (may sleep now{})", reason(info.awake_why.as_deref()))
    });
    if info.lid_not_released {
        text.push_str("\nThe closed lid is NOT released, the Mac may stay awake when closed.");
    } else if info.lid && info.lid_now {
        text.push_str("\nThe closed lid is held.");
    } else if info.lid {
        let why = reason(info.lid_why.as_deref());
        text.push_str(&format!("\nThe closed lid is not held{why}."));
    }
    text
}

fn reason(why: Option<&str>) -> &'static str {
    match why {
        Some("low_battery") => ", the battery is low",
        Some("on_battery") => ", on battery",
        Some("hot") => ", the Mac is hot",
        Some("no_work") => ", nobody works",
        Some("not_yet") => ", not yet",
        _ => "",
    }
}

/// A name that an agent gave itself, for a terminal.
fn plain(name: &str) -> String {
    name.chars()
        .filter(|c| !c.is_control() && !matches!(c, '\u{200b}'..='\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}'))
        .take(64)
        .collect()
}

fn now_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |elapsed| elapsed.as_millis() as u64)
}

#[cfg(test)]
mod tests {
    use super::*;

    const NOW: u64 = 1_800_000_000_000;

    /// Finding 73. What is held and why, beside what is chosen.
    #[test]
    fn the_command_says_what_is_held() {
        let mut info = AwakeInfo {
            mode: AwakeMode::WhileWorking,
            until_ms: None,
            display: false,
            lid: true,
            lid_on_battery: false,
            awake_now: true,
            display_now: false,
            lid_now: false,
            holders: vec!["a\u{1b}[31m\u{202e}".into(), "b (waits)".into()],
            awake_why: None,
            lid_why: Some("on_battery".into()),
            lid_not_released: false,
            lid_available: true,
        };
        let text = shown(&info);
        assert!(text.contains("(awake now: a[31m, b (waits))"), "{text}");
        assert!(
            text.ends_with("The closed lid is not held, on battery."),
            "{text}"
        );
        info.lid_now = true;
        assert!(shown(&info).ends_with("The closed lid is held."));
        info.lid_not_released = true;
        info.lid = false;
        assert!(shown(&info).contains("NOT released"));
        info.awake_now = false;
        info.awake_why = Some("low_battery".into());
        assert!(shown(&info).contains("(may sleep now, the battery is low)"));
    }

    #[test]
    fn lengths_are_read_and_nonsense_is_not() {
        assert_eq!(length_ms("90m"), Some(90 * 60_000));
        assert_eq!(length_ms("2h"), Some(2 * 60 * 60_000));
        for text in [
            "",
            "h",
            "m",
            "0m",
            "2",
            "-1h",
            "+1h",
            "1.5h",
            " 2h",
            "2 h",
            "2H",
            "169h",
            "99999999999999999999h",
            "18446744073709551615m",
            "٢h",
            "2h\u{0}",
            "\u{202e}2h",
        ] {
            assert_eq!(length_ms(text), None, "{text:?}");
        }
    }

    #[test]
    fn a_time_of_day_is_read_and_nonsense_is_not() {
        assert_eq!(hour_and_minute("18:30"), Some((18, 30)));
        assert_eq!(hour_and_minute("0:00"), Some((0, 0)));
        for text in [
            "",
            ":",
            "24:00",
            "12:60",
            "-1:00",
            "012:00",
            "12",
            "12:00:00",
            "1\u{662}:00",
        ] {
            assert_eq!(hour_and_minute(text), None, "{text:?}");
        }
    }

    #[cfg(unix)]
    #[test]
    fn the_next_time_is_ahead_and_within_a_day() {
        // One day may have 25 hours.
        for text in ["0:00", "6:15", "12:00", "23:59"] {
            let end = next_time(text, NOW).unwrap();
            assert!(end > NOW && end - NOW <= 25 * 60 * 60_000, "{text}");
        }
    }

    #[test]
    fn a_time_goes_only_with_for_and_until() {
        assert!(parsed(Some("always"), Some("2h"), NOW).is_err());
        assert!(parsed(Some("for"), None, NOW).is_err());
        assert!(parsed(Some("until"), Some("2h"), NOW).is_err());
        assert_eq!(
            parsed(Some("for"), Some("2h"), NOW),
            Ok((Some(AwakeMode::Until), Some(NOW + 2 * 60 * 60_000)))
        );
        assert_eq!(parsed(None, None, NOW), Ok((None, None)));
    }
}
