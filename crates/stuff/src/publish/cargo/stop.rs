use std::io::Read;
use std::os::unix::process::CommandExt;
use std::process::{Command, Output, Stdio};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::time::Duration;

use rustix::process::{Pid, Signal, kill_process_group};
use signal_hook::consts::{SIGHUP, SIGINT, SIGTERM};

use crate::publish::PublishError;

const POLL: Duration = Duration::from_millis(20);

/// Holds back the first Ctrl-C, termination or hangup while Cargo runs. Cargo has then rewritten the
/// workspace's `Cargo.lock` for the loopback index, and the publication puts it back before it ends.
/// A second Ctrl-C or termination, or any signal after [`Stop::finish`], ends the process as usual. A
/// closed terminal can send its hangup twice, from the kernel and from the shell, so that one never
/// counts as second. A signal that was ignored at the start, as `nohup` does, stays ignored.
pub(super) struct Stop {
    received: Arc<AtomicUsize>,
    passes: Arc<AtomicBool>,
}

impl Stop {
    pub(super) fn install() -> Result<Self, PublishError> {
        let stop = Self { received: Arc::default(), passes: Arc::default() };
        for (name, signal) in [("INT", SIGINT), ("TERM", SIGTERM), ("HUP", SIGHUP)] {
            if is_ignored(name) {
                continue;
            }
            signal_hook::flag::register_conditional_default(signal, Arc::clone(&stop.passes))
                .and_then(|_| signal_hook::flag::register_usize(signal, Arc::clone(&stop.received), signal as usize))
                .and_then(|id| match signal {
                    SIGHUP => Ok(id),
                    _ => signal_hook::flag::register(signal, Arc::clone(&stop.passes)),
                })
                .map_err(|error| PublishError::Config(format!("could not install the signal handler: {error}")))?;
        }
        Ok(stop)
    }

    /// Runs `command`, whose output is piped, and ends it, with everything it started, when a signal arrives.
    pub(super) fn output(&self, command: &mut Command) -> Result<Output, PublishError> {
        let failed = |error: std::io::Error| PublishError::Usage(format!("could not run cargo publish: {error}"));
        self.check()?;
        let mut child = command.process_group(0).spawn().map_err(failed)?;
        let stdout = read_all(child.stdout.take());
        let stderr = read_all(child.stderr.take());
        let status = loop {
            if let Some(status) = child.try_wait().map_err(failed)? {
                break status;
            }
            if self.check().is_err() {
                // Cargo's own children, a build script for one, would otherwise go on without it.
                let _ = kill_process_group(Pid::from_child(&child), Signal::TERM);
                break child.wait().map_err(failed)?;
            }
            std::thread::sleep(POLL);
        };
        self.check()?;
        Ok(Output { status, stdout: stdout.join().unwrap_or_default(), stderr: stderr.join().unwrap_or_default() })
    }

    pub(super) fn finish(&self) -> Result<(), PublishError> {
        self.passes.store(true, Ordering::SeqCst);
        self.check()
    }

    fn check(&self) -> Result<(), PublishError> {
        match self.received.load(Ordering::SeqCst) {
            0 => Ok(()),
            signal => Err(PublishError::Interrupted(signal as i32)),
        }
    }
}

impl Drop for Stop {
    fn drop(&mut self) {
        self.passes.store(true, Ordering::SeqCst);
    }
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

fn read_all<R: Read + Send + 'static>(pipe: Option<R>) -> std::thread::JoinHandle<Vec<u8>> {
    std::thread::spawn(move || {
        let mut bytes = Vec::new();
        if let Some(mut pipe) = pipe {
            let _ = pipe.read_to_end(&mut bytes);
        }
        bytes
    })
}
