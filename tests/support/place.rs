//! The folder of a test.
//!
//! One with the number of the process in its name came again with the number: a server
//! then restored the session that an earlier failed test had left in it.

use std::fs;
use std::io;
use std::path::{Path, PathBuf};

/// A folder of this test alone, in `/tmp` so that socket paths in it stay short.
#[allow(dead_code)]
pub fn new(prefix: &str) -> PathBuf {
    #[cfg(unix)]
    let parent = PathBuf::from("/tmp");
    #[cfg(not(unix))]
    let parent = std::env::temp_dir();
    new_in(&parent, prefix)
}

#[allow(dead_code)]
pub fn new_in(parent: &Path, prefix: &str) -> PathBuf {
    make(parent, || format!("{prefix}-{}", nobody_can_guess()))
}

/// The first of these names that is not there. What is there is never taken.
pub fn make(parent: &Path, mut name: impl FnMut() -> String) -> PathBuf {
    loop {
        let dir = parent.join(name());
        #[allow(unused_mut)]
        let mut builder = fs::DirBuilder::new();
        #[cfg(unix)]
        std::os::unix::fs::DirBuilderExt::mode(&mut builder, 0o700);
        match builder.create(&dir) {
            Ok(()) => return dir,
            Err(err) if err.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(err) => panic!("{}: {err}", dir.display()),
        }
    }
}

fn nobody_can_guess() -> String {
    use std::hash::{BuildHasher, Hasher};

    // Keyed by the system's randomness.
    let mut hasher = std::hash::RandomState::new().build_hasher();
    hasher.write_u32(std::process::id());
    format!("{:012x}", hasher.finish() & 0xffff_ffff_ffff)
}
