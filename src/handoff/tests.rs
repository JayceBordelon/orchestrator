use std::collections::HashMap;
use std::sync::{Arc, Barrier};

use super::*;

struct TempDir(PathBuf);

impl TempDir {
    fn new() -> Self {
        static SEQUENCE: AtomicU32 = AtomicU32::new(0);
        let path = std::env::temp_dir().join(format!(
            "handoff-test-{}-{}",
            std::process::id(),
            SEQUENCE.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir(&path).unwrap();
        Self(path)
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn resolve(env: &[(&str, &str)]) -> io::Result<PathBuf> {
    let env: HashMap<String, OsString> = env
        .iter()
        .map(|(name, value)| (name.to_string(), OsString::from(value)))
        .collect();
    resolve_dir(&|name| env.get(name).cloned())
}

#[cfg(unix)]
#[test]
fn resolves_the_directory_in_macos_and_linux_environments() {
    let default = |home: &str| {
        PathBuf::from(home)
            .join(".local/state")
            .join(APP_DIR_NAME)
            .join("handoffs")
    };
    for home in ["/Users/me", "/home/me", "/root", "/home/with space"] {
        assert_eq!(resolve(&[("HOME", home)]).unwrap(), default(home));
        // Empty and relative XDG values count as unset.
        for xdg in ["", "state"] {
            assert_eq!(
                resolve(&[("HOME", home), ("XDG_STATE_HOME", xdg)]).unwrap(),
                default(home)
            );
        }
    }
    assert_eq!(
        resolve(&[("HOME", "/home/me"), ("XDG_STATE_HOME", "/xdg")]).unwrap(),
        Path::new("/xdg").join(APP_DIR_NAME).join("handoffs")
    );
    assert_eq!(
        resolve(&[
            ("HOME", "/home/me"),
            ("XDG_STATE_HOME", "/xdg"),
            (DIR_ENV_VAR, "/elsewhere")
        ])
        .unwrap(),
        Path::new("/elsewhere")
    );
    assert_eq!(
        resolve(&[("HOME", "/home/me"), (DIR_ENV_VAR, "~/notes")]).unwrap(),
        Path::new("/home/me/notes")
    );
    assert_eq!(
        resolve(&[("HOME", "/home/me"), (DIR_ENV_VAR, "")]).unwrap(),
        default("/home/me")
    );
    // An explicit directory needs no HOME, as in a bare container.
    assert_eq!(
        resolve(&[(DIR_ENV_VAR, "/elsewhere")]).unwrap(),
        Path::new("/elsewhere")
    );
    // The variable's name of before the rename. Today's wins.
    let old = crate::old_name::HANDOFF_DIR_ENV_VAR;
    assert_eq!(
        resolve(&[(old, "/elsewhere")]).unwrap(),
        Path::new("/elsewhere")
    );
    assert_eq!(
        resolve(&[(old, "/elsewhere"), (DIR_ENV_VAR, "/here")]).unwrap(),
        Path::new("/here")
    );
    assert!(resolve(&[("HOME", "/home/me"), (DIR_ENV_VAR, "rel")]).is_err());
    assert!(resolve(&[]).is_err());
}

#[cfg(unix)]
#[test]
fn directory_and_files_are_private() {
    use std::os::unix::fs::PermissionsExt as _;
    let mode = |path: &Path| fs::metadata(path).unwrap().permissions().mode() & 0o777;

    let temp = TempDir::new();
    let dir = temp.0.join("state/handoffs");
    let path = write_in(&dir, "# one\n").unwrap();
    assert_eq!(mode(&dir), 0o700);
    assert_eq!(mode(&path), 0o600);
    let Consumed::Used(used) = consume_in(&dir, &path).unwrap() else {
        panic!("not consumed");
    };
    assert_eq!(mode(&used), 0o600);
}

#[cfg(unix)]
#[test]
fn refuses_what_others_could_have_planted() {
    use std::os::unix::fs::{symlink, PermissionsExt as _};
    let chmod = |path: &Path, mode| {
        fs::set_permissions(path, fs::Permissions::from_mode(mode)).unwrap();
    };

    let temp = TempDir::new();
    let dir = temp.0.join("handoffs");
    let ours = write_in(&dir, "# ours\n").unwrap();

    let planted = dir.join("handoff-99999999T000000.000000000Z-1-0000.md");
    fs::write(&planted, "# planted").unwrap();
    chmod(&planted, 0o666);
    assert_eq!(latest_in(&dir).unwrap().as_ref(), Some(&ours));
    assert!(consume_in(&dir, &planted).is_err());

    fs::remove_file(&planted).unwrap();
    let outside = temp.0.join("outside.md");
    fs::write(&outside, "# outside").unwrap();
    symlink(&outside, &planted).unwrap();
    assert_eq!(latest_in(&dir).unwrap().as_ref(), Some(&ours));
    assert!(consume_in(&dir, &planted).is_err());

    chmod(&dir, 0o777);
    assert!(latest_in(&dir).is_err());
    assert!(write_in(&dir, "# two\n").is_err());
    assert!(consume_in(&dir, &ours).is_err());
    chmod(&dir, 0o700);
}

#[test]
fn write_keeps_the_text_and_leaves_no_temporary_files() {
    let temp = TempDir::new();
    let dir = temp.0.join("handoffs");
    let text = "# Handoff\n\n$HOME `ticks` \u{1f600}\n";
    let path = write_in(&dir, text).unwrap();
    assert_eq!(fs::read_to_string(&path).unwrap(), text);
    let names: Vec<_> = fs::read_dir(&dir)
        .unwrap()
        .map(|file| file.unwrap().path())
        .collect();
    assert_eq!(names, [path]);
}

#[test]
fn write_rejects_empty_and_oversized_text_before_touching_the_disk() {
    let temp = TempDir::new();
    let dir = temp.0.join("handoffs");
    assert!(write_in(&dir, " \n").is_err());
    assert!(write_in(&dir, &"x".repeat(MAX_BYTES + 1)).is_err());
    assert!(!dir.exists());
}

#[test]
fn readers_never_see_a_partial_handoff() {
    let temp = TempDir::new();
    let dir = temp.0.join("handoffs");
    let text = "x".repeat(512 * 1024);
    std::thread::scope(|scope| {
        let writer = scope.spawn(|| {
            for _ in 0..20 {
                write_in(&dir, &text).unwrap();
            }
        });
        let mut seen = 0;
        while !writer.is_finished() || seen == 0 {
            if dir.exists() {
                if let Some(path) = latest_in(&dir).unwrap() {
                    assert_eq!(fs::metadata(path).unwrap().len(), text.len() as u64);
                    seen += 1;
                }
            }
        }
    });
    assert_eq!(list_in(&dir).unwrap().len(), 20);
}

#[test]
fn a_leftover_temporary_file_is_not_a_handoff() {
    let temp = TempDir::new();
    let dir = temp.0.join("handoffs");
    create_private_dir(&dir).unwrap();
    write_temp(&dir, &new_file_name(), b"# half", 0o600).unwrap();
    assert_eq!(latest_in(&dir).unwrap(), None);
}

#[test]
fn latest_is_the_newest_unused_and_list_is_oldest_first() {
    let temp = TempDir::new();
    let dir = temp.0.join("handoffs");
    assert_eq!(latest_in(&dir).unwrap(), None);
    let first = write_in(&dir, "# 1").unwrap();
    let second = write_in(&dir, "# 2").unwrap();
    assert_eq!(latest_in(&dir).unwrap().as_ref(), Some(&second));

    let Consumed::Used(used) = consume_in(&dir, &second).unwrap() else {
        panic!("not consumed");
    };
    assert!(used.to_str().unwrap().ends_with(".used.md"));
    assert_eq!(fs::read_to_string(&used).unwrap(), "# 2");
    assert_eq!(latest_in(&dir).unwrap().as_ref(), Some(&first));
    let entry = |path: &Path, used| Entry {
        path: path.to_owned(),
        used,
    };
    assert_eq!(
        list_in(&dir).unwrap(),
        [entry(&first, false), entry(&used, true)]
    );
    // Again by either name, and by bare name.
    assert_eq!(consume_in(&dir, &second).unwrap(), Consumed::AlreadyUsed);
    assert_eq!(consume_in(&dir, &used).unwrap(), Consumed::AlreadyUsed);
    let name = Path::new(first.file_name().unwrap());
    assert!(matches!(consume_in(&dir, name).unwrap(), Consumed::Used(_)));
}

#[test]
fn consume_only_touches_handoffs_in_the_directory() {
    let temp = TempDir::new();
    let dir = temp.0.join("handoffs");
    write_in(&dir, "# 1").unwrap();
    let outside = temp.0.join("handoff-x.md");
    let other = dir.join("notes.md");
    for path in [&outside, &other] {
        fs::write(path, "mine").unwrap();
        assert!(consume_in(&dir, path).is_err());
        assert_eq!(fs::read_to_string(path).unwrap(), "mine");
    }
    assert!(consume_in(&dir, Path::new("../handoff-x.md")).is_err());
    assert!(consume_in(&dir, Path::new("handoff-missing.md")).is_err());
}

#[test]
fn concurrent_consumers_get_it_exactly_once() {
    let temp = TempDir::new();
    let dir = temp.0.join("handoffs");
    for _ in 0..200 {
        let path = write_in(&dir, "# once").unwrap();
        let barrier = Arc::new(Barrier::new(2));
        let callers: Vec<_> = (0..2)
            .map(|_| {
                let (dir, path, barrier) = (dir.clone(), path.clone(), barrier.clone());
                std::thread::spawn(move || {
                    barrier.wait();
                    consume_in(&dir, &path).unwrap()
                })
            })
            .collect();
        let results: Vec<_> = callers
            .into_iter()
            .map(|caller| caller.join().unwrap())
            .collect();
        let used = results
            .iter()
            .filter(|result| matches!(result, Consumed::Used(_)))
            .count();
        assert_eq!(used, 1, "{results:?}");
    }
}

#[test]
fn skill_is_installed_then_left_alone_then_refreshed() {
    let temp = TempDir::new();
    let target = temp.0.join("skills/teardown/SKILL.md");
    assert_eq!(
        install_skill_in(&temp.0).unwrap(),
        SkillInstall::Installed(target.clone())
    );
    assert_eq!(fs::read_to_string(&target).unwrap(), TEARDOWN_SKILL);
    assert_eq!(
        install_skill_in(&temp.0).unwrap(),
        SkillInstall::Unchanged(target.clone())
    );

    // One of before the rename is ours as well.
    for marker in [SKILL_MARKER, crate::old_name::SKILL_MARKER] {
        fs::write(
            &target,
            format!("---\nname: teardown\n---\n{marker}\nold\n"),
        )
        .unwrap();
        assert_eq!(
            install_skill_in(&temp.0).unwrap(),
            SkillInstall::Refreshed(target.clone())
        );
        assert_eq!(fs::read_to_string(&target).unwrap(), TEARDOWN_SKILL);
    }
    let files = fs::read_dir(target.parent().unwrap()).unwrap().count();
    assert_eq!(files, 1);
}

#[test]
fn skill_installer_never_overwrites_a_users_file() {
    let temp = TempDir::new();
    let target = temp.0.join("skills/teardown/SKILL.md");
    fs::create_dir_all(target.parent().unwrap()).unwrap();
    let without_marker = TEARDOWN_SKILL.replace(SKILL_MARKER, "");
    let quoting_the_marker = format!("My notes on `{SKILL_MARKER}` here\n");
    for mine in [
        &b"my own skill"[..],
        b"",
        b"\xff\xfe not text",
        without_marker.as_bytes(),
        quoting_the_marker.as_bytes(),
    ] {
        fs::write(&target, mine).unwrap();
        assert_eq!(
            install_skill_in(&temp.0).unwrap(),
            SkillInstall::UserOwned(target.clone())
        );
        assert_eq!(fs::read(&target).unwrap(), mine);
    }
}

#[cfg(unix)]
#[test]
fn skill_installer_never_follows_or_replaces_a_symlink() {
    use std::os::unix::fs::symlink;
    let temp = TempDir::new();
    let target = temp.0.join("skills/teardown/SKILL.md");
    fs::create_dir_all(target.parent().unwrap()).unwrap();
    let mine = temp.0.join("dotfiles-skill.md");
    for contents in ["mine".to_owned(), format!("{SKILL_MARKER}\nold")] {
        fs::write(&mine, &contents).unwrap();
        let _ = fs::remove_file(&target);
        symlink(&mine, &target).unwrap();
        assert_eq!(
            install_skill_in(&temp.0).unwrap(),
            SkillInstall::UserOwned(target.clone())
        );
        assert!(fs::symlink_metadata(&target).unwrap().is_symlink());
        assert_eq!(fs::read_to_string(&mine).unwrap(), contents);
    }
    // A dangling link is the user's too.
    fs::remove_file(&mine).unwrap();
    assert_eq!(
        install_skill_in(&temp.0).unwrap(),
        SkillInstall::UserOwned(target)
    );
    assert!(!mine.exists());
}

#[test]
fn concurrent_installers_agree() {
    let temp = TempDir::new();
    let barrier = Barrier::new(4);
    std::thread::scope(|scope| {
        for _ in 0..4 {
            scope.spawn(|| {
                barrier.wait();
                install_skill_in(&temp.0).unwrap();
            });
        }
    });
    let dir = temp.0.join("skills/teardown");
    assert_eq!(
        fs::read_to_string(dir.join("SKILL.md")).unwrap(),
        TEARDOWN_SKILL
    );
    assert_eq!(fs::read_dir(dir).unwrap().count(), 1);
}

#[test]
fn skill_text_is_portable() {
    let skill = TEARDOWN_SKILL;
    assert!(skill.starts_with("---\nname: teardown\n"));
    assert!(is_ours(skill.as_bytes()));
    for machine_path in [
        "/Users", "/home/", "/private", "/tmp", "/opt", "/usr", "/var", "/etc", "~/", "$HOME",
        ".config", ".claude", "Library/",
    ] {
        assert!(!skill.contains(machine_path), "contains {machine_path}");
    }
    // Tools a machine may not have.
    for tool in ["jq ", "python", "pkill", "killall", "kill -"] {
        assert!(!skill.contains(tool), "contains {tool}");
    }
    // House style.
    assert!(!skill.contains('\u{2014}') && !skill.contains(';'));
}

#[test]
fn the_path_given_to_the_next_session_outlives_the_claim() {
    let dir = TempDir::new();
    let path = write_in(&dir.0, "# Handoff").unwrap();
    let readable = readable_in(&dir.0, &path).unwrap();
    // Until the delivery is confirmed the handoff stays unused.
    assert_eq!(latest_in(&dir.0).unwrap(), Some(path.clone()));
    assert_eq!(readable_in(&dir.0, &path).unwrap(), readable);
    assert_eq!(
        consume_in(&dir.0, &path).unwrap(),
        Consumed::Used(readable.clone())
    );
    assert_eq!(std::fs::read_to_string(&readable).unwrap(), "# Handoff");
    assert_eq!(latest_in(&dir.0).unwrap(), None);
    assert_eq!(consume_in(&dir.0, &path).unwrap(), Consumed::AlreadyUsed);
}
