//! Holds back the first Ctrl-C, termination or hangup while a stop would leave something behind.
//!
//! A second Ctrl-C or termination ends the process as usual, and so does any signal while nothing is held.
//! A closed terminal can send its hangup twice, from the kernel and from the shell, so that one never counts
//! as second. A signal that was ignored at the start, as `nohup` does, stays ignored.

use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, OnceLock, PoisonError};

use signal_hook::consts::{SIGHUP, SIGINT, SIGTERM};

use crate::publish::PublishError;

#[derive(Default)]
struct Signals {
    received: Arc<AtomicUsize>,
    passes: Arc<AtomicBool>,
    held: Mutex<usize>,
}

static SIGNALS: OnceLock<Result<Signals, String>> = OnceLock::new();

/// While one of these exists, the first signal is only noted.
pub(crate) struct Hold(&'static Signals);

impl Hold {
    pub(crate) fn new() -> Result<Self, PublishError> {
        let signals = SIGNALS
            .get_or_init(install)
            .as_ref()
            .map_err(|error| PublishError::Config(format!("could not install the signal handler: {error}")))?;
        let mut held = signals.held.lock().unwrap_or_else(PoisonError::into_inner);
        *held += 1;
        if signals.received.load(Ordering::SeqCst) == 0 {
            signals.passes.store(false, Ordering::SeqCst);
        }
        Ok(Self(signals))
    }

    /// The signal that arrived, if one did.
    pub(crate) fn received(&self) -> Option<i32> {
        match self.0.received.load(Ordering::SeqCst) {
            0 => None,
            signal => Some(signal as i32),
        }
    }
}

impl Drop for Hold {
    fn drop(&mut self) {
        let mut held = self.0.held.lock().unwrap_or_else(PoisonError::into_inner);
        *held -= 1;
        if *held == 0 {
            self.0.passes.store(true, Ordering::SeqCst);
        }
    }
}

fn install() -> Result<Signals, String> {
    let signals = Signals::default();
    for (name, signal) in [("INT", SIGINT), ("TERM", SIGTERM), ("HUP", SIGHUP)] {
        if is_ignored(name) {
            continue;
        }
        signal_hook::flag::register_conditional_default(signal, Arc::clone(&signals.passes))
            .and_then(|_| signal_hook::flag::register_usize(signal, Arc::clone(&signals.received), signal as usize))
            .and_then(|id| match signal {
                SIGHUP => Ok(id),
                _ => signal_hook::flag::register(signal, Arc::clone(&signals.passes)),
            })
            .map_err(|error| error.to_string())?;
    }
    Ok(signals)
}

/// Whether this process ignores a signal that it has not registered yet. A child inherits that, and a
/// shell that sends itself the signal then lives on. Reading it directly takes unsafe code.
fn is_ignored(signal: &str) -> bool {
    Command::new("/bin/sh")
        .args(["-c", &format!("kill -{signal} $$; exit 0")])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .is_ok_and(|status| status.success())
}
